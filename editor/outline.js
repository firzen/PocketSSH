import {createElement,ListTree,X} from "lucide"

// Resolve headings from the editor model, never from rendered HTML. The
// outline is dormant while closed, including on initial document load.
export function outline(editor,label){
  const panel=document.createElement("nav")
  panel.hidden=true
  panel.id="outline"
  panel.setAttribute("aria-label",label("outline"))
  const header=document.createElement("header"),list=document.createElement("div")
  const toggle=document.createElement("button"),close=document.createElement("button")
  for(const [b,icon] of [[toggle,ListTree],[close,X]]){
    b.type="button"
    b.title=b===toggle?label("outline"):label("closeOutline")
    b.setAttribute("aria-label",b.title)
    b.append(createElement(icon))
    b.onmousedown=e=>e.preventDefault()
  }
  toggle.dataset.tool="outline"
  toggle.setAttribute("aria-controls",panel.id)
  toggle.setAttribute("aria-expanded","false")
  header.append(label("outline"),close)
  panel.append(header,list)
  document.querySelector("#panes").prepend(panel)
  document.querySelector("#format").prepend(toggle)
  let timer,entries=[],current
  const narrow=()=>matchMedia("(max-width:759px),(pointer:coarse)").matches||!!window.PocketAndroid
  function mark(){
    if(panel.hidden)return
    const pos=editor.state.selection.head
    const next=entries.findLast(entry=>entry.pos<=pos)?.button
    if(current===next)return
    current?.removeAttribute("aria-current")
    current=next
    current?.setAttribute("aria-current","location")
  }
  function refresh(){
    clearTimeout(timer)
    timer=null
    const fragment=document.createDocumentFragment()
    entries=[]
    editor.state.doc.descendants((node,offset)=>{
      if(node.type.name==="heading"){
        const b=document.createElement("button")
        b.type="button"
        b.style.paddingInlineStart=12+(node.attrs.level-1)*12+"px"
        b.textContent=node.textContent.trim()||label("heading")+" "+node.attrs.level
        b.title=b.textContent
        const pos=offset+1
        b.onclick=()=>{
          if(timer){
            const index=entries.findIndex(entry=>entry.button===b)
            refresh()
            entries[index]?.button.click()
            return
          }
          if(narrow())hide()
          editor.chain().setTextSelection(pos).focus().scrollIntoView().run()
        }
        entries.push({pos,button:b})
        fragment.append(b)
      }
      return !node.isTextblock
    })
    if(!entries.length)fragment.append(label("noHeadings"))
    list.replaceChildren(fragment)
    mark()
  }
  function hide(){
    clearTimeout(timer)
    timer=null
    panel.hidden=true
    toggle.setAttribute("aria-expanded","false")
    list.replaceChildren()
    entries=[]
    current=null
  }
  toggle.onclick=()=>{
    if(!panel.hidden)return hide()
    toggle.setAttribute("aria-expanded","true")
    panel.hidden=false
    refresh()
    const target=current||entries[0]?.button||close
    target.focus({preventScroll:true})
    current?.scrollIntoView({block:"nearest"})
  }
  close.onclick=()=>{hide();editor.view.focus()}
  document.addEventListener("pointerdown",e=>{
    if(!panel.hidden&&narrow()&&!panel.contains(e.target)&&!toggle.contains(e.target))hide()
  },true)
  document.addEventListener("keydown",e=>{
    if(panel.hidden||e.key!=="Escape"||e.isComposing)return
    if(!panel.contains(e.target)&&!narrow())return
    e.preventDefault()
    close.click()
  })
  editor.on("selectionUpdate",mark)
  editor.on("update",()=>{
    if(panel.hidden)return
    clearTimeout(timer)
    timer=setTimeout(refresh,120)
  })

  return {hide,back(){if(panel.hidden)return false;hide();return true}}
}
