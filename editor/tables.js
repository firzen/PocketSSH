import {CellSelection,TableMap} from "@tiptap/pm/tables"

function active(editor){
  const {selection}=editor.state
  const pos=selection.$anchorCell||selection.$from
  for(let d=pos.depth;d>0;d--){
    const node=pos.node(d)
    if(node.type.name!=="table")continue
    const start=pos.start(d),map=TableMap.get(node)
    if(!selection.$anchorCell&&pos.depth<d+2)return
    const cell=selection.$anchorCell?.pos??pos.before(d+2)
    return {start,node,map,...map.findCell(cell-start)}
  }
}
function select(editor,kind){
  const t=active(editor)
  if(!t)return
  const {map,start,left,top}=t
  const first=kind==="row"?top*map.width:kind==="col"?left:0
  const last=kind==="row"?(top+1)*map.width-1:kind==="col"?(map.height-1)*map.width+left:map.map.length-1
  const tr=editor.state.tr
  editor.view.dispatch(tr.setSelection(CellSelection.create(tr.doc,start+map.map[first],start+map.map[last])))
  editor.view.focus()
}
export function tableAction(editor,id,{rows=3,cols=3}={}){
  if(id==="table"){
    const ok=editor.chain().focus().insertTable({rows,cols,withHeaderRow:true}).scrollIntoView().run()
    if(ok)requestAnimationFrame(()=>{
      const t=active(editor)
      if(t)editor.view.nodeDOM(t.start-1)?.scrollIntoView({block:"nearest"})
    })
    return ok
  }
  const t=active(editor)
  if(!t)return false
  if(["all","row","col"].includes(id)){select(editor,id);return true}
  if(id==="align"){
    const tr=editor.state.tr
    for(const offset of new Set(t.map.map))tr.setNodeAttribute(t.start+offset,"colwidth",null)
    editor.view.dispatch(tr)
    return true
  }
  const op={addRow:"addRowAfter",addCol:"addColumnAfter",delCol:"deleteColumn",delRow:"deleteRow",remove:"deleteTable"}[id]
  if(!op)return false
  const ok=editor.chain().focus()[op]().run()
  if(ok&&id==="delRow"&&t.top===0&&active(editor)&&!editor.isActive("tableHeader"))editor.commands.toggleHeaderRow()
  return ok
}

// Keep controls outside the document. They must never end up in Markdown.
export function tableTools(editor,label){
  const layer=document.createElement("aside")
  layer.id="grid-tools"
  const bar=document.createElement("div")
  bar.className="grid-bar"
  const outline=document.createElement("div")
  outline.className="selection-outline"
  layer.append(outline,bar)
  document.body.append(layer)
  const buttons={}
  function button(id,text,icon,parent=layer){
    const btn=document.createElement("button")
    btn.dataset.action=id
    btn.title=label(text)
    btn.setAttribute("aria-label",btn.title)
    if(icon.startsWith("M"))btn.innerHTML='<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="'+icon+'"/></svg>'
    else btn.textContent=icon
    btn.onmousedown=e=>e.preventDefault()
    btn.onclick=()=>{tableAction(editor,id);refresh()}
    parent.append(btn);buttons[id]=btn
  }
  button("all","select","")
  button("row","row","⋮")
  button("col","col","⋯")
  button("addRow","addRow","+")
  button("addCol","addCol","+")
  button("align","fit","M3 4v16M21 4v16M6 12h12M9 9l-3 3 3 3M15 9l3 3-3 3",bar)
  button("delRow","delRow","M3 4h18v16H3zM3 9h18M3 15h18M9 12h6",bar)
  button("delCol","delCol","M3 4h18v16H3zM9 4v16M15 4v16M12 9v6",bar)
  button("remove","remove","M4 6h16M9 6V3h6v3M6 6l1 14h10l1-14M10 10v6M14 10v6",bar)
  let frame
  function refresh(){
    cancelAnimationFrame(frame)
    frame=requestAnimationFrame(()=>{
      layer.hidden=true
      if(document.body.dataset.mode!=="live")return
      const t=active(editor)
      if(!t)return
      const wrapper=editor.view.nodeDOM(t.start-1)
      const table=wrapper?.querySelector("table")
      const cell=table?.rows[t.top]?.cells[t.left]
      if(!cell)return
      const r=table.getBoundingClientRect(),c=cell.getBoundingClientRect(),w=wrapper.getBoundingClientRect()
      const area=document.querySelector("#panes").getBoundingClientRect(),edge=area.top
      if(r.bottom<edge||r.top>area.bottom)return
      layer.hidden=false
      const place=(el,x,y)=>{el.style.left=x+"px";el.style.top=y+"px"}
      const left=Math.max(w.left,r.left),right=Math.min(w.right,r.right)
      place(buttons.all,left-21,r.top-21)
      place(buttons.col,c.left,r.top-21)
      buttons.col.style.width=c.width+"px"
      buttons.col.hidden=c.left<left||c.right>right+1
      place(buttons.row,left-21,c.top)
      buttons.row.style.height=c.height+"px"
      place(buttons.addRow,left+(right-left)/2-12,r.bottom+2)
      place(buttons.addCol,right+2,c.top+c.height/2-12)
      const sel=editor.state.selection
      const whole=sel instanceof CellSelection&&sel.isColSelection()&&sel.isRowSelection()
      outline.hidden=!whole
      if(whole){
        place(outline,left,r.top)
        outline.style.width=(right-left)+"px"
        outline.style.height=r.height+"px"
        place(buttons.col,left,r.top-21)
        buttons.col.hidden=false
        buttons.col.style.width=outline.style.width
        place(buttons.row,left-21,r.top)
        buttons.row.style.height=outline.style.height
      }
      buttons.delCol.hidden=buttons.delRow.hidden=whole
      bar.hidden=!(sel instanceof CellSelection)
      place(bar,Math.max(3,Math.min(left-21,innerWidth-bar.offsetWidth-5)),r.top>=edge+70?r.top-68:Math.min(area.bottom-44,r.bottom+26))
    })
  }
  editor.on("transaction",refresh)
  document.addEventListener("scroll",refresh,true)
  window.addEventListener("resize",refresh)
  return refresh
}
