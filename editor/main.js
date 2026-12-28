import {toolbar} from "./toolbar.js"
import {Editor} from "@tiptap/core"
import StarterKit from "@tiptap/starter-kit"
import {Markdown} from "@tiptap/markdown"
import {TableKit} from "@tiptap/extension-table"
import {TaskList} from "@tiptap/extension-task-list"
import {TaskItem} from "@tiptap/extension-task-item"
import Image from "@tiptap/extension-image"
import {CodeBlockLowlight} from "@tiptap/extension-code-block-lowlight"
import Placeholder from "@tiptap/extension-placeholder"
import {EditorState,TextSelection} from "@tiptap/pm/state"
import {closeHistory} from "@tiptap/pm/history"
import {common,createLowlight} from "lowlight"
import {formattedPaste,markdownTablePaste} from "./paste.js"
import {sourceDoc,sourceExtensions,sourceCommand,replace} from "./source.js"
import {tableTools,tableAction} from "./tables.js"
import {findPanel} from "./search.js"

const send=(type,value)=>window.webkit.messageHandlers.note.postMessage({type,value})
const pane=document.querySelector("#edit"),article=document.querySelector("#read")
const languages=createLowlight(common)
const lowlight={...languages,
  highlight:(name,code)=>languages.highlight(code.length>100000?"plaintext":name,code),
  highlightAuto:code=>languages.highlight("plaintext",code)
}
const approved=new Set()
let source,rich,mode,labels,phrases,text,original,initialDoc,previewText
let positionTimer,renderTimer,scrollLock,refreshTable,search,tools
const active=()=>mode==="live"||mode==="read"?rich:source
const label=id=>labels[id]||id
function snapshot(){
  return {text,position:[Math.max(0,active().state.selection.head-1),pane.scrollTop,article.scrollTop]}
}
function remember(){
  clearTimeout(positionTimer)
  positionTimer=setTimeout(()=>send("position",snapshot().position),100)
}
function syncScroll(a,b){
  remember()
  if(mode!=="split"||scrollLock===a)return
  scrollLock=b
  b.scrollTop=a.scrollTop/Math.max(1,a.scrollHeight-a.clientHeight)*(b.scrollHeight-b.clientHeight)
  requestAnimationFrame(()=>scrollLock=null)
}
const Picture=Image.extend({
  addNodeView(){
    return ({node})=>{
      const dom=document.createElement("span")
      dom.className="picture"
      const {src,alt,title}=node.attrs
      const local=/^attachment:\/\/[a-f0-9]{64}$/.test(src)
      const show=()=>{
        const img=document.createElement("img")
        img.className="note-image";img.alt=alt||"";img.title=title||""
        img.referrerPolicy="no-referrer"
        img.src=local&&window.PocketAndroid?"/images/"+src.slice(13):src
        dom.replaceChildren(img)
      }
      if(local||approved.has(src))show()
      else if(/^https:\/\/[^/]/i.test(src)){
        try {
          const btn=document.createElement("button")
          btn.type="button";btn.className="remote-image"
          btn.textContent=labels.load+" · "+new URL(src).hostname
          btn.onclick=e=>{e.preventDefault();approved.add(src);show()}
          dom.append(btn)
        }catch{dom.textContent=alt||""}
      }else dom.textContent=alt||""
      return {dom,stopEvent:e=>e.target.closest?.("button,img")!=null,ignoreMutation:()=>true}
    }
  }
}).configure({inline:true})
const Code=CodeBlockLowlight.extend({
  addNodeView(){
    return ({node})=>{
      const dom=document.createElement("pre"),contentDOM=document.createElement("code")
      const head=document.createElement("header"),copy=document.createElement("button")
      head.contentEditable="false"
      head.textContent=node.attrs.language||"text"
      copy.type="button";copy.className="copy-code";copy.textContent=labels.copy
      copy.onmousedown=e=>e.preventDefault()
      copy.onclick=()=>{
        send("copy",contentDOM.textContent);copy.textContent=labels.copied
        setTimeout(()=>copy.textContent=labels.copy,1100)
      }
      head.append(copy);dom.append(head,contentDOM)
      return {dom,contentDOM,stopEvent:e=>head.contains(e.target),ignoreMutation:m=>head.contains(m.target)}
    }
  }
}).configure({lowlight,defaultLanguage:"plaintext",enableTabIndentation:true})
document.addEventListener("click",e=>{
  const target=e.target
  if(target.matches("img.note-image")&&!target.closest("dialog")){
    e.preventDefault();e.stopPropagation()
    const dialog=document.createElement("dialog")
    dialog.className="zoom";dialog.append(target.cloneNode())
    dialog.onclick=()=>dialog.close();dialog.onclose=()=>dialog.remove()
    document.body.append(dialog);dialog.showModal()
  }
  const link=target.closest("a")
  if(link){
    e.preventDefault()
    if(mode!=="live"||e.metaKey||e.ctrlKey)send("link",link.getAttribute("href"))
  }
},true)

