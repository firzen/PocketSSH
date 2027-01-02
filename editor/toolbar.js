import {Ellipsis,ALargeSmall,AlignLeft,SquarePlus,IndentDecrease,IndentIncrease,createElement,Undo2,Redo2,Eraser,Bold,Italic,Strikethrough,Code,List,ListOrdered,
  ListChecks,Image,Table2,Link2,Quote,SquareCode,Search,Save,ChevronDown,Minus} from "lucide"
import {undoDepth,redoDepth} from "@tiptap/pm/history"

function element(parent,tag,cls){
  const node=document.createElement(tag)
  if(cls)node.className=cls
  parent.append(node)
  return node
}

export function toolbar(active,label,command,send){
  const strip=document.querySelector("#format")
  const popup=element(document.body,"div","format-menu")
  popup.hidden=true
  let anchor,frame,highlightCell
  const buttons={}
  const menuLabels=[]
  function localize(){
    for(const [id,control] of Object.entries(buttons)){
      control.title=label(id)
      control.setAttribute("aria-label",label(id))
    }
    for(const render of menuLabels)render()
    refresh()
  }
  function menuLabel(control,text,caption){
    const render=()=>{
      control.title=text()
      control.setAttribute("aria-label",control.title)
      caption.data=control.title
    }
    menuLabels.push(render)
    render()
  }
  function close(){
    anchor?.setAttribute("aria-expanded","false")
    anchor=highlightCell=null
    popup.hidden=true
    popup.replaceChildren()
    menuLabels.length=0
  }
  function button(parent,title,run){
    const b=element(parent,"button")
    b.type="button";b.title=title;b.setAttribute("aria-label",title)
    b.onmousedown=e=>e.preventDefault()
    b.onclick=run
    return b
  }
  function open(id,fill){
    const same=anchor===buttons[id]
    close()
    if(same)return
    anchor=buttons[id]
    anchor.setAttribute("aria-expanded","true")
    popup.hidden=false
    fill()
    const r=anchor.getBoundingClientRect()
    popup.style.left=Math.max(5,Math.min(r.left,innerWidth-popup.offsetWidth-5))+"px"
    popup.style.top=r.bottom+4+"px"
  }
  function choose(id,options){
    close()
    if(["table","pickImage","find","link","rule"].includes(id))phone?.dismiss()
    command(id,options)
  }
  function tableMenu(){
    const output=element(popup,"output")
    const grid=element(popup,"div","size-grid")
    let current
    function highlight(cell){
      current=cell
      const {cols=0,rows=0}=cell?.dataset||{}
      output.textContent=cols+" × "+rows
      for(const b of grid.children)b.classList.toggle("lit",+b.dataset.cols<=cols&&+b.dataset.rows<=rows)
    }
    function insert(cell){
      if(cell)choose("table",{rows:+cell.dataset.rows,cols:+cell.dataset.cols})
    }
    for(let rows=1;rows<=10;rows++)for(let cols=1;cols<=10;cols++){
      const b=button(grid,cols+" × "+rows,()=>insert(b))
      Object.assign(b.dataset,{cols,rows})
      b.tabIndex=-1
      b.removeAttribute("title")
    }
    function point(e){
      const target=document.elementFromPoint(e.clientX,e.clientY)
      highlight(target?.parentNode===grid?target:null)
    }
    grid.onpointerdown=e=>{
      if(e.button!==0)return
      e.preventDefault()
      grid.setPointerCapture(e.pointerId)
      point(e)
    }
    grid.onpointermove=point
    grid.onpointerleave=grid.onpointercancel=()=>highlight(null)
    grid.onpointerup=e=>{
      if(!grid.hasPointerCapture(e.pointerId))return
      point(e)
      insert(current)
    }
    highlightCell=highlight
    highlight(null)
    const source=document.body.dataset.mode!=="live"
    if(source||active().isActive("table")){
      const ops=element(popup,"div","table-ops")
      for(const id of ["addRow","addCol","delRow","delCol","align"]){
        const control=button(ops,label(id),()=>choose(id))
        const caption=document.createTextNode("")
        control.append(caption)
        menuLabel(control,()=>label(id),caption)
      }
    }
  }
  function headingMenu(){
    for(let level=0;level<=6;level++){
      const title=level?label("heading")+" "+level:label("paragraph")
      const b=button(popup,title,()=>choose("heading",{level}))
      const caption=document.createTextNode(title)
      b.append(caption)
      menuLabel(b,()=>level?label("heading")+" "+level:label("paragraph"),caption)
      b.style.fontSize=level?Math.max(14,24-2*level)+"px":"14px"
      b.style.fontWeight=level?"600":"400"
      b.classList.toggle("lit",buttons.heading.firstChild.textContent===title)
    }
  }
  const overflow=["strike","inline","quote","code","rule"]
  function moreMenu(){
    for(const id of overflow){
      const b=button(popup,label(id),()=>choose(id))
      const caption=document.createTextNode(label(id))
      b.append(buttons[id].firstChild.cloneNode(true),caption)
      menuLabel(b,()=>label(id),caption)
      b.classList.toggle("lit",buttons[id].getAttribute("aria-pressed")==="true")
    }
  }
  const groups=[
    [["undo",Undo2],["redo",Redo2],["clear",Eraser]],
    [["heading",null,headingMenu]],
    [["bold",Bold],["italic",Italic],["strike",Strikethrough],["inline",Code]],
    [["list",List],["ordered",ListOrdered],["task",ListChecks]],
    [["pickImage",Image],["table",Table2,tableMenu],["link",Link2],["quote",Quote],["code",SquareCode],["rule",Minus]],
    [["more",Ellipsis,moreMenu],["find",Search],["save",Save]]
  ]
  for(const group of groups){
    const section=element(strip,"div","tool-group")
    for(const [id,icon,menu] of group){
      const b=button(section,label(id),()=>menu?open(id,menu):choose(id))
      b.dataset.tool=id
      if(overflow.includes(id))b.className="secondary-tool"
      buttons[id]=b
      if(icon)b.append(createElement(icon))
      else element(b,"span")
      if(menu){
        if(id!=="more")b.append(createElement(ChevronDown,{class:"chevron"}))
        b.setAttribute("aria-expanded","false")
      }
    }
  }
  // On Android the panel takes the keyboard's place, keeping the cursor and
  // selection in ProseMirror while the user changes several formats.
  function mobileTools(){
    document.body.classList.add("phone")
    strip.replaceChildren()
    const tray=element(document.body,"section","phone-tray")
    const tabs={},levels=[]
    let selected
    function dismiss(){
      if(!selected)return false
      close()
      tabs[selected].setAttribute("aria-expanded","false")
      selected=null
      tray.hidden=true
      send("noteTools",false)
      for(const field of document.querySelectorAll(".tiptap"))field.removeAttribute("inputmode")
      return true
    }
    function show(id){
      const same=id===selected
      dismiss()
      if(same)return
      selected=id
      tabs[id].setAttribute("aria-expanded","true")
      for(const section of tray.children)section.hidden=section.dataset.sheet!==id
      tray.hidden=false
      send("noteTools",true)
      tray.scrollTop=0
      active().view.dom.setAttribute("inputmode","none")
      send("hideKeyboard",true)
      active().view.dispatch(active().state.tr.scrollIntoView())
      refresh()
    }
    function tool(id,icon,run){
      const b=button(strip,label(id),run)
      b.dataset.tool=id
      b.append(createElement(icon))
      return b
    }
    tray.hidden=true
    const collapse=tool("keyboard",ChevronDown,()=>{
      if(!dismiss())send("hideKeyboard",true)
    })
    collapse.className="keyboard"
    for(const [id,icon] of [["textStyle",ALargeSmall],["paragraphStyle",AlignLeft],["insert",SquarePlus]]){
      const b=tool(id,icon,()=>show(id))
      b.setAttribute("aria-expanded","false")
      tabs[id]=b
      const section=element(tray,"div")
      section.dataset.sheet=id
      const row=(...ids)=>{
        const group=element(section,"div","phone-row")
        for(const name of ids)group.append(buttons[name])
        return group
      }
      if(id==="textStyle"){
        row("bold","italic","strike","inline")
        for(const values of [[1,2],[3,4,0],[5,6]]){
          const group=row()
          for(const level of values){
            const name=level?label("heading")+" "+level:label("paragraph")
            const b=button(group,name,()=>choose("heading",{level}))
            b.textContent=name;levels[level]=b
          }
        }
        row("clear")
        buttons.clear.append(label("clear"))
      }else if(id==="paragraphStyle"){
        row("list","ordered","task","quote")
        const group=row()
        for(const [name,svg] of [["outdent",IndentDecrease],["indent",IndentIncrease]]){
          const b=button(group,label(name),()=>choose(name))
          b.append(createElement(svg),label(name))
          buttons[name]=b
        }
        row("code")
        buttons.code.append(label("code"))
      }else{
        for(const name of ["pickImage","table","link","rule"]){
          const group=row(name)
          group.classList.add("insert-row")
          buttons[name].append(label(name==="link"?"insertLink":name))
        }
      }
    }
    strip.append(buttons.undo,buttons.redo)
    document.querySelector("#panes").addEventListener("pointerdown",dismiss,true)
    function update(ed,level,live){
      levels.forEach((b,i)=>b.setAttribute("aria-pressed",String((level||0)===i)))
      if(selected!=="paragraphStyle")return
      const item=ed.isActive("taskItem")?"taskItem":"listItem"
      buttons.indent.disabled=!live||!ed.can().sinkListItem(item)
      buttons.outdent.disabled=!live||!ed.can().liftListItem(item)
    }
    return {dismiss,update}
  }
  const phone=window.PocketAndroid?mobileTools():null
  document.addEventListener("pointerdown",e=>{
    if(anchor&&!popup.contains(e.target)&&!anchor.contains(e.target))close()
  },true)
  document.addEventListener("keydown",e=>{
    if(!anchor)return
    if(e.key==="Escape"){e.preventDefault();close();active().view.focus();return}
    const grid=popup.querySelector(".size-grid")
    const dir={ArrowUp:-10,ArrowDown:10,ArrowLeft:-1,ArrowRight:1}[e.key]
    if(!dir&&e.key!=="Enter"){close();return}
    const list=grid||popup
    const items=[...list.children].filter(b=>b.tagName==="BUTTON")
    if(!items.length)return
    const last=items.findLastIndex(b=>b.classList.contains("lit"))
    e.preventDefault();e.stopPropagation()
    if(!dir){items[Math.max(last,0)].click();return}
    const i=last<0?0:Math.min(items.length-1,Math.max(0,last+(grid?dir:Math.sign(dir))))
    const b=items[i]
    if(grid)highlightCell(b)
    else for(const item of items)item.classList.toggle("lit",item===b)
    b.scrollIntoView({block:"nearest"})
  },true)
  strip.onscroll=close
  window.addEventListener("resize",()=>{if(!phone)close()})
  function refresh(){
    cancelAnimationFrame(frame)
    frame=requestAnimationFrame(()=>{
      const ed=active(),live=document.body.dataset.mode==="live"
      buttons.undo.disabled=!undoDepth(ed.state)
      buttons.redo.disabled=!redoDepth(ed.state)
      buttons.clear.hidden=!live
      let level
      if(live)level=ed.getAttributes("heading").level
      else{
        const text=ed.state.doc.textContent
        const start=text.lastIndexOf("\n",ed.state.selection.from-2)+1
        level=text.slice(start,start+7).match(/^(#{1,6}) /)?.[1].length
      }
      phone?.update(ed,level,live)
      buttons.heading.firstChild.textContent=level?label("heading")+" "+level:label("paragraph")
      for(const [id,name] of Object.entries({bold:"bold",italic:"italic",strike:"strike",inline:"code",list:"bulletList",
        ordered:"orderedList",task:"taskList",quote:"blockquote",code:"codeBlock",table:"table",link:"link"}))
        buttons[id].setAttribute("aria-pressed",String(live&&ed.isActive(name)))
    })
  }
  function back(){
    if(anchor){close();return true}
    return phone?.dismiss()||false
  }
  return {close,refresh,back,localize}
}
