import TurndownService from "turndown"

const converter=new TurndownService({
  headingStyle:"atx",bulletListMarker:"-",codeBlockStyle:"fenced",
  emDelimiter:"*",preformattedCode:true
})
converter.addRule("task",{
  filter:n=>n.matches('li input[type="checkbox"]'),
  replacement:(_,box)=>box.hasAttribute("checked")?"[x] ":"[ ] "
})
converter.addRule("strike",{filter:["del","s","strike"],replacement:body=>"~~"+body+"~~"})
converter.addRule("grid",{
  filter:"table",
  replacement(_,node){
    const rows=Array.from(node.rows,row=>Array.from(row.cells,cell=>
      converter.turndown(cell).replace(/\s*\n+\s*/g," ")))
    return rows.length?"\n\n"+table(rows)+"\n\n":""
  }
})

export function table(rows){
  const width=rows.reduce((n,row)=>Math.max(n,row.length),0)
  const line=row=>"| "+Array.from({length:width},(_,i)=>(row[i]||"").replace(/(?<!\\)\|/g,"\\|")).join(" | ")+" |"
  return [line(rows[0]),line(Array(width).fill("---")),...rows.slice(1).map(line)].join("\n")
}

function wrap(node,tag){
  const child=node.ownerDocument.createElement(tag)
  child.append(...node.childNodes)
  node.append(child)
}

// Rich clipboard formats can wrap each Markdown row in a paragraph and
// auto-link URLs inside code spans. Prefer the original table in that case.
export function markdownTablePaste(text,parser){
  if(!text.includes("|")||!text.includes("-"))return null
  const markdown=text.replace(/\r\n?/g,"\n")
  const lines=markdown.split("\n").filter(line=>line.trim())
  // Only repair paragraph spacing for a standalone pipe table. Leave
  // surrounding prose, adjacent tables and fenced examples intact.
  const separator=/^ {0,3}\|(?:[ \t]*:?-+:?[ \t]*\|)+[ \t]*$/
  if(lines.length>=2&&separator.test(lines[1])&&lines.every(line=>/^ {0,3}\|.*\|/.test(line))&&
     !lines.slice(2).some(line=>separator.test(line))){
    const compact=lines.join("\n")
    const [grid,extra]=parser.lexer(compact)
    if(!extra&&grid?.type==="table"&&grid.rows.length===lines.length-2)return {markdown:compact,block:true}
  }
  return parser.lexer(markdown).some(token=>token.type==="table")?{markdown,block:true}:null
}

// Keep pasted markup in an inert template. Never attach clipboard nodes to the editor.
export function formattedPaste(data){
  const html=data.getData("text/html")
  if(!html)return null
  const text=data.getData("text/plain")
  const template=document.createElement("template")
  template.innerHTML=html
  const root=template.content
  root.querySelectorAll("script,style,link,meta,base,iframe,object,embed,svg,template,noscript,[hidden]").forEach(n=>n.remove())
  if(root.querySelector(".monaco-editor")||!root.childNodes.length)return null
  // Preserve Markdown source copied as monospaced text by a plain-text editor.
  if(/^ {0,3}(?:#{1,6} |[-*+] |\d+[.)] |\x60{3}|> )/m.test(text)&&
     !root.querySelector("h1,h2,h3,h4,h5,h6,ul,ol,li,blockquote,table")&&
     root.textContent.trim()===text.trim())return null
  for(const a of root.querySelectorAll("a[href]")){
    if(!/^https?:\/\/|^mailto:/i.test(a.getAttribute("href")))a.removeAttribute("href")
  }
  for(const img of root.querySelectorAll("img")){
    if(!/^https:\/\//i.test(img.getAttribute("src")||""))img.replaceWith(img.alt||"")
  }
  for(const pre of root.querySelectorAll("pre")){
    pre.querySelectorAll("br").forEach(br=>br.replaceWith("\n"))
    if(pre.firstChild?.nodeName!=="CODE"||pre.childNodes.length>1)wrap(pre,"code")
  }
  // Many macOS applications copy typographic spans rather than semantic tags.
  for(const el of root.querySelectorAll("span[style],font[face],tt,kbd,samp")){
    if(el.closest("pre,code")||!el.textContent.trim())continue
    const style=el.style
    const family=style.fontFamily||el.getAttribute("face")||""
    if(el.matches("tt,kbd,samp")||/\b(monospace|menlo|monaco|courier|sfmono|consolas)\b/i.test(family)){
      if(!el.querySelector("code,br")&&!el.textContent.includes("\n"))wrap(el,"code")
      continue
    }
    if((style.fontWeight==="bold"||Number(style.fontWeight)>=600)&&!el.closest("b,strong"))wrap(el,"strong")
    if(style.fontStyle==="italic"&&!el.closest("i,em"))wrap(el,"em")
    if(style.textDecorationLine.includes("line-through")&&!el.closest("s,del,strike"))wrap(el,"del")
  }
  const block=root.querySelector("h1,h2,h3,h4,h5,h6,ul,ol,li,blockquote,pre,table,hr")
  if(!block&&!root.querySelector("a[href],code,strong,b,em,i,s,strike,del,img")){
    if(text.includes("\t")&&text.trim().includes("\n")){
      return {markdown:table(text.trimEnd().split(/\r?\n/).map(s=>s.split("\t"))),block:true}
    }
    return null
  }
  const markdown=converter.turndown(root)
  return markdown?{markdown,block:!!block}:null
}