function load(editor,json,pos=0){
  const doc=editor.schema.nodeFromJSON(json)
  doc.check()
  const at=Math.min(doc.content.size,Math.max(0,pos+1))
  const selection=TextSelection.near(doc.resolve(at))
  // Reset the hidden pane's history only when replacing it from the other
  // representation. Mode changes must never be undoable content edits.
  editor.view.updateState(EditorState.create({doc,selection,plugins:editor.state.plugins}))
}
function render(){
  clearTimeout(renderTimer)
  if(previewText===text)return
  const y=article.scrollTop
  try {
    const json=rich.markdown.parse(text)
    if(!json.content?.length)json.content=[{type:"paragraph"}]
    json.content=json.content.map(node=>rich.schema.nodes[node.type]?.isInline?
      {type:"paragraph",content:[node]}:node)
    load(rich,json,rich.state.selection.from-1)
  }catch{
    // A malformed or unsupported note must stay editable without losing text.
    load(rich,{type:"doc",content:[{type:"paragraph",content:text?[{type:"text",text}]:[]}]})
  }
  initialDoc=rich.state.doc
  original=previewText=text
  article.scrollTop=y
}
function changed({editor}){
  if(editor!==active()||mode==="read")return
  const next=editor===source?editor.state.doc.textContent:
    editor.state.doc.eq(initialDoc)?original:editor.getMarkdown()
  if(editor===rich)previewText=next
  if(next===text)return
  text=next;send("edit",text)
  if(mode==="split"){
    clearTimeout(renderTimer)
    renderTimer=setTimeout(render,120)
  }
}
function configure(o){
  document.documentElement.classList.toggle("light",o.light)
  document.documentElement.style.setProperty("--size",(15+o.size)+"px")
  document.documentElement.style.setProperty("--mono",JSON.stringify(o.font)+",Menlo,monospace")
  labels=o.labels;phrases=o.phrases
  if(mode===o.mode)return
  const old=mode
  mode=o.mode;document.body.dataset.mode=mode
  search.close();tools.close();tools.refresh()
  if(mode==="source"||mode==="split"){
    if(source.state.doc.textContent!==text)load(source,sourceDoc(text),source.state.selection.head-1)
  }
  rich.setEditable(mode==="live",false)
  if(mode!=="source")render()
  refreshTable()
  if(old&&mode!=="read")active().view.focus()
}
function command(id,options){
  const editor=active()
  if(id==="find"){search.open(phrases);return}
  if(mode==="read")return
  if(id==="pickImage"){send("pickImage",true);return}
  if(id==="save"){send("save",true);return}
  if(id==="undo"||id==="redo"){editor.commands[id]();editor.view.focus();return}
  if(editor===source){if(!sourceCommand(editor,id,options))send("tableError",true);return}
  const chain=rich.chain().focus()
  const actions={
    bold:()=>chain.toggleBold(),italic:()=>chain.toggleItalic(),
    heading:()=>options?options.level?chain.setHeading(options):chain.setParagraph():chain.toggleHeading({level:2}),
    indent:()=>chain.sinkListItem(rich.isActive("taskItem")?"taskItem":"listItem"),
    outdent:()=>chain.liftListItem(rich.isActive("taskItem")?"taskItem":"listItem"),
    clear:()=>chain.unsetAllMarks().clearNodes(),strike:()=>chain.toggleStrike(),inline:()=>chain.toggleCode(),
    ordered:()=>chain.toggleOrderedList(),rule:()=>chain.setHorizontalRule(),list:()=>chain.toggleBulletList(),
    task:()=>chain.toggleTaskList(),quote:()=>chain.toggleBlockquote(),code:()=>chain.toggleCodeBlock()
  }
  if(id==="link"){search.link(phrases);return}
  if(actions[id])actions[id]().run()
  else if(!tableAction(rich,id,options))send("tableError",true)
}
function keys(_,event){
  if(event.isComposing||!(event.ctrlKey||event.metaKey)||event.altKey)return false
  const k=event.key.toLowerCase()
  if(k==="k"&&!event.shiftKey)return true
  const id=event.shiftKey?({k:"link",z:"redo"})[k]:({b:"bold",i:"italic",s:"save",f:"find",z:"undo",y:"redo"})[k]
  if(!id)return false
  command(id);return true
}
function importImages(event,transfer){
  const files=Array.from(transfer?.files||[]).filter(f=>f.type.startsWith("image/"))
  if(!files.length)return false
  event.preventDefault();event.stopImmediatePropagation()
  if(mode==="read")return true
  if(event.type==="drop"){
    const anchor=active().view.posAtCoords({left:event.clientX,top:event.clientY})
    if(anchor)active().commands.setTextSelection(anchor.pos)
  }
  for(const file of files){
    if(file.size>16777216){send("imageError",true);continue}
    const reader=new FileReader()
    reader.onload=()=>send("image",reader.result.split(",")[1])
    reader.onerror=()=>send("imageError",true)
    reader.readAsDataURL(file)
  }
  return true
}
document.addEventListener("dragover",e=>{if(e.dataTransfer?.types.includes("Files"))e.preventDefault()},true)
document.addEventListener("drop",e=>{
  if(importImages(e,e.dataTransfer))return
  if(e.dataTransfer?.files.length||(!active().view.dragging&&e.dataTransfer?.types.includes("text/html"))) {
    e.preventDefault();e.stopImmediatePropagation()
  }
},true)
document.addEventListener("paste",e=>{
  const data=e.clipboardData,ed=active()
  if(!ed||mode==="read"||!ed.view.dom.contains(e.target)||!data)return
  const plain=data.getData("text/plain")
  if((!data.types.includes("text/html")||!plain.trim())&&importImages(e,data))return
  e.preventDefault();e.stopImmediatePropagation()
  const {from,to}=ed.state.selection
  const inCode=ed===rich?(ed.isActive("codeBlock")||ed.isActive("code")):
    (text.slice(0,from-1).match(/^\s*(?:```|~~~)/gm)||[]).length%2===1
  let formatted
  const markdown=data.getData("text/markdown")
  if(!inCode){
    try {
      formatted=markdownTablePaste(markdown||plain,rich.markdown.instance)
      if(!formatted&&!markdown)formatted=formattedPaste(data)
    }catch{}
  }
  let value=formatted?.markdown||markdown||plain
  if(!value)return
  if(ed===source){
    if(formatted?.block){
      if(from>1&&text[from-2]!=="\n")value="\n\n"+value
      if(to<=text.length&&text[to-1]!=="\n")value+="\n\n"
    }
    replace(ed,value)
  }else if(inCode){
    ed.view.dispatch(closeHistory(ed.state.tr).insertText(value))
  }else{
    ed.view.dispatch(closeHistory(ed.state.tr))
    ed.commands.insertContent(value,{contentType:"markdown"})
  }
},true)
window.notes={
  start(o){
    labels=o.labels;text=o.text
    const editorProps={handleKeyDown:keys,attributes:{spellcheck:"false","aria-label":"Markdown"}}
    source=new Editor({element:pane,injectCSS:false,extensions:sourceExtensions(languages),editorProps,
      content:sourceDoc(text),onUpdate:changed,onSelectionUpdate:remember})
    rich=new Editor({element:article,injectCSS:false,editorProps,
      extensions:[StarterKit.configure({codeBlock:false,underline:false,trailingNode:false,
        link:{openOnClick:false,autolink:false,linkOnPaste:false}}),
        Markdown,Code,Picture,TaskList,TaskItem.configure({nested:true}),
        TableKit.configure({table:{resizable:true,cellMinWidth:56,renderWrapper:true}}),
        Placeholder.configure({placeholder:()=>labels.placeholder})],
      onUpdate:changed,onSelectionUpdate:remember})
    // Treat raw HTML as literal text, including tags containing network URLs.
    rich.markdown.instance.use({tokenizer:{html(){},tag(src){
      const br=/^<br\s*\/?>/i.exec(src)
      if(br)return {type:"br",raw:br[0]}
    }}})
    tools=toolbar(active,label,command,send)
    for(const ed of [source,rich])ed.on("transaction",tools.refresh)
    search=findPanel(active,label)
    refreshTable=tableTools(rich,label)
    configure(o)
    const ed=active()
    if(o.position[0])ed.commands.setTextSelection(Math.min(ed.state.doc.content.size-1,o.position[0]+1))
    pane.onscroll=()=>syncScroll(pane,article)
    article.onscroll=()=>syncScroll(article,pane)
    requestAnimationFrame(()=>{pane.scrollTop=o.position[1];article.scrollTop=o.position[2]})
  },
  image(id){
    if(mode==="read"||!/^[a-f0-9]{64}$/.test(id))return
    const src="attachment://"+id
    if(active()===source)replace(source,"!["+labels.image+"]("+src+")\n")
    else rich.chain().focus().setImage({src,alt:labels.image}).run()
  },
  back(){
    if(!document.querySelector("#search").hidden){search.close();return true}
    return tools.back()
  },
  configure,command,focus:()=>mode==="read"?article.focus():active().view.focus(),snapshot
}
const divider=document.querySelector("#divider")
divider.onpointerdown=e=>divider.setPointerCapture(e.pointerId)
divider.onpointermove=e=>{if(divider.hasPointerCapture(e.pointerId))document.documentElement.style.setProperty("--split",Math.max(25,Math.min(75,e.clientX/innerWidth*100))+"%")}
send("ready",true)
