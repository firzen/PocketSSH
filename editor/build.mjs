import {build} from "esbuild"
import {readFileSync,writeFileSync,copyFileSync,readdirSync} from "node:fs"
const out = "../macos/Sources/PocketSSH/Resources/Editor/"
const bundle = await build({entryPoints:["main.js"],outfile:out+"editor.js",bundle:true,minify:true,
  target:"safari17",metafile:true,legalComments:"inline",format:"iife"})
for (const name of ["index.html","editor.css"]) copyFileSync(name,out+name)
const notices = []
const packages = new Set(Object.keys(bundle.metafile.inputs).map(p=>p.match(/^node_modules\/(?:@[^/]+\/)?[^/]+/)?.[0]).filter(Boolean))
for (const dir of [...packages].sort()) {
  const pkg=JSON.parse(readFileSync(dir+"/package.json","utf8"))
  const file=readdirSync(dir).find(n=>/^licen[cs]e([.-]|$)/i.test(n))
  if (!file) throw new Error("Missing license: "+dir)
  notices.push(pkg.name+" "+pkg.version+"\n"+readFileSync(dir+"/"+file,"utf8"))
}
writeFileSync(out+"NOTICES.txt",notices.join("\n\n"))
