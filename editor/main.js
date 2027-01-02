import {outline} from "./outline.js"
import {toolbar} from "./toolbar.js"
import {Editor} from "@tiptap/core"
import StarterKit from "@tiptap/starter-kit"
import {Markdown} from "@tiptap/markdown"
import {TableKit,Table} from "@tiptap/extension-table"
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

// Marked probes every block with the entire remaining document. Avoid
// splitting that suffix for non-tasks and for the two-line table lookahead.
const taskParser=TaskList.config.markdownTokenizer
const FastTasks=TaskList.extend({markdownTokenizer:{
  ...taskParser,
  tokenize(src,tokens,lexer){
    if(/^\s*[-+*][^\S\n]+\[[ xX]\][^\S\n]+/.test(src))return taskParser.tokenize(src,tokens,lexer)
  }
}})
const tableParser=Table.config.markdownTokenizer
const FastTable=Table.extend({markdownTokenizer:{
  ...tableParser,
  start(src){
    const first=src.indexOf("\n")
    if(first<0)return -1
    const end=src.indexOf("\n",first+1)
    return tableParser.start(end<0?src:src.slice(0,end))
  }
}})

const send=(type,value)=>{
  const message={type,value}
  if (typeof window.pocketSSHNoteMessage === "function") {
    window.pocketSSHNoteMessage(message)
  } else {
    window.webkit.messageHandlers.note.postMessage(message)
  }
}
const pane=document.querySelector("#edit"),article=document.querySelector("#read")
const languages=createLowlight(common)
const lowlight={...languages,
  highlight:(name,code)=>languages.highlight(code.length>100000?"plaintext":name,code),
  highlightAuto:code=>languages.highlight("plaintext",code)
}
const approved=new Set()
let headings,source,rich,mode,labels,phrases,text,original,initialDoc,previewText
let positionTimer,refreshTable,search,tools,attachmentRoot
const active=()=>mode==="live"?rich:source
const label=id=>labels[id]||id
function snapshot(){
  flushEdit()
  return {text,position:[Math.max(0,active().state.selection.head-1),pane.scrollTop,article.scrollTop]}
}
function remember(){
  clearTimeout(positionTimer)
  positionTimer=setTimeout(()=>send("position",snapshot().position),100)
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
        if(local&&window.pocketPrewarm){
          img.decoding="async"
          img.loading="lazy"
        }
        img.onerror=()=>{
          if(!labels.retryImage||img.parentNode!==dom)return
          const retry=document.createElement("button")
          retry.type="button";retry.className="remote-image"
          retry.textContent=labels.retryImage
          retry.onclick=e=>{e.preventDefault();show()}
          dom.replaceChildren(retry)
        }
        dom.replaceChildren(img)
        if(local&&window.pocketResolveAttachment){
          window.pocketResolveAttachment(src.slice("attachment://".length))
            .then(url=>{if(img.parentNode===dom)img.src=url},()=>img.onerror())
        }else img.src=local&&attachmentRoot?attachmentRoot+src.slice("attachment://".length):src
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
  warmBlocks(initialDoc)
  if(y)article.scrollTop=y
}
// Tiptap's Document joins top-level blocks with two newlines. Cache only
// immutable blocks, keeping the previous sibling context for blank paragraphs.
const blocks=new WeakMap()
function renderBlock(editor,block,parent,i,previous){
  let entry=blocks.get(block)
  if(!entry||entry.previous!==previous){
    const json=block.toJSON()
    parent.content.push(json)
    const value=editor.markdown.renderNodes(json,parent,"",i)
    // Only sibling context used by the installed block serializers.
    entry={json,value,previous,visible:/\S/.test(value.replace(/&nbsp;/g,""))}
    blocks.set(block,entry)
  }else parent.content.push(entry.json)
  return entry
}
// Build the first-edit cache in short slices after opening a long note.
// Stop as soon as an edit or mode change invalidates this document.
function warmBlocks(doc){
  if(doc.childCount<128)return
  let i=0,previous
  const parent={type:"doc",content:[]}
  function step(){
    if(mode!=="live"||rich.state.doc!==doc)return
    const end=performance.now()+3
    do{
      const block=doc.child(i)
      if(block.marks.length)return
      renderBlock(rich,block,parent,i++,previous)
      previous=block.type.name==="paragraph"&&!block.childCount
    }while(i<doc.childCount&&performance.now()<end)
    if(i<doc.childCount)setTimeout(step,8)
  }
  setTimeout(step,8)
}
function markdown(editor){
  const doc=editor.state.doc
  if(doc.childCount<32)return editor.getMarkdown()
  const parent={type:"doc",content:[]},parts=[]
  let previous,visible=false
  for(let i=0;i<doc.childCount;i++){
    const block=doc.child(i)
    if(block.marks.length)return editor.getMarkdown()
    const entry=renderBlock(editor,block,parent,i,previous)
    visible ||= entry.visible
    parts.push(entry.value)
    previous=block.type.name==="paragraph"&&!block.childCount
  }
  return visible?parts.join("\n\n"):""
}
// Coalesce synchronous transactions without a debounce window across
// keystrokes. Native save and snapshot consumers must see the latest edit.
let pending
function changed({editor}){
  if(editor!==active()||pending)return
  pending=editor
  queueMicrotask(flushEdit)
}
function flushEdit(){
  if(!pending)return
  const editor=pending
  pending=null
  const next=editor===source?editor.state.doc.textContent:
    editor.state.doc.eq(initialDoc)?original:markdown(editor)
  if(editor===rich)previewText=next
  if(next===text)return
  text=next;send("edit",text)
}
let locale
function configure(o){
  document.documentElement.classList.toggle("light",o.light)
  document.documentElement.style.setProperty("--size",(15+o.size)+"px")
  document.documentElement.style.setProperty("--mono",JSON.stringify(o.font)+",Menlo,monospace")
  labels=o.labels;phrases=o.phrases
  if(o.locale && locale!==o.locale){
    locale=o.locale
    search.localize(phrases)
    tools.localize()
  }
  if(mode===o.mode)return
  flushEdit()
  headings.hide()
  const old=mode
  mode=o.mode==="source"?"source":"live";document.body.dataset.mode=mode
  search.close();tools.close();tools.refresh()
  if(mode==="source"){
    if(source.state.doc.textContent!==text)load(source,sourceDoc(text),source.state.selection.head-1)
  }
  rich.setEditable(mode==="live",false)
  if(mode!=="source")render()
  refreshTable()
  if(old)active().view.focus()
}
function command(id,options){
  flushEdit()
  const editor=active()
  if(id==="find"){search.open(phrases);return}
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
  flushEdit()
  const data=e.clipboardData,ed=active()
  if(!ed||!ed.view.dom.contains(e.target)||!data)return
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
// A Windows standby page owns fresh, empty editors. No document, locale,
// attachment route, history or focus is transferred from a previous note.
function prepare(initialSource=""){
    if(rich)return
    labels??={}
    const editorProps={handleKeyDown:keys,attributes:{spellcheck:"false","aria-label":"Markdown"}}
    source=new Editor({element:pane,injectCSS:false,extensions:sourceExtensions(languages),editorProps,
      content:sourceDoc(initialSource),onUpdate:changed,onSelectionUpdate:remember})
    rich=new Editor({element:article,injectCSS:false,editorProps,
      extensions:[StarterKit.configure({codeBlock:false,underline:false,trailingNode:false,
        link:{openOnClick:false,autolink:false,linkOnPaste:false}}),
        Markdown,Code,Picture,FastTasks,TaskItem.configure({nested:true}),
        FastTable.configure({resizable:true,cellMinWidth:56,renderWrapper:true}),TableKit.configure({table:false}),
        Placeholder.configure({placeholder:()=>labels.placeholder})],
      onUpdate:changed,onSelectionUpdate:remember})
    // Treat raw HTML as literal text, including tags containing network URLs.
    rich.markdown.instance.use({tokenizer:{html(){},tag(src){
      const br=/^<br\s*\/?>/i.exec(src)
      if(br)return {type:"br",raw:br[0]}
    }}})
}
window.notes={
  prepare,
  start(o){
    labels=o.labels;text=o.text
    if(o.attachmentRoot)document.body.style.fontFamily='"Segoe UI Variable Text","Segoe UI Variable","Segoe UI","Microsoft YaHei UI",sans-serif'
    attachmentRoot=o.attachmentRoot||(window.PocketAndroid?"/images/":null)
    prepare(o.mode==="source"?text:"")
    tools=toolbar(active,label,command,send)
    headings=outline(rich,label)
    for(const ed of [source,rich])ed.on("transaction",tools.refresh)
    search=findPanel(active,label)
    refreshTable=tableTools(rich,label)
    configure(o)
    const ed=active()
    if(o.position[0])ed.commands.setTextSelection(Math.min(ed.state.doc.content.size-1,o.position[0]+1))
    pane.onscroll=()=>remember()
    article.onscroll=()=>remember()
    requestAnimationFrame(()=>{pane.scrollTop=o.position[1];article.scrollTop=o.position[2]})
  },
  image(id){
    if(!/^[a-f0-9]{64}$/.test(id))return
    const src="attachment://"+id
    if(active()===source)replace(source,"!["+labels.image+"]("+src+")\n")
    else rich.chain().focus().setImage({src,alt:labels.image}).run()
  },
  back(){
    if(!document.querySelector("#search").hidden){search.close();return true}
    return tools.back()||headings.back()
  },
  configure,command,focus:()=>active().view.focus(),snapshot
}
if(window.pocketPrewarm){
  // WebView2 can display its empty prewarmed surface on reparenting.
  // Keep the paper visible but withhold content until scroll restoration.
  document.body.style.backgroundColor="transparent"
  document.body.style.visibility="hidden"
  document.body.inert=true
  prepare()
  // Explicitly remove each handler; WebView2 need not implement DOM listener options.
  function activate(event){
    chrome.webview.removeEventListener("message",activate)
    // Registered after start()'s layout callbacks. Hidden tabs resume on
    // their first visible frame without delaying the native ready handshake.
    requestAnimationFrame(()=>{
      document.body.style.visibility=""
      document.body.inert=false
      if(event.data&&!document.hidden)notes.focus()
    })
  }
  function initialize(event){
    chrome.webview.removeEventListener("message",initialize)
    try {
      notes.start(event.data)
      document.documentElement.style.backgroundColor="var(--bg)"
      document.body.style.backgroundColor=""
      chrome.webview.addEventListener("message",activate)
      send("started",true)
    }catch{
      send("failed",true)
    }
  }
  chrome.webview.addEventListener("message",initialize)
}
send("ready",true)
