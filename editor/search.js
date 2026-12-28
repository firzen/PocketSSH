import {TextSelection} from "@tiptap/pm/state"
import {closeHistory} from "@tiptap/pm/history"

export function findPanel(active,label){
  const panel=document.createElement("form")
  panel.id="search";panel.hidden=true;panel.onsubmit=e=>e.preventDefault()
  document.body.append(panel)
  function close(){panel.hidden=true;panel.replaceChildren()}
  function field(hint,value=""){
    const input=document.createElement("input")
    input.type="text";input.placeholder=hint;input.value=value
    input.setAttribute("aria-label",hint)
    panel.append(input)
    return input
  }
  function action(title,run,caption=title){
    const button=document.createElement("button")
    button.type="button";button.title=title;button.setAttribute("aria-label",title)
    button.textContent=caption;button.onclick=run
    panel.append(button)
  }
  function begin(){
    close();panel.hidden=false
    panel.onkeydown=e=>{if(e.key==="Escape"){close();active().view.focus()}}
  }
  function open(p){
    begin()
    const ed=active(),selection=ed.state.selection
    const input=field(p.Find||"Find",ed.state.doc.textBetween(selection.from,selection.to," "))
    const output=document.createElement("output")
    let matches=[],index=-1
    function scan(){
      matches=[];index=-1
      const q=input.value
      if(q){
        const re=new RegExp(q.replace(/[.*+?^${}()|[\]\\]/g,"\\$&"),"gi")
        ed.state.doc.descendants((node,pos)=>{
          if(!node.isTextblock)return
          const text=node.textBetween(0,node.content.size,"","\uFFFC")
          for(const m of text.matchAll(re))matches.push([pos+1+m.index,pos+1+m.index+m[0].length])
          return false
        })
      }
      output.textContent=String(matches.length)
    }
    function step(delta){
      if(!matches.length)return
      index=index<0?(delta===1?0:matches.length-1):(index+delta+matches.length)%matches.length
      const [a,b]=matches[index],tr=ed.state.tr
      ed.view.dispatch(tr.setSelection(TextSelection.create(tr.doc,a,b)).scrollIntoView())
      output.textContent=(index+1)+"/"+matches.length
    }
    input.oninput=()=>{scan();step(1)}
    input.onkeydown=e=>{if(e.key==="Enter"){e.preventDefault();step(e.shiftKey?-1:1)}}
    panel.append(output)
    action(p.previous||"Previous",()=>step(-1),"↑")
    action(p.next||"Next",()=>step(1),"↓")
    action(p.close||"Close",()=>{close();ed.view.focus()},"×")
    if(ed.isEditable){
      const value=field(p.Replace||"Replace")
      function apply(all){
        const old=index
        scan()
        if(!matches.length)return
        const ranges=all?matches:[matches[Math.max(0,old)%matches.length]]
        const tr=closeHistory(ed.state.tr)
        for(const [a,b] of ranges.reverse())tr.insertText(value.value,a,b)
        ed.view.dispatch(tr);scan();step(1)
      }
      action(p.replace||"Replace",()=>apply(false))
      action(p["replace all"]||"Replace all",()=>apply(true))
    }
    input.focus();input.select();scan()
  }
  function link(p){
    begin()
    const ed=active(),{from,to}=ed.state.selection
    const input=field("https://",ed.getAttributes("link").href||"https://")
    function apply(){
      const href=input.value.trim()
      if(!href)ed.chain().focus().extendMarkRange("link").unsetLink().run()
      else if(!/^https?:\/\/[^\s]+$/i.test(href)){input.focus();return}
      else if(from===to&&!ed.isActive("link"))ed.chain().focus().insertContent({type:"text",text:href,marks:[{type:"link",attrs:{href}}]}).run()
      else ed.chain().focus().extendMarkRange("link").setLink({href}).run()
      close()
    }
    action(label("link"),apply,"✓")
    action(p.close||"Close",close,"×")
    input.onkeydown=e=>{if(e.key==="Enter"){e.preventDefault();apply()}}
    input.focus();input.select()
  }
  return {open,close,link}
}
