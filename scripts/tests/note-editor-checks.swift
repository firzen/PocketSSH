import CryptoKit
import WebKit
import AppKit
import SwiftUI

func check(_ value:Bool,_ what:String) throws {
    if !value { throw CoreFailure(message:what) }
}

private final class TestBridge:NSObject,WKScriptMessageHandler {
    func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage) {}
}

@main struct NoteChecks {
    // Test the Windows JS route without a network request or real user attachments.
    @MainActor static func windowsImageRoute(light:Bool) async throws {
        let config = WKWebViewConfiguration()
        config.userContentController.add(TestBridge(),name:"note")
        config.userContentController.addUserScript(WKUserScript(source:"""
        window.pocketPrewarm=true
        window.chrome={webview:new EventTarget()}
        window.webkit={messageHandlers:{note:{postMessage:m=>{window.lastMessage=m.type}}}}
        """,injectionTime:.atDocumentStart,forMainFrameOnly:true))
        let page = Bundle.main.url(forResource:"index",withExtension:"html",subdirectory:"Editor")!
        let web = WKWebView(frame:NSRect(x:0,y:0,width:900,height:550),configuration:config)
        web.loadFileURL(page,allowingReadAccessTo:page.deletingLastPathComponent())
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!window.notes") as? Bool) == true { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        let ok=try await web.evaluateJavaScript(#"""
        (()=>{
          const root="https://attachments.pocketssh.invalid/",id="a".repeat(64),requests=[]
          Object.defineProperty(HTMLImageElement.prototype,"src",{set(url){requests.push(url)}})
          const o={light:\#(light),mode:"live",text:"![shot](attachment://"+id+")",attachmentRoot:root,
            labels:{retryImage:"retry"},phrases:{},font:"Consolas",size:-1,position:[0,0,0]}
          if(!document.body.inert||document.body.style.visibility!=="hidden")return false
          const frames=[]
          window.requestAnimationFrame=callback=>frames.push(callback)
          const deliver=data=>chrome.webview.dispatchEvent(new MessageEvent("message",{data}))
          const empty=document.querySelector("article .tiptap")
          if(!empty||empty.textContent!=="")return false
          deliver(o)
          if(window.lastMessage!=="started"||!document.body.inert||document.querySelector("article .tiptap")!==empty)return false
          const paper=o.light?"rgb(250, 251, 247)":"rgb(18, 25, 32)"
          if(getComputedStyle(document.documentElement).backgroundColor!==paper)return false
          deliver(!o.light)
          if(!document.body.inert||document.body.style.visibility!=="hidden")return false
          for(const callback of frames.splice(0))callback(performance.now())
          if(document.body.inert||document.body.style.visibility!=="")return false
          if(o.light&&document.activeElement.isContentEditable)return false
          if(getComputedStyle(document.body).backgroundColor!==paper)return false
          const image=()=>document.querySelector("article img.note-image")
          if(!image()||requests[0]!==root+id)return false
          image().dispatchEvent(new Event("error"))
          document.querySelector("article button.remote-image").click()
          if(!image()||requests[1]!==root+id)return false
          notes.configure({...o,mode:"source"})
          return notes.snapshot().text===o.text && document.documentElement.style.getPropertyValue("--size")==="14px"
        })()
        """#)
        try check(ok as? Bool == true,"Windows attachment URL, retry or Markdown source changed")
    }

    @MainActor static func run() async throws {
        try await windowsImageRoute(light:false)
        try await windowsImageRoute(light:true)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let vault = LocalVault(directory:dir)
        let password = UUID().uuidString
        try vault.initialize(password:password,remember:false,initial:[:])
        let book = NoteBook(vault:vault)
        book.load()
        let n = MarkdownNote(title:"工作记录",group:"Demo",text:"# PocketSSH\n\n**加粗**\n\n- [ ] task\n\n"+String(repeating:"\u{60}",count:3)+"sql\nselect 42;\n"+String(repeating:"\u{60}",count:3)+"\n\n<img src=x onerror=alert(1)>\n\n![img](https://example.invalid/x)")
        try book.put(n)
        book.open(n.id); book.open(n.id)
        try check(book.opened.count == 1,"Duplicate tab")
        let standby = NoteEditor.Standby()
        standby.schedule(.main)
        try await Task.sleep(for:.milliseconds(1200))
        let editor = NoteEditor(n,book:book,bundle:.main,standby:standby)
        defer { standby.clear() }
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:900,height:550),styleMask:[.titled],backing:.buffered,defer:false)
        window.contentView = editor.web
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        for _ in 0..<150 {
            if editor.ready || editor.failed { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        try check(editor.ready && !editor.failed,"WebKit editor failed to start")
        func js(_ script:String) async throws -> Bool {
            try await editor.web.evaluateJavaScript(script) as? Bool == true
        }
        editor.mode = .live
        try await Task.sleep(for:.milliseconds(300))
        try check(try await js("document.querySelector('article .tiptap')!=null && document.querySelector('article .tiptap h1')!=null && !!document.querySelector('article .tiptap input[type=checkbox]')"),"Live markdown missing")
        try check(try await js("!!document.querySelector('article .copy-code')"),"Live copy action missing")
        try check(try await js("document.querySelector('article .tiptap input[type=checkbox]').click(); window.notes.snapshot().text.includes('[x] task')"),"Task toggle failed")
        editor.command("undo")
        try await Task.sleep(for:.milliseconds(600))
        editor.mode = .source
        try await Task.sleep(for:.milliseconds(400))
        let unchanged = try await editor.web.evaluateJavaScript("window.notes.snapshot().text") as? String
        try check(unchanged == n.text,"Undo or mode change rewrote original Markdown")
        try check(try await js("""
        (()=>{
          window.notes.command("find")
          const field=document.querySelector("#search input")
          field.value="PocketSSH"
          field.dispatchEvent(new Event("input"))
          const match=document.querySelector("#search output").textContent
          field.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true}))
          return match==="1/1" && !!document.querySelector("#edit .raw .hljs-section")
        })()
        """),"Tiptap search or source highlighting failed")
        try check(try await js("document.querySelector('#edit .tiptap').editor.commands.setTextSelection(1)"),"Source cursor reset failed")
        try check(try await js("document.querySelector('article h1')?.textContent==='PocketSSH' && !!document.querySelector('article pre button') && !document.querySelector('article img[src], article script') && !!document.querySelector('article pre code span')"),"Unsafe or missing preview")
        try check(try await js("""
        (() => {
          const content=document.querySelector('#edit .tiptap')
          const press=shiftKey=>content.dispatchEvent(new KeyboardEvent('keydown',{key:shiftKey?'K':'k',code:'KeyK',keyCode:75,metaKey:true,shiftKey,bubbles:true,cancelable:true}))
          const before=window.notes.snapshot().text
          press(false)
          if(window.notes.snapshot().text!==before)return false
          press(true)
          return window.notes.snapshot().text.startsWith('[](https://)')
        })()
        """),"Command-K conflicts with search or Shift-Command-K did not insert a link")
        editor.command("undo")
        try await Task.sleep(for:.milliseconds(150))
        let richPaste = """
        (() => {
          window.pasteFixture=(html,plain,target="#edit .tiptap")=>{
            const data=new DataTransfer()
            data.setData("text/plain",plain)
            data.setData("text/html",html)
            const e=new Event("paste",{bubbles:true,cancelable:true})
            Object.defineProperty(e,"clipboardData",{value:data})
            return !document.querySelector(target).dispatchEvent(e)
          }
          return pasteFixture('<p><strong>样例标题</strong></p><ol><li><code>6. demo alpha</code></li><li>demo beta</li></ol><ul><li>项目一</li><li><a href="https://example.invalid/docs">文档</a></li></ul><script>bad()</script>', '样例标题 demo alpha demo beta 项目一 文档')
        })()
        """
        try check(try await js(richPaste),"HTML clipboard ignored")
        editor.mode = .live
        try await Task.sleep(for:.milliseconds(350))
        try check(try await js("""
        (()=>{const a=document.querySelector("article")
          return a.querySelector('strong')?.textContent==='样例标题' && a.querySelectorAll('ol > li').length===2 &&
            a.querySelector('ol li code')?.textContent==='6. demo alpha' && a.querySelector('ul li a')?.textContent==='文档' &&
            !window.notes.snapshot().text.includes('bad()')
        })()
        """),"Numbered list, inline code, bold, bullets or link lost")
        editor.mode = .source
        editor.command("undo")
        try await Task.sleep(for:.milliseconds(150))
        try check(book.item(n.id)?.text == n.text,"Rich paste undo failed")
        try check(try await js(#"""
        (() => {
          window.gridRows = ['| 配置项 | 当前值 |','|---|:---|','| 服务地址 | `https://example.invalid` |','| Bucket | `demo`']
          window.gridHTML = gridRows.map(row=>'<p>'+row.replace('https://example.invalid','<a href="https://example.invalid">https://example.invalid</a>')+'</p>').join('')
          pasteFixture(gridHTML,gridRows.join('\r\n\r\n'))
          return window.notes.snapshot().text.startsWith(gridRows.join('\n')+'\n\n# PocketSSH')
        })()
        """#),"Markdown clipboard table split into paragraphs or escaped")
        editor.command("undo")
        try await Task.sleep(for:.milliseconds(150))
        editor.mode = .live
        try await Task.sleep(for:.milliseconds(200))
        try check(try await js(#"""
        (() => {
          pasteFixture(gridHTML,gridRows.join('\n'),'article .tiptap')
          const grid=document.querySelector('article table')
          return grid?.rows.length===3 && grid.rows[1].cells[1].querySelector('code')?.textContent==='https://example.invalid'
        })()
        """#),"Live Markdown paste lost the table or inline code")
        editor.command("undo")
        try await Task.sleep(for:.milliseconds(150))
        editor.mode = .source
        try await Task.sleep(for:.milliseconds(200))
        try check(try await js("pasteFixture('<pre># Sample</pre>','# Sample'); window.notes.snapshot().text.startsWith('# Sample# PocketSSH')"),"Plain Markdown was reformatted")
        editor.command("undo")
        try await Task.sleep(for:.milliseconds(150))
        try check(try await js("pasteFixture('','raw  text'); window.notes.snapshot().text.startsWith('raw  text# PocketSSH')"),"Plain text paste changed")
        editor.command("undo")
        try await Task.sleep(for:.milliseconds(150))
        try check(try await js("""
        pasteFixture('<ol start="4"><li><span style="font-family: Menlo">sample A</span></li><li><span style="font-weight: 700">sample B</span></li></ol><table><tr><th>A</th><th>B</th></tr><tr><td>cat</td><td>dog</td></tr></table>','sample A sample B')
        """),"Styled clipboard ignored")
        editor.mode = .live
        try await Task.sleep(for:.milliseconds(350))
        try check(try await js("document.querySelector('article ol')?.start===4 && !!document.querySelector('article ol code') && !!document.querySelector('article ol strong') && document.querySelector('article table td')?.textContent==='cat'"),"CSS inline styles, list start or HTML table lost")
        editor.mode = .source
        editor.command("undo")
        try await Task.sleep(for:.milliseconds(150))
        editor.mode = .source
        editor.command("bold")
        try await Task.sleep(for:.milliseconds(1250))
        try check(book.item(n.id)?.text.hasPrefix("****") == true && !book.dirty,"Edit did not autosave")
        let stored = try Data(contentsOf:dir.appendingPathComponent("workspace.enc"))
        try check(stored.range(of:Data("select 42;".utf8)) == nil && stored.range(of:Data(n.title.utf8)) == nil && stored.range(of:Data(NoteBook.account.utf8)) == nil,"Plaintext persisted")
        let restarted = LocalVault(directory:dir)
        try restarted.unlock(password:password,remember:false)
        let restored = NoteBook(vault:restarted)
        restored.load()
        try check(restored.notes == book.notes,"Notes not restored")
        editor.command("undo")
        try await Task.sleep(for:.milliseconds(150))
        try check(book.item(n.id)?.text == n.text,"Undo failed")
        editor.mode = .source
        try await Task.sleep(for:.milliseconds(150))
        try check(try await js("""
        (()=>{
          const before=window.notes.snapshot().text
          document.querySelector('[data-tool=table]').click()
          document.querySelector('.size-grid [data-cols="4"][data-rows="2"]').click()
          const inserted=window.notes.snapshot().text.includes('| --- | --- | --- | --- |')
          window.notes.command('undo')
          return inserted && window.notes.snapshot().text===before
        })()
        """),"Source table picker or undo failed")
        editor.command("table")
        editor.command("addCol")
        try await Task.sleep(for:.milliseconds(200))
        try check(try await js("window.notes.snapshot().text.includes('| --- | --- | --- |')"),"Table edit failed")
        editor.command("addRow")
        try await Task.sleep(for:.milliseconds(150))
        try check(!editor.tableHint,"Table selection was lost")
        let flushed = await withCheckedContinuation { continuation in
            editor.flush { continuation.resume(returning:$0) }
        }
        try check(flushed && book.positions[n.id]?.count == 3 && !book.dirty,"Tab flush failed")
        let png = try Data(contentsOf:URL(fileURLWithPath:"macos/Assets/AppIcon.icns"))
        let bitmap = NSBitmapImageRep(data:png)!
        let image = bitmap.representation(using:.png,properties:[:])!
        let ref = try book.attachments.add(image)
        try check(try book.attachments.add(image) == ref,"Duplicate image")
        try check(try book.attachments.read(ref) == image && book.attachments.encrypted(ref).count == image.count+28,"Attachment binary roundtrip")
        editor.mode = .live
        editor.insertImage(image)
        try await Task.sleep(for:.milliseconds(500))
        try check(book.item(n.id)!.text.contains("attachment://"+ref),"Missing image reference")
        try check(try await js("document.querySelector('article .tiptap img.note-image')?.naturalWidth>0"),"Live image not rendered")
        editor.mode = .live
        try await Task.sleep(for:.milliseconds(350))
        try check(try await js("document.querySelector('article img.note-image')?.naturalWidth>0 && !!document.querySelector('article .remote-image')"),"Live image or remote consent missing")
        try check(try await js("document.querySelector('article img.note-image').click(); !!document.querySelector('dialog[open] img')"),"Image zoom failed")
        _ = try await js("document.querySelector('dialog').click();true")
        let out = dir.appendingPathComponent("export.md")
        try book.attachments.export(book.item(n.id)!.text,to:out)
        let exported = try String(contentsOf:out,encoding:.utf8)
        try check(!exported.contains("attachment://") && exported.contains(ref+".png"),"Image export failed")
        editor.mode = .source
        for event in ["paste","drop"] {
            let previous = book.item(n.id)!.text.components(separatedBy:ref).count
            let script = """
            (() => {
              const event=new Event('\(event)',{bubbles:true,cancelable:true})
              const data=new DataTransfer()
              const bytes=Uint8Array.from(atob('\(image.base64EncodedString())'),c=>c.charCodeAt(0))
              data.items.add(new File([bytes],'shot.png',{type:'image/png'}))
              Object.defineProperty(event,'\(event == "paste" ? "clipboardData" : "dataTransfer")',{value:data})
              Object.defineProperties(event,{clientX:{value:40},clientY:{value:50}})
              return !document.querySelector('#edit .tiptap').dispatchEvent(event)
            })()
            """
            try check(try await js(script),"Image event was ignored")
            try await Task.sleep(for:.milliseconds(500))
            try check(book.item(n.id)!.text.components(separatedBy:ref).count == previous+1,"Missing pasted or dropped image")
        }
        editor.mode = .live
        window.setContentSize(NSSize(width:375,height:550))
        try await Task.sleep(for:.milliseconds(200))
        try check(try await js("""
        (()=>{
          const trigger=document.querySelector('[data-tool=table]')
          trigger.scrollIntoView({inline:"center"})
          return !!trigger.querySelector("svg")
        })()
        """),"Missing table icon")
        try await Task.sleep(for:.milliseconds(100))
        try check(try await js("""
        (()=>{
          const ed=document.querySelector('article .tiptap').editor
          ed.commands.focus('end')
          document.querySelector('[data-tool=table]').click()
          const grid=document.querySelector('.size-grid')
          if(grid.children.length!==100 || grid.getBoundingClientRect().right>innerWidth)return false
          const target=grid.children[23],r=target.getBoundingClientRect()
          target.dispatchEvent(new PointerEvent("pointermove",{bubbles:true,clientX:r.left+5,clientY:r.top+5}))
          if(document.querySelector('.format-menu output').textContent!=='4 × 3'||grid.querySelectorAll('.lit').length!==12)return false
          grid.children[22].click()
          return ed.isActive('table') && document.querySelector('.format-menu').hidden
        })()
        """),"Live Tiptap table missing")
        try await Task.sleep(for:.milliseconds(200))
        try check(try await js("""
        (()=>{
          const tools=document.querySelector('#grid-tools')
          if(tools.hidden)return false
          tools.querySelector('[data-action=all]').click()
          return document.querySelectorAll('article .selectedCell').length===9
        })()
        """),"Whole-table selection failed")
        try await Task.sleep(for:.milliseconds(100))
        try check(try await js("""
        (()=>{
          const tools=document.querySelector('#grid-tools')
          if(tools.querySelector('.grid-bar').hidden)return false
          tools.querySelector('[data-action=align]').click()
          window.notes.command('addCol')
          window.notes.command('addRow')
          const grid=[...document.querySelectorAll('article table')].at(-1)
          return grid.rows.length===4 && grid.rows[0].cells.length===4
        })()
        """),"Live table controls failed")
        try check(try await js("document.querySelector('#grid-tools [data-action=remove]').click(); !document.querySelector('article .tiptap').editor.isActive('table')"),"Table removal failed")
        window.setContentSize(NSSize(width:900,height:550))
        // The replacement page must start from the new document, even after
        // the first editor has accumulated history and an open outline.
        let separateNote = MarkdownNote(title:"Next",group:"Demo",text:"# Independent")
        try book.put(separateNote)
        let next = NoteEditor(separateNote,book:book,bundle:.main,initialFocus:false,standby:standby)
        for _ in 0..<100 {
            if next.ready || next.failed { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        try check(next.ready && next.web !== editor.web,"Missing independent standby editor")
        let isolated = try await next.web.evaluateJavaScript("notes.command('undo'); notes.snapshot().text==='# Independent' && document.querySelector('#outline').hidden")
        try check(isolated as? Bool == true,"Standby document inherited edits or UI state")
        try check(!next.presented,"Detached editor revealed before layout")
        let panel = NSHostingView(rootView:NotePanel(editor:next,book:book,note:separateNote,rename:{},export:{}))
        window.contentView = panel
        for _ in 0..<100 {
            if next.presented || next.failed { break }
            try await Task.sleep(for:.milliseconds(30))
        }
        try check(next.presented && !next.failed,"Late attachment left the note hidden")
        let color = try await next.web.evaluateJavaScript("getComputedStyle(document.body).backgroundColor")
        try check(color as? String == (AppPreferences.shared.isLight ? "rgb(250, 251, 247)" : "rgb(18, 25, 32)"),"Editor paper mismatch")
        window.contentView = editor.web
        try book.remove(separateNote.id)
        let path = dir.appendingPathComponent("attachments/"+ref+".enc")
        let withImages = book.item(n.id)!.text
        let duplicate = MarkdownNote(title:"shared",group:"Demo",text:"![shared](attachment://"+ref+")")
        try book.put(duplicate)
        book.edit(n.id,text:"removed")
        try check(book.save() && FileManager.default.fileExists(atPath:path.path),"Deleted shared image")
        try book.remove(duplicate.id)
        try check(!FileManager.default.fileExists(atPath:path.path),"Deleted note left image on disk")
        try check(try vault.read("attachment."+ref) == nil && vault.read("attachment-index."+AttachmentStore.digest(image)) == nil,"Key or index left behind")
        book.edit(n.id,text:withImages)
        try check(try book.attachments.read(ref) == image && book.save(),"Undo did not restore image")
        book.edit(n.id,text:"no image")
        try check(FileManager.default.fileExists(atPath:path.path),"Uncommitted edit deleted image")
        try await Task.sleep(for:.milliseconds(1350))
        try check(!FileManager.default.fileExists(atPath:path.path) && !book.dirty,"Autosave left image on disk")
        book.edit(n.id,text:withImages)
        try check(book.save(),"Restore before conflict failed")
        let sent = book.notes
        var other = sent[0]
        other.text = "remote"; other.touch()
        book.edit(n.id,text:"local")
        try book.apply(remote:[other],groups:["empty"],sent:sent,sentGroups:book.groups,
                       updates:[:],password:password,remember:false)
        try check(Set(book.notes.map(\.text)) == ["local","remote"] && book.groups.contains("empty"),"Conflict copy missing")
        restored.edit(n.id,text:"stale")
        try check(!restored.save() && restored.dirty,"Stale write succeeded")
        try book.remove(n.id)
        try check(book.notes.count == 1,"Deleted note restored")
        let legacy = LocalVault(directory:dir.appendingPathComponent("legacy"))
        let key = SymmetricKey(size:.bits256)
        try legacy.initialize(password:password,remember:false,initial:["notes-key.v1":key.withUnsafeBytes { Data($0) }])
        let old = try JSONSerialization.data(withJSONObject:["version":1,"items":try JSONSerialization.jsonObject(with:JSONEncoder().encode([n])),"groups":["empty"],"sync":false])
        let file = legacy.directory.appendingPathComponent("notes.enc")
        try AES.GCM.seal(old,using:key).combined!.write(to:file)
        let migrated = NoteBook(vault:legacy)
        migrated.load()
        try check(migrated.notes.first?.id == n.id && migrated.groups.contains("empty"),"Legacy migration failed")
        try migrated.remove(n.id)
        let reopened = NoteBook(vault:legacy)
        reopened.load()
        try check(reopened.ready && reopened.notes.isEmpty,"Migrated notes imported twice")
        try vault.save(Data("invalid".utf8),account:NoteBook.account)
        let damaged = NoteBook(vault:vault)
        damaged.load()
        try check(!damaged.ready && !damaged.save(),"Corruption was ignored")
        editor.mode = .live
        try await Task.sleep(for:.milliseconds(300))
        try check(try await js(#"""
        (()=>{
          const ed=document.querySelector("article .tiptap").editor
          const sample="## Title\n\n中文 **bold** [link](https://example.invalid)\n\n- item\n- next\n\n`inline`\n\n"
          ed.commands.setContent(sample.repeat(90),{contentType:"markdown"})
          const toggle=document.querySelector("[data-tool=outline]")
          toggle.click()
          const items=document.querySelectorAll("#outline div button")
          if(items.length!==90||items[89].textContent!=="Title")return false
          items[89].click()
          if(ed.state.selection.head<ed.state.doc.content.size*0.95)return false
          if(toggle.getAttribute("aria-expanded")==="true")toggle.click()
          if(!document.querySelector("#outline").hidden)return false
          const matches=()=>notes.snapshot().text===ed.getMarkdown()
          if(!matches())return false
          for(const pos of [1,Math.floor(ed.state.doc.content.size/2),ed.state.doc.content.size-1]){
            ed.commands.insertContentAt(pos,"示例")
            if(!matches())return false
          }
          ed.commands.insertContentAt(1,[{type:"paragraph"},{type:"paragraph"}])
          if(!matches())return false
          ed.commands.undo()
          return matches()
        })()
        """#),"Large live note differs from full Markdown serialization")
        try check(try await js(#"""
        (()=>{
          const ed=document.querySelector("article .tiptap").editor
          const sample="intro\n\n- [X] one\n  - [ ] two\n\nA | B\n--- | ---\n1 | 2\n\n```md\n# ignore\n```"
          ed.commands.setContent(sample,{contentType:"markdown"})
          const root=ed.view.dom
          if(root.querySelectorAll("input[type=checkbox]").length!==2||!root.querySelector("table"))return false
          document.querySelector("[data-tool=outline]").click()
          if(document.querySelector("#outline div button"))return false
          ed.commands.insertContent("x")
          ed.commands.insertContent("y")
          return notes.snapshot().text===ed.getMarkdown()
        })()
        """#),"Task, table, outline or pending edit regression")
        print("PASS: Tiptap tables, search, source preservation, formatted HTML paste, ordered and bullet lists, CSS, tables, undo, shared image, delete, undo, autosave cleanup, WKWebView, image paste/drop, zoom, binary storage, deduplication, export, live/source, highlighting, offline preview, undo, encrypted autosave, reload, sync conflicts, deletion and stale/corrupt data")
    }
    @MainActor static func main() async {
        _ = NSApplication.shared
        do { try await run() }
        catch { print("FAIL:",error); exit(1) }
    }
}
