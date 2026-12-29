import {Node} from "@tiptap/core"
import Text from "@tiptap/extension-text"
import {UndoRedo} from "@tiptap/extensions"
import {Decoration,DecorationSet} from "@tiptap/pm/view"
import {Plugin,TextSelection} from "@tiptap/pm/state"
import {closeHistory} from "@tiptap/pm/history"
import {table} from "./paste.js"

// A single preformatted Tiptap block keeps Markdown offsets, whitespace and
// incomplete syntax intact. Never feed untrusted source to an HTML parser.
export const sourceExtensions = languages=>[
  Node.create({name:"doc",topNode:true,content:"source"}),
  Node.create({name:"source",content:"text*",marks:"",code:true,whitespace:"pre",
    renderHTML:()=>["pre",{"class":"raw"},0],
    addProseMirrorPlugins(){
      function highlight(doc){
        const text=doc.textContent
        if(!text||text.length>100000)return DecorationSet.empty
        const spans=[]
        let offset=1
        function visit(node){
          if(node.type==="text"){offset+=node.value.length;return}
          const start=offset
          node.children.forEach(visit)
          const classes=node.properties?.className
          if(classes&&start<offset)spans.push(Decoration.inline(start,offset,{class:classes.join(" ")}))
        }
        visit(languages.highlight("markdown",text))
        return DecorationSet.create(doc,spans)
      }
      // Map the old decorations during bursts. Only the colors wait for idle;
      // document updates, snapshots and undo remain synchronous.
      const refresh="refreshSourceColors"
      return [new Plugin({
        state:{
          init:(_,state)=>highlight(state.doc),
          apply(tr,last){
            if(tr.getMeta(refresh))return highlight(tr.doc)
            if(!tr.docChanged)return last
            if(tr.doc.content.size<=4096)return highlight(tr.doc)
            return tr.doc.content.size>100002?DecorationSet.empty:last.map(tr.mapping,tr.doc)
          }
        },
        view(){
          let timer
          return {
            update(view,old){
              if(view.state.doc===old.doc)return
              clearTimeout(timer)
              const size=view.state.doc.content.size
              if(size>4096&&size<=100002)timer=setTimeout(()=>{
                if(!view.isDestroyed)view.dispatch(view.state.tr.setMeta(refresh,true).setMeta("addToHistory",false))
              },120)
            },
            destroy(){clearTimeout(timer)}
          }
        },
        props:{decorations(state){return this.getState(state)}}
      })]
    },
    addKeyboardShortcuts(){
      const insert=s=>()=>{this.editor.view.dispatch(this.editor.state.tr.insertText(s));return true}
      return {Enter:insert("\n"),"Shift-Enter":insert("\n"),Tab:insert("  ")}
    }}),Text,UndoRedo
]
export function sourceDoc(text){
  return {type:"doc",content:[{type:"source",content:text?[{type:"text",text}]:[]}]}
}
export function replace(editor,left,right="",from=editor.state.selection.from,to=editor.state.selection.to,anchor=left.length,head=anchor){
  const tr=closeHistory(editor.state.tr).insertText(left+right,from,to)
  editor.view.dispatch(tr.setSelection(TextSelection.create(tr.doc,from+anchor,from+head)).scrollIntoView())
  editor.view.focus()
}
export function sourceCommand(editor,id,options){
  const {doc,selection:{from,to}}=editor.state
  const text=doc.textContent, line=text.lastIndexOf("\n",from-2)+2
  const wrap={strike:["~~","~~"],inline:["\x60","\x60"],bold:["**","**"],italic:["*","*"],code:["\x60\x60\x60\n","\n\x60\x60\x60"],link:["[","](https://)"]}[id]
  if(wrap){
    const value=text.slice(from-1,to-1)
    replace(editor,wrap[0]+value,wrap[1],from,to,wrap[0].length,wrap[0].length+value.length)
    return true
  }
  if(id==="rule"){replace(editor,"\n\n---\n\n");return true}
  if(id==="heading"&&options){
    const old=text.slice(line-1).match(/^#{1,6} +/)?.[0]||""
    replace(editor,options.level?"#".repeat(options.level)+" ":"","",line,line+old.length)
    return true
  }
  const prefix={ordered:"1. ",heading:"## ",list:"- ",task:"- [ ] ",quote:"> "}[id]
  if(prefix){replace(editor,prefix,"",line,line);return true}
  if(id==="table"){
    const before=from===line?"":"\n\n"
    const rows=options?Array.from({length:options.rows},()=>Array(options.cols).fill("")):[["A","B"],["",""]]
    replace(editor,before+table(rows)+"\n\n","",from,to,before.length+2)
    return true
  }
  const lines=text.split("\n"),row=text.slice(0,from-1).split("\n").length-1
  const isRow=i=>/^\s*\|.*\|\s*$/.test(lines[i]||"")
  if(!isRow(row))return false
  let a=row,b=row
  while(isRow(a-1))a--
  while(isRow(b+1))b++
  const cells=s=>s.split(/(?<!\\)\|/).map(x=>x.trim())
  const rows=lines.slice(a,b+1).map(s=>cells(s.trim().slice(1,-1)))
  const w=rows[0].length,col=Math.min(w-1,Math.max(0,cells(text.slice(line-1,from-1)).length-2))
  if(rows.length<2||!rows[1].every(c=>/^:?-+:?$/.test(c))||rows.some(r=>r.length!==w))return false
  if(id==="addRow")rows.splice(Math.max(2,row-a+1),0,Array(w).fill(""))
  if(id==="delRow"){if(row-a<2)return false;rows.splice(row-a,1)}
  if(id==="addCol")rows.forEach((r,i)=>r.splice(col+1,0,i===1?"---":""))
  if(id==="delCol"){if(w<2)return false;rows.forEach(r=>r.splice(col,1))}
  const widths=rows[0].map((_,i)=>Math.max(3,...rows.map(r=>r[i].length)))
  const md=rows.map(r=>"| "+r.map((v,i)=>v.padEnd(widths[i])).join(" | ")+" |").join("\n")
  const start=1+lines.slice(0,a).reduce((n,s)=>n+s.length+1,0)
  replace(editor,md,"",start,start+lines.slice(a,b+1).join("\n").length,2)
  return true
}
