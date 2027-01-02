import AppKit
import WebKit

struct SmokeFailure: Error { let message: String }

final class WorkspaceFixtureAssets: NSObject, WKURLSchemeHandler {
    let directory: URL
    init(directory: URL) { self.directory = directory }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, url.host == "localhost" else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        let file = directory.appendingPathComponent(String(url.path.dropFirst())).standardizedFileURL
        guard file.path.hasPrefix(directory.standardizedFileURL.path + "/"),
              var bytes = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        if file.lastPathComponent == "note-editor.html", let html = String(data:bytes,encoding:.utf8) {
            bytes = Data(html.replacingOccurrences(of:"tauri://localhost",with:"pocketssh-fixture://localhost").utf8)
        }
        let mimeTypes = ["html": "text/html", "js": "application/javascript", "css": "text/css", "png": "image/png", "ttf": "font/ttf"]
        let response = URLResponse(url:url, mimeType:mimeTypes[file.pathExtension], expectedContentLength:bytes.count, textEncodingName:nil)
        task.didReceive(response)
        task.didReceive(bytes)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

@main struct WorkspaceSmoke {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(WorkspaceFixtureAssets(directory:directory), forURLScheme:"pocketssh-fixture")
        config.userContentController.addUserScript(WKUserScript(source: """
        window.calls = []
        const oneDriveSettingsFixture = location.search === '?onedrive-settings'
        if (oneDriveSettingsFixture) window.__pocketsshSettings = {section: 'sync', unlocked: true}
        let oneDriveConnected = false
        let cancelOneDriveLogin
        window.PocketSSHAbout = { preview: true }
        window.__TAURI__ = {core:{async invoke(command,args = {}) {
          const visible = {...args}; delete visible.password; delete visible.credential
          if (command === 'workspace_s3') {
            visible.request = {action:args.request.action}
          }
          if (command === "save_host") {
            const {credential, ...draft} = args.draft
            visible.draft = {...draft, hasCredential: Boolean(credential?.password || credential?.pem)}
          }
          calls.push([command,visible])
          if (command === 'workspace_s3_auto_state' && window.holdQuitSyncState)
            return await new Promise(resolve => {
              window.resumeQuitSyncState = () => resolve({available:false, enabled:false})
            })
          if (oneDriveSettingsFixture) {
            if (command === 'workspace_s3_settings')
              return {endpoint:'https://fixture.example.test',bucket:'fixture-bucket',savedKeys:true}
            if (command === 'workspace_s3_saved_key') return 'synthetic-key'
            if (command === 'workspace_s3') {
              if (!window.s3CommitFixture) throw Error('isolated connection failure')
              return {projects:{},error:'isolated post-commit refresh failure'}
            }
            if (command === 'workspace_onedrive_status') return oneDriveConnected
            if (command === 'workspace_onedrive_login') {
              if (window.holdOneDriveLogin) {
                await new Promise((resolve, reject) => {
                  cancelOneDriveLogin = () => reject(Error('OneDrive 登录已取消'))
                })
              }
              oneDriveConnected = true
              return
            }
            if (command === 'workspace_onedrive_cancel') return cancelOneDriveLogin?.()
            if (command === 'workspace_onedrive_disconnect') {
              oneDriveConnected = false
              return
            }
            if (command === 'workspace_onedrive_sync') {
              if (args.action === 'sync' && window.requireOneDriveRebuild)
                return {error:'模拟的远端不兼容', rebuildSuggested:true}
              return {}
            }
            if (command === 'workspace_s3_auto_state') return {available:false, enabled:false}
          }
          if (command === "save_host") return calls.filter(c=>c[0]==="save_host").map((c,i)=>({...c[1].draft,id:"new-host-"+i}))
          if(command==="preview_note_panel") {
            if(window.cancelNotePanel) return null
            return args.request.kind === "export" ? null : args.request.persist ? "a".repeat(64) : "fixture.png"
          }
          if(command==="read_note_image" && args.id==="a".repeat(64))
            return "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jXioAAAAASUVORK5CYII="
          if(command==="show_settings") return {fixture:true}
          if(command==="vault_unlock") {
            if(calls.filter(c=>c[0]==="vault_unlock").length===1) throw Error("无法解锁")
            return {hosts:[{id:"test-host",name:"<b>Saved host</b>",address:"localhost",port:2223,user:"test",group:"未分组",hasCredential:true}],
              notes:[{id:"note-id",title:"Local note",group:"未分组"}],
              groups:["测试分组","归档分组"],
              previewProjects:[{id:"database-id",title:"Test database",kind:"postgres",group:"未分组"},
                {id:"auth-id",title:"Test authenticator",kind:"auth",group:"测试分组",issuer:"PocketSSH",account:"example"},
                {id:"second-db-id",title:"Test MySQL",kind:"mysql",group:"测试分组"}]}
          }
          if(command==="change_group" && args.change.kind==="note") {
            return {hosts:[], groups:["测试分组","归档分组"],
              notes:[{id:args.change.id,title:"Local note",group:args.destination,
                      revision:args.destination === "测试分组" ? "moved-revision" : "restored-revision"}]}
          }
          if(command==="change_group" && args.change.kind==="rename") {
            return {hosts:[], notes:[], groups:["测试分组",args.destination]}
          }
          if(command==="change_note") {
            const {kind,id,title,group} = args.change
            if (kind === "delete") return null
            return {id:id ?? "created-note-id",title,group:group || "未分组",revision:"changes-revision"}
          }
          if(command==="duplicate_note") {
            return {id:"copied-note",title:"Local note "+args.suffix,group:"未分组",revision:"copy-revision"}
          }
          if(command==="read_note") {
            if (args.id === "created-note-id") return ""
            if (args.id === "note-id" && window.imageNoteBody) return window.imageNoteBody
            return "# Local note <b>literal</b>"
          }
          if (command === "database_profiles") {
            const {op,draft} = args.request
            if (op === "list") return window.savedDatabase ? [window.savedDatabase] : []
            if (op === "save") {
              const {password: _password, writable: _writable, ...connection} = draft.connection
              window.savedDatabase = {
                ...connection,id:"database-saved-fixture",name:draft.name,group:draft.group,
                hasPassword:false
              }
              return window.savedDatabase
            }
          }
          if (command === "database") {
            const {op} = args.request
            if (op === "prepare" || op === "open" || op === "open_saved") return {id:77}
            if (op === "review") return {confirm:false}
            if (op === "objects") return {rows:[["public","example","BASE TABLE"],["public","second","BASE TABLE"]]}
            if (op === "query" && window.delayDatabaseFixture) {
              window.delayDatabaseFixture = false
              await new Promise(resolve => setTimeout(resolve, 250))
            }
            if (op === "query" && args.request.sql === "SELECT failed_fixture")
              throw Error("isolated query failure")
            if (op === "query" || op === "preview") return {
              columns:op === "query" && args.request.sql === "SELECT 42"
                ? [{name:"Real result"},{name:"Other"}] : [{name:"Real result"}],
              rows:op === "query" && args.request.sql === "SELECT 42"
                ? [["database fixture row",null],["excluded","B"],["third","value"+String.fromCharCode(9)+"tab"]]
                : [[args.request.table === "second" ? "other table row" : "database fixture row"]],
              row_result:true,limited:op === "preview" && args.request.selection.offset === 0
            }
            return {}
          }
          if (command === "database_export_csv") return true
          if (command === "read_authenticator_sidebar_codes")
            return Object.fromEntries(args.ids.map(id=>[id,{code:"12345678",remaining:4}]))
          if(command==="save_note") {
            if (window.rejectNoteSave) throw Error("isolated write failure")
            if (args.id === "note-id" && args.text.includes("attachment://")) window.imageNoteBody = args.text
            return "saved-revision"
          }
          if(command==="connect" || command==="connect_saved") {
            return {id:calls.filter(c=>["connect","connect_saved"].includes(c[0])).length}
          }
          if(args.op==="history") {
            if(calls.filter(call=>call[1].op==="history").length===1) throw Error("fixture scrollback unavailable")
            return {lines:["Scrollback: older marker", "Current screen <b>"]}
          }
          if(args.op==="frame") {
            const trusted=args.id>=3 || calls.some(c=>c[1].op==="trust" && c[1].id===args.id)
            return {status:trusted?"已连接":"验证",needsTrust:!trusted,fingerprint:"fixture",
              revision:trusted?2:1,ended:false,cells:[
                [0,0,"<",0xe5e5e5,0x12151c,false,false,false],
                [0,1,"b>",0x12151c,0xe5e5e5,false,false,false]
              ],cursor:[0,3]}
          }
          return {}
        }}}
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let frame = NSRect(x:0,y:0,width:900,height:600)
        config.userContentController.addUserScript(WKUserScript(source: """
        if (self === top) {
          window.draftDiagnostics = []
          addEventListener('message', event => {
            if (event.data?.draftDiagnostic) draftDiagnostics.push(event.data.draftDiagnostic)
            if (event.data?.editorSmoke) window.editorSmoke = event.data.editorSmoke
            if (event.data?.editorLocaleReady) window.editorLocaleReady = true
            if (event.data?.draftState) window.draftState = event.data.draftState
          })
        } else {
          const report = message => parent.postMessage({draftDiagnostic:message}, '*')
          report(location.href)
          addEventListener('error', event => report(event.message || event.target.src), true)
          addEventListener('securitypolicyviolation', event => report(event.violatedDirective + ' ' + event.blockedURI))
          addEventListener('message', event => {
            if (event.source !== parent) return
            if (event.data?.type === 'editor-locale-setup') {
              window.notes.command('find')
              const [query, replacement] = document.querySelectorAll('#search input')
              query.value = '编辑验证'
              query.dispatchEvent(new Event('input'))
              replacement.value = 'keep replacement'
              replacement.focus()
              replacement.setSelectionRange(2, 7)
              document.querySelector('[data-tool="heading"]').click()
              const menuItem = document.querySelector('.format-menu button')
              const editorPosition = window.notes.snapshot().position[0]
              window.editorLocaleFixture = {query, replacement, menuItem, editorPosition}
              parent.postMessage({editorLocaleReady:true}, '*')
              return
            }
            if (event.data?.type === 'editor-state') {
              const fixture = window.editorLocaleFixture
              const [query, replacement] = document.querySelectorAll('#search input')
              const menuItem = document.querySelector('.format-menu button')
              const retained = fixture && fixture.query === query && fixture.replacement === replacement &&
                fixture.menuItem === menuItem && !menuItem.parentElement.hidden &&
                replacement.value === 'keep replacement' && query.value === '编辑验证' &&
                replacement.selectionStart === 2 && replacement.selectionEnd === 7 &&
                window.notes.snapshot().position[0] === fixture.editorPosition
              parent.postMessage({draftState:{edited:window.notes.snapshot().text.includes('编辑验证'),
                retained, searchLabel:query?.placeholder, menuLabel:menuItem?.textContent,
                light:document.documentElement.classList.contains('light'),
                language:document.documentElement.lang,
                undo:document.querySelector('[data-tool="undo"]').getAttribute('aria-label')}}, '*')
              return
            }
            if (event.data?.type === 'editor-image-check') {
              const reportImage = () => {
                const image = document.querySelector('img.note-image')
                if (image?.naturalWidth === 1) parent.postMessage({draftState:{imageLoaded:true}}, '*')
              }
              reportImage()
              document.addEventListener('load', reportImage, true)
              return
            }
            if (event.data?.type === 'editor-image') {
              document.querySelector('[data-tool="pickImage"]').click()
              return
            }
            if (event.data?.type === 'editor-write') {
              const node = document.querySelector('article .tiptap')
              node.editor.commands.insertContent(event.data.text)
              if (!event.data.deferSave) document.querySelector('[data-tool="save"]').click()
              return
            }
            if (event.data?.type !== 'editor-smoke') return
            const tool = name => document.querySelector('[data-tool="' + name + '"]')
            tool('outline').click()
            const outline = !document.getElementById('outline').hidden
            tool('find').click()
            const find = document.querySelector('#search input[aria-label="查找"]')
            find.value = 'literal'
            find.dispatchEvent(new Event('input'))
            document.querySelector('#search input[aria-label="替换"]').value = '编辑验证'
            document.querySelector('#search button[aria-label="替换"]').click()
            const edited = window.notes.snapshot().text.includes('编辑验证')
            parent.postMessage({editorSmoke:{outline, edited, saveDisabled:tool('save').disabled}}, '*')
          })
        }
        """, injectionTime:.atDocumentStart, forMainFrameOnly:false))
        let tested = WKWebView(frame:frame, configuration:config)
        let window = NSWindow(contentRect:frame,styleMask:[.titled],backing:.buffered,defer:false)
        window.contentView = tested
        window.orderBack(nil)
        tested.load(URLRequest(url:URL(string:"pocketssh-fixture://localhost/index.html")!))
        for _ in 0..<100 {
            if (try? await tested.evaluateJavaScript("typeof document.getElementById('new-session')?.onclick === 'function'") as? Bool) == true { break }
            try await Task.sleep(for:.milliseconds(30))
        }
        let result = try await tested.callAsyncJavaScript("""
        const delay=()=>new Promise(r=>setTimeout(r,80))
        async function until(condition) {
          for(let i=0;i<40;i++) {
            if(condition()) return
            await delay()
          }
          throw Error("workspace transition timed out: "+condition.toString())
        }
        const find=id=>document.getElementById(id)
        renderDisplayOption("light", true)
        renderDisplayOption("details", true)
        renderDisplayOption("compact", true)
        renderDisplayOption("categorized", true)
        applyUiPreferences({language:"zh",font:"Menlo",terminalSize:22,interfaceSize:2,confirmPaste:false})
        const root = document.documentElement
        if (!root.classList.contains("light") || !root.classList.contains("compact-chrome") ||
            root.classList.contains("compact-rows") || !find("settings-details").checked ||
            find("category-view").getAttribute("aria-pressed") !== "true" ||
            root.style.getPropertyValue("--terminal-size") !== "22px" ||
            root.style.getPropertyValue("--interface-adjust") !== "2px" ||
            find("terminal-confirm-paste").checked) throw Error("incoming preferences did not update the workspace")
        renderSavedPreferences({})
        async function connect(name) {
          find("new-session").click()
          document.querySelector('[data-project="ssh"]').click()
          const form=find("connect-form")
          form.elements.address.value="localhost"
          form.elements.username.value=name
          const port=name==="first"?"22":"2222"
          form.elements.port.value=port
          form.requestSubmit()
          await until(()=>find("trust-dialog").open)
          if(find("trust-host").textContent!=="localhost:"+port) throw Error("incorrect endpoint in trust prompt")
          find("accept").click()
          await until(()=>find("status").textContent==="已连接")
        }
        await connect("first")
        await connect("second")
        if (calls.some(c=>c[0]==="save_host")) throw Error("connect-only wrote a host")
        const field=find("input")
        field.dispatchEvent(new CompositionEvent("compositionstart"))
        const enter=new KeyboardEvent("keydown",{key:"Enter",cancelable:true})
        field.dispatchEvent(enter)
        if(enter.defaultPrevented) throw Error("IME key intercepted")
        field.value="中文"
        field.dispatchEvent(new CompositionEvent("compositionend",{data:"中文"}))
        field.value = "中文"
        field.dispatchEvent(new InputEvent("input", {data:"中文", inputType:"insertFromComposition"}))
        await until(()=>calls.some(c=>c[1].op==="input"))
        field.dispatchEvent(new KeyboardEvent("keydown",{key:"Tab",ctrlKey:true,bubbles:true,cancelable:true}))
        if(find("tabs").querySelector('[aria-current=true]').textContent!=="first@localhost") throw Error("tab did not switch")
        const keys = calls.filter(c=>c[1].op==="input")
        if(keys.length!==1 || keys[0][1].id!==2 || keys[0][1].fields.text!=="中文")
          throw Error("IME committed more than once or to the wrong session")
        const screen = find("screen")
        const wheel = (deltaY, deltaMode) =>
          screen.dispatchEvent(new WheelEvent("wheel", {deltaY, deltaMode, cancelable:true}))
        wheel(6, 0)
        wheel(6, 0)
        if(calls.some(c=>c[1].op==="scroll")) throw Error("fractional scroll advanced early")
        wheel(6, 0)
        wheel(-1, 1)
        const scrolling = calls.filter(c=>c[1].op==="scroll")
        if(scrolling.length!==2 || scrolling[0][1].fields.lines!==-1 || scrolling[1][1].fields.lines!==3)
          throw Error("precise/coarse scroll did not produce expected lines")
        const output = find("output")
        const sample = document.createTextNode("a  b  " + String.fromCharCode(10) + "c  d   ")
        output.append(sample)
        const range = document.createRange()
        range.selectNodeContents(sample)
        const selection = getSelection()
        selection.removeAllRanges()
        selection.addRange(range)
        const copy = new Event("copy", {bubbles:true,cancelable:true})
        let copied
        Object.defineProperty(copy,"clipboardData",{value:{setData:(_,value)=>{ copied=value }}})
        output.dispatchEvent(copy)
        selection.removeAllRanges()
        sample.remove()
        if(!copy.defaultPrevented || copied!=="a  b" + String.fromCharCode(10) + "c  d")
          throw Error("terminal copy did not preserve columns and remove trailing padding")
        field.dispatchEvent(new KeyboardEvent("keydown",{key:"b",altKey:true,bubbles:true,cancelable:true}))
        await until(()=>calls.filter(c=>c[1].op==="input").length===2)
        const paste = new Event("paste",{bubbles:true,cancelable:true})
        Object.defineProperty(paste,"clipboardData",{value:{getData:()=>"one"+String.fromCharCode(10)+"two"+String.fromCharCode(10)}})
        field.dispatchEvent(paste)
        if(!find("paste-dialog").open || find("paste-preview").textContent.length!==8) throw Error("paste preview missing")
        find("paste-trim").click()
        await until(()=>calls.filter(c=>c[1].op==="input").length===3)
        const submitted = calls.filter(c=>c[1].op==="input")
        if(submitted[1][1].fields.text!==String.fromCharCode(27)+"b" || submitted[1][1].id!==1 ||
           submitted[2][1].fields.text!=="one"+String.fromCharCode(10)+"two" || !submitted[2][1].fields.paste) throw Error("incorrect Option or paste payload")
        find("settings-button").click()
        await until(()=>find("settings-dialog").open)
        document.querySelector('[data-settings="sync"]').click()
        if (find("sync-locked").hidden || !find("sync-settings-content").hidden)
          throw Error("locked workspace exposed sync settings")
        find("settings-dialog").close()
        find("unlock-workspace").click()
        const vaultForm=find("vault-form")
        vaultForm.elements.password.value=String(performance.now())
        vaultForm.requestSubmit()
        await until(()=>!find("vault-error").hidden)
        if(vaultForm.elements.password.value) throw Error("unlock input retained")
        vaultForm.elements.password.value=String(performance.now())
        vaultForm.requestSubmit()
        await until(()=>find("hosts").querySelector("button"))
        const saved=find("hosts").querySelector("button")
        if(!saved.getAttribute("aria-label").startsWith("<b>Saved host</b>，") || saved.querySelector("b")) throw Error("host label injected")
        saved.dispatchEvent(new KeyboardEvent("keydown",{key:"F10",shiftKey:true,bubbles:true,cancelable:true}))
        const projectMenu = find("project-menu")
        if (projectMenu.hidden || document.activeElement.textContent !== "打开") throw Error("keyboard project menu did not open")
        document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"ArrowDown",bubbles:true,cancelable:true}))
        if (document.activeElement.textContent !== "编辑") throw Error("project menu keyboard navigation failed")
        document.activeElement.click()
        if (!find("host-dialog").open) throw Error("host edit did not open from project menu")
        find("host-dialog").querySelector("[data-dismiss]").click()
        saved.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}))
        projectMenu.querySelector(":scope > button:last-child").click()
        if (!find("project-delete-preview").open || !find("project-delete-confirm").disabled)
          throw Error("project deletion preview missing or allowed writing")
        find("project-delete-preview").querySelector("[data-dismiss]").click()
        find("hosts").querySelector("summary").dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}))
        if ([...projectMenu.querySelectorAll("button")].slice(0,5).map(button=>button.textContent).join("/") !== "SSH 连接/MySQL/PostgreSQL/Markdown 便签/验证器")
          throw Error("group menu did not expose the five project types")
        projectMenu.querySelector("button").click()
        if (!find("connect-dialog").open) throw Error("group menu did not open SSH form")
        find("connect-dialog").close()
        function drag(source, destination) {
          const dataTransfer = new DataTransfer()
          const event = name => new DragEvent(name,{dataTransfer,bubbles:true,cancelable:true})
          source.dispatchEvent(event("dragstart"))
          const accepted = !destination.dispatchEvent(event("dragover"))
          if (accepted) destination.dispatchEvent(event("drop"))
          source.dispatchEvent(event("dragend"))
          return accepted
        }
        const projectRow = id => find("hosts").querySelector('[data-project-row="'+id+'"]')
        const groupTitle = name => find("hosts").querySelector('[data-group="'+name+'"]')
        if (!drag(projectRow("note-id"), groupTitle("测试分组"))) throw Error("project drag was rejected")
        await until(()=>projectRow("note-id").parentElement.querySelector("summary").dataset.group === "测试分组")
        if (!calls.some(([command,args])=>command==="change_group" && args.destination==="测试分组" && args.change.id==="note-id"))
          throw Error("project drag did not invoke the group command")
        projectRow("note-id").dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}))
        const renameNote = [...projectMenu.querySelectorAll("button")].find(button=>button.textContent==="重命名")
        renameNote.click()
        if (find("project-fields").querySelector("[data-preview-group]").value !== "测试分组")
          throw Error("note edit form did not use the moved group")
        find("project-preview").close()
        projectRow("note-id").dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}))
        const moveAction = [...projectMenu.querySelectorAll("button")].find(button=>button.textContent==="移动到分组")
        moveAction.focus()
        moveAction.dispatchEvent(new KeyboardEvent("keydown",{key:"ArrowRight",bubbles:true,cancelable:true}))
        const destinations = [...find("project-destination-menu").querySelectorAll("button")]
        if (document.activeElement.textContent !== "未分组" || !destinations.find(button=>button.textContent==="测试分组").disabled)
          throw Error("project move submenu destinations are incorrect")
        document.activeElement.click()
        await until(()=>projectRow("note-id").parentElement.querySelector("summary").dataset.group === "未分组")
        if (!calls.some(([command,args])=>command==="change_group" && args.destination==="未分组" && args.change.revision==="moved-revision"))
          throw Error("menu move did not send the updated revision")
        groupTitle("归档分组").dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}))
        const renameGroup = [...projectMenu.querySelectorAll("button")].find(button=>button.textContent==="重命名分组")
        renameGroup.click()
        find("project-fields").querySelector("[data-preview-name]").value="归档分组改名"
        find("save-project-group").click()
        await until(()=>groupTitle("归档分组改名") && !find("project-preview").open)
        if (groupTitle("归档分组") || !calls.some(([command,args])=>command==="change_group" &&
            args.change.kind==="rename" && args.source==="归档分组" && args.destination==="归档分组改名"))
          throw Error("archive-only group rename did not invoke the group command")
        find("category-view").click()
        if (drag(projectRow("note-id"), groupTitle("验证器"))) throw Error("category view incorrectly accepted a group drop")
        find("group-view").click()
        const search=find("host-search")
        search.value="nomatch"
        search.dispatchEvent(new Event("input"))
        if(find("hosts").querySelector("button")) throw Error("search did not filter")
        search.value="saved host"
        search.dispatchEvent(new Event("input"))
        search.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}))
        await until(()=>find("tabs").children.length===3)
        await until(()=>find("output").textContent==="<b>")
        const terminalTheme = document.documentElement.classList
        const lightBefore = terminalTheme.contains("light")
        for (const [light, foreground, background] of [
          [true, "rgb(32, 35, 38)", "rgb(250, 251, 247)"],
          [false, "rgb(229, 229, 229)", "rgb(18, 25, 32)"]
        ]) {
          terminalTheme.toggle("light", light)
          const [normal, reversed] = [...find("output").children].map(node=>getComputedStyle(node))
          if (normal.color !== foreground || getComputedStyle(find("screen")).backgroundColor !== background ||
              reversed.color !== background || reversed.backgroundColor !== foreground)
            throw Error("terminal normal and reverse colors did not follow the theme")
        }
        terminalTheme.toggle("light", lightBefore)
        const savedCall=calls.find(c=>c[0]==="connect_saved")
        if(Object.keys(savedCall[1]).join()!=="id" || savedCall[1].id!=="test-host") throw Error("saved host request leaked data")
        const sshTabs = [...find("tabs").querySelectorAll("[data-session-tab]")]
        const activeBeforeDrag = find("tabs").querySelector('[aria-current=true]').parentElement.dataset.sessionTab
        if (!drag(sshTabs[0], sshTabs[1]) ||
            find("tabs").querySelector("[data-session-tab]").dataset.sessionTab !== sshTabs[1].dataset.sessionTab ||
            find("tabs").querySelector('[aria-current=true]').parentElement.dataset.sessionTab !== activeBeforeDrag)
          throw Error("SSH tab reorder changed the active session or failed to reorder")
        const currentTab=find("tabs").querySelector('[aria-current=true]')
        currentTab.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}))
        if(find("session-menu").hidden) throw Error("session actions not available")
        document.querySelector('[data-session-action="rename"]').click()
        const rename=find("rename-session")
        rename.elements.nickname.value="Renamed"
        rename.requestSubmit()
        if(find("tabs").querySelector('[aria-current=true]').textContent!=="Renamed") throw Error("session rename lost")
        find("tabs").querySelector('[aria-current=true]').dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}))
        document.querySelector('[data-session-action="reconnect"]').click()
        await until(()=>calls.some(c=>c[1].op==="close" && c[1].id===3))
        await until(()=>find("output").textContent==="<b>")
        if(find("tabs").querySelector('[aria-current=true]').textContent!=="Renamed") throw Error("session title lost on reconnect")
        await until(()=>find("status").textContent==="已连接")
        find("host-search").value = "local note"
        find("host-search").dispatchEvent(new Event("input"))
        find("host-search").dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}))
        await until(()=>!find("note").hidden)
        if(find("note-editor-view").querySelector("article b") || !find("terminal").hidden) throw Error("note was not isolated from SSH output")
        if (find("status").textContent) throw Error("SSH status leaked into Markdown")
        const activeNoteTab = find("tabs").querySelector('[aria-current="true"]').parentElement
        const tabsBounds = find("tabs").getBoundingClientRect()
        const activeBounds = activeNoteTab.getBoundingClientRect()
        if (activeBounds.right > tabsBounds.right + 1 || activeBounds.left < tabsBounds.left - 1)
          throw Error("active note tab is clipped")
        const noteView = find("note-editor-view")
        if (!noteView.querySelector("[data-note-draft]").hidden || !noteView.querySelector(".note-readonly").hidden)
          throw Error("opened note still offers a read-only mode")
        try { await until(()=>noteView.querySelector(".note-draft-pane").dataset.ready==="true") }
        catch(error) { throw Error(String(error) + " " + JSON.stringify(window.draftDiagnostics)) }
        if (noteView.querySelector(".note-draft-pane iframe").getAttribute("sandbox") !== "allow-scripts")
          throw Error("shared editor frame lost its isolation")
        noteView.querySelector(".note-draft-pane iframe").contentWindow.postMessage({type:"editor-smoke"},"*")
        await until(()=>window.editorSmoke)
        if (!editorSmoke.outline || !editorSmoke.edited || editorSmoke.saveDisabled)
          throw Error("shared editor outline, replace, or save control failed")
        await until(()=>calls.some(([command,args])=>command==="save_note" && args.id==="note-id"))
        const draftFrame = noteView.querySelector("iframe")
        draftFrame.contentWindow.postMessage({type:"editor-locale-setup"}, "*")
        await until(()=>window.editorLocaleReady)
        const draftProjectRow = document.querySelector('[data-note="note-id"]')
        draftProjectRow.dispatchEvent(new MouseEvent("contextmenu", {bubbles:true,cancelable:true}))
        const openAction = find("project-menu").querySelector("button")
        const activeDraftTab = find("tabs").querySelector('[aria-current="true"]')
        const closeDraftTab = activeDraftTab.nextElementSibling
        for (const [language, locale, action, undo, close, draft, searchLabel, menuLabel] of [
          ["en", "en", "Open", "Undo", "Close Local note", "Draft", "Find", "Paragraph"],
          ["zh", "zh-Hans", "打开", "撤销", "关闭 Local note", "草稿", "查找", "正文"]
        ]) {
          // This is the callback the settings window invokes on the workspace.
          applyUiPreferences({...uiPreferences, language})
          if (openAction.textContent !== action || closeDraftTab.getAttribute("aria-label") !== close ||
              activeDraftTab.textContent !== "Local note" ||
              noteView.querySelector(".note-readonly").textContent !== draft ||
              find("tabs").querySelector('[aria-current="true"]') !== activeDraftTab ||
              noteView.querySelector("iframe") !== draftFrame)
            throw Error("workspace language refresh changed tabs or left stale controls")
          window.draftState = null
          draftFrame.contentWindow.postMessage({type:"editor-state"}, "*")
          await until(()=>window.draftState)
          if (!draftState.edited || draftState.language !== locale || draftState.undo !== undo ||
              !draftState.retained || draftState.searchLabel !== searchLabel || draftState.menuLabel !== menuLabel)
            throw Error("editor localization lost the draft or left stale toolbar labels")
        }
        hideProjectMenu()
        window.draftState = null
        const sshTab = [...find("tabs").querySelectorAll("span > button:first-child")].find(tab=>tab.textContent==="Renamed")
        sshTab.click()
        find("tabs").querySelector('[aria-label="关闭 Local note"]').previousElementSibling.click()
        if (noteView.querySelector("iframe") !== draftFrame || noteView.querySelector(".note-draft-pane").dataset.ready !== "true")
          throw Error("switching tabs destroyed the in-memory draft")
        document.querySelector('[data-theme="light"]').click()
        await delay()
        draftFrame.contentWindow.postMessage({type:"editor-state"}, "*")
        await until(()=>window.draftState)
        if (!draftState.edited || !draftState.light) throw Error("draft text or theme did not survive switching tabs")
        const exportRequests = () => calls.filter(c=>c[0]==="preview_note_panel" && c[1].request.kind==="export")
        find("note-editor-view").querySelector('[data-note-export]').click()
        await until(()=>exportRequests().length === 1)
        const exportRequest = exportRequests()[0][1].request
        if (!exportRequest.text.includes("编辑验证") || exportRequest.title !== "Local note" || "path" in exportRequest)
          throw Error("Markdown export did not send the active draft and title")
        if (find("note-file-preview").open) throw Error("Markdown export opened a second dialog")
        window.cancelNotePanel = true
        const noteMenu = noteView.querySelector('.note-menu')
        noteMenu.open = true
        noteMenu.querySelector('[data-note-export]').focus()
        noteMenu.querySelector('[data-note-export]').click()
        await until(()=>exportRequests().length === 2 && document.activeElement === noteMenu.querySelector('summary'))
        if (find("note-file-preview").open) throw Error("cancelling the panel opened a preview")
        window.cancelNotePanel = false
        draftFrame.contentWindow.postMessage({type:"editor-image"}, "*")
        await until(()=>window.imageNoteBody)
        if (find("note-file-preview").open) throw Error("inserting a picture opened a preview")
        if (!window.imageNoteBody.includes("attachment://"+"a".repeat(64))) throw Error("image reference was not persisted")
        window.draftState = null
        draftFrame.contentWindow.postMessage({type:"editor-image-check"}, "*")
        await until(()=>window.draftState?.imageLoaded)
        find("note-editor-view").querySelector('[data-note-import]').click()
        const fileInput = find("note-file-input")
        const files = new DataTransfer()
        files.items.add(new File(["# Imported fixture"],"example.md",{type:"text/markdown"}))
        fileInput.files = files.files
        fileInput.dispatchEvent(new Event("change"))
        await until(()=>find("note-file-content").textContent.includes("Imported fixture"))
        find("note-file-preview").querySelector("[data-dismiss]").click()
        document.querySelector('[data-theme="dark"]').click()
        noteView.querySelector(".segments button:last-child").click()
        noteView.querySelector(".segments button:first-child").click()
        noteView.querySelector("button[data-note-title]").click()
        if (!find("project-preview").open || find("project-title").textContent !== "编辑便签") throw Error("note metadata form did not open")
        find("project-preview").querySelector("[data-dismiss]").click()
        const originalNoteRow = [...find("hosts").querySelectorAll("[data-project-row]")]
          .find(row=>row.getAttribute("aria-label").startsWith("Local note"))
        const openNoteMenu = row => row.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}))
        const noteMenuAction = label => [...find("project-menu").querySelectorAll("button")].find(control=>control.textContent===label)
        openNoteMenu(originalNoteRow)
        noteMenuAction("复制便签").click()
        const copiedRow = () => [...find("hosts").querySelectorAll("[data-project-row]")]
          .find(row=>row.getAttribute("aria-label").startsWith("Local note 副本"))
        await until(()=>copiedRow()?.getAttribute("aria-current")==="true" &&
          find("tabs").querySelector('[aria-current=true]')?.textContent === "Local note 副本")
        if (!calls.some(([command,args])=>command==="duplicate_note" && args.id==="note-id" && args.suffix==="副本"))
          throw Error("copy did not invoke the note duplication command")
        const copyRow = copiedRow()
        if (copyRow.closest("details").querySelector("summary").dataset.group !== originalNoteRow.closest("details").querySelector("summary").dataset.group ||
            !find("note-editor-view").querySelector(".note-tab-view:not([hidden]) pre.note-paper").textContent.includes("literal"))
          throw Error("copy did not retain the original group or body")
        openNoteMenu(copyRow)
        noteMenuAction("删除").click()
        find("project-delete-preview").querySelector("[data-dismiss]").click()
        await until(()=>document.activeElement === copyRow)
        if (!copiedRow() || copyRow.getAttribute("aria-current") !== "true") throw Error("cancel lost the copied note selection")
        openNoteMenu(copyRow)
        noteMenuAction("删除").click()
        if (find("project-delete-confirm").disabled) throw Error("saved copy cannot be deleted")
        find("project-delete-preview").querySelector("[data-dismiss]").click()
        document.dispatchEvent(new KeyboardEvent("keydown", {key:"w", metaKey:true, bubbles:true, cancelable:true}))
        await until(()=>find("tabs").querySelector('[aria-current=true]')?.textContent === "Local note")
        if (document.activeElement !== find("tabs").querySelector('[aria-current=true]'))
          throw Error("closing the active note with Command-W did not focus the remaining note")
        window.rejectNoteSave = true
        const beforeFailure = calls.filter(([command])=>command==="save_note").length
        draftFrame.contentWindow.postMessage({type:"editor-write",text:"retry fixture"}, "*")
        await until(()=>calls.filter(([command])=>command==="save_note").length > beforeFailure)
        await until(()=>find("note-editor-view").querySelector(".note-draft-status").textContent.includes("草稿已保留"))
        const beforeClose = calls.filter(([command])=>command==="save_note").length
        find("tabs").querySelector('[aria-label="关闭 Local note"]').click()
        await until(()=>calls.filter(([command])=>command==="save_note").length > beforeClose)
        if (!find("tabs").querySelector('[aria-label="关闭 Local note"]')) throw Error("failed save closed the note")
        await window.flushNotesBeforeExit()
        if (!calls.some(([command,args])=>command==="finish_workspace_exit" && args.proceed === false))
          throw Error("failed save did not cancel native termination")
        window.rejectNoteSave = false
        const beforeQuit = calls.length
        window.holdQuitSyncState = true
        const quit = window.flushNotesBeforeExit()
        await until(()=>window.resumeQuitSyncState)
        draftFrame.contentWindow.postMessage({type:"editor-write",text:"last edit during sync lookup",deferSave:true}, "*")
        await until(()=>[...find("note-editor-view").querySelectorAll(".note-draft-status")].some(status=>status.textContent.includes("有未保存")))
        window.holdQuitSyncState = false
        window.resumeQuitSyncState()
        await quit
        document.body.inert = false
        const quitCalls = calls.slice(beforeQuit).map(([command]) => command)
        if (quitCalls[0] !== "wait_for_workspace_sync" || quitCalls.indexOf("save_note") < 1)
          throw Error("explicit quit did not wait for workspace sync before saving the draft")
        if (!calls.some(([command,args])=>command==="finish_workspace_exit" && args.proceed)) throw Error("explicit quit did not finish")
        if (!calls.some(([command,args])=>command==="save_note" && args.text.includes("retry fixture")))
          throw Error("retry lost the latest note draft")
        if (!calls.slice(beforeQuit).filter(([command])=>command==="save_note").at(-1)?.[1].text.includes("last edit during sync lookup"))
          throw Error("explicit quit lost an edit made during sync lookup")
        find("tabs").querySelector('[aria-label="关闭 Local note"]').click()
        await until(()=>!find("terminal").hidden)
        projectRow("note-id").dispatchEvent(new MouseEvent("dblclick",{bubbles:true}))
        const reopenedNote = () => find("note-editor-view").querySelector(".note-tab-view:not([hidden])")
        try {
          await until(()=>reopenedNote()?.querySelector("article.note-paper img")?.naturalWidth === 1)
        } catch (error) {
          throw Error(String(error) + JSON.stringify({
            body: reopenedNote()?.querySelector("pre.note-paper")?.textContent,
            paper: reopenedNote()?.querySelector("article.note-paper")?.innerHTML,
            requests: calls.filter(([command])=>command==="read_note" || command==="read_note_image").slice(-5)
          }))
        }
        await until(()=>reopenedNote()?.querySelector(".note-draft-pane")?.dataset.ready === "true")
        window.draftState = null
        reopenedNote().querySelector("iframe").contentWindow.postMessage({type:"editor-image-check"}, "*")
        await until(()=>window.draftState?.imageLoaded)
        const noteInEditor = reopenedNote()
        noteInEditor.querySelector("iframe").contentWindow.postMessage({type:"editor-write",text:"last menu edit",deferSave:true}, "*")
        await until(()=>noteInEditor.querySelector(".note-draft-status").textContent.includes("有未保存"))
        const menuSave = noteInEditor.querySelector("[data-note-save]")
        if (menuSave.disabled) throw Error("saved note menu cannot save")
        window.rejectNoteSave = true
        menuSave.click()
        const noteStatus = noteInEditor.querySelector(".note-draft-status")
        await until(()=>!noteStatus.hidden && noteStatus.textContent.includes("草稿已保留"))
        window.rejectNoteSave = false
        menuSave.click()
        await until(()=>!noteStatus.hidden && noteStatus.textContent.includes("便签已保存"))
        find("tabs").querySelector('[aria-label="关闭 Local note"]').click()
        await until(()=>!find("terminal").hidden)
        find("host-search").value = ""
        find("host-search").dispatchEvent(new Event("input"))
        find("new-session").click()
        document.querySelector('[data-project="note"]').click()
        find("project-fields").querySelector("[data-preview-name]").value = "CRUD fixture"
        find("save-project-group").click()
        await until(()=>find("tabs").querySelector('[aria-current=true]')?.textContent === "CRUD fixture")
        openNoteMenu(projectRow("created-note-id"))
        noteMenuAction("重命名").click()
        find("project-fields").querySelector("[data-preview-name]").value = "Renamed fixture"
        find("save-project-group").click()
        await until(()=>find("tabs").querySelector('[aria-current=true]')?.textContent === "Renamed fixture")
        openNoteMenu(projectRow("created-note-id"))
        noteMenuAction("删除").click()
        find("project-delete-confirm").click()
        await until(()=>!projectRow("created-note-id"))
        const noteChanges = calls.filter(([command])=>command==="change_note").map(([,details])=>details.change.kind)
        if (noteChanges.join() !== "create,rename,delete") throw Error("normal note CRUD did not use the archive command")

        search.value = "test database"
        search.dispatchEvent(new Event("input"))
        search.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}))
        if (find("project-workspace-preview").hidden || document.querySelector("[data-engine]").textContent !== "Test database")
          throw Error("database tree project did not open by keyboard")
        if (find("status").textContent) throw Error("SSH status leaked into database preview")
        find("close-project-workspace").click()
        find("new-session").click()
        const chooser=find("project-chooser")
        if(chooser.querySelectorAll("[data-project]").length!==6) throw Error("project chooser count changed")
        const candidateKey = new KeyboardEvent("keydown",{key:"3",bubbles:true,cancelable:true})
        Object.defineProperty(candidateKey,"keyCode",{value:229})
        document.activeElement.dispatchEvent(candidateKey)
        if (!chooser.open || find("project-preview").open) throw Error("chooser consumed an IME candidate key")
        document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"ArrowRight",bubbles:true,cancelable:true}))
        if(document.activeElement.dataset.project!=="mysql") throw Error("project chooser arrow navigation failed")
        document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"3",bubbles:true,cancelable:true}))
        if(!find("project-preview").open || find("project-title").textContent!=="PostgreSQL" || find("project-fields").querySelector("[data-preview-port]").value!=="5432")
          throw Error("PostgreSQL preview did not open")
        find("preview-project-workspace").click()
        if(find("project-workspace-preview").hidden) throw Error("database workspace preview did not open")
        const objects = find("database-objects")
        if (objects.hidden) throw Error("database objects sidebar did not open")
        const objectSearch = find("database-object-search")
        objectSearch.value = "missing"
        objectSearch.dispatchEvent(new Event("input"))
        if (objects.querySelector("p").hidden) throw Error("database object search did not show an empty state")
        objectSearch.value = ""
        objectSearch.dispatchEvent(new Event("input"))
        const filters = document.querySelector(".database-filters form")
        filters.elements.column.value = "status"
        filters.elements.column.dispatchEvent(new Event("change"))
        if (filters.elements.value.disabled) throw Error("database filter value remained disabled")
        filters.elements.value.value = "pending"
        filters.requestSubmit()
        if (document.querySelector(".database-results tbody").rows.length !== 1) throw Error("database fixture filter did not apply")
        filters.reset()
        if (document.querySelector(".database-results tbody").rows.length !== 2) throw Error("database fixture filter did not clear")
        const sqlMode = [...document.querySelectorAll(".database-modes button")].find(button=>button.textContent==="SQL")
        sqlMode.click()
        if(document.querySelector(".database-sql").hidden || document.querySelector(".database-results").hidden) throw Error("SQL pane did not open")
        const resultTable = document.querySelector(".database-results table")
        resultTable.querySelector("th button").click()
        resultTable.querySelector("th button").click()
        if (resultTable.tBodies[0].rows[0].cells[0].textContent !== "2")
          throw Error("database column sort did not reverse rows")
        const firstCell = resultTable.tBodies[0].rows[0].cells[0]
        firstCell.click()
        resultTable.tBodies[0].rows[1].cells[0].dispatchEvent(new MouseEvent("click",{shiftKey:true,bubbles:true}))
        if (resultTable.querySelectorAll('tr[aria-selected="true"]').length !== 2)
          throw Error("database multi-row selection failed")
        firstCell.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}))
        if (find("project-menu").hidden || !find("project-menu").textContent.includes("复制所选行及表头"))
          throw Error("database copy commands missing")
        document.activeElement.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true,cancelable:true}))
        firstCell.dispatchEvent(new MouseEvent("dblclick",{bubbles:true}))
        if (!find("database-cell-detail").open || find("database-cell-value").textContent !== "2")
          throw Error("database cell detail did not show the selected value")
        find("database-cell-detail").close()
        document.querySelector(".database-modes button:nth-child(2)").click()
        document.querySelector(".database-tools [data-db-export]").click()
        if (find("database-export-example").textContent.split(String.fromCharCode(13,10))[0] !== '"字段","类型","允许空值"')
          throw Error("structure CSV exported the wrong header")
        find("database-export-preview").close()
        sqlMode.click()
        const previewSql = document.querySelector(".database-sql textarea")
        const originalSql = previewSql.value
        previewSql.value = "SEL"
        previewSql.setSelectionRange(3,3)
        previewSql.dispatchEvent(new Event("input"))
        if (find("sql-completions").hidden || find("sql-completions").textContent !== "SELECT")
          throw Error("SQL completion did not match keyword prefix")
        previewSql.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",bubbles:true,cancelable:true}))
        if (previewSql.value !== "SELECT" || document.querySelector(".sql-keyword")?.textContent !== "SELECT")
          throw Error("SQL keyboard completion or syntax highlighting failed")
        previewSql.value = originalSql
        previewSql.dispatchEvent(new Event("input"))
        previewSql.setSelectionRange(0,6)
        document.querySelector("[data-sql-review]").click()
        if (!find("sql-review-preview").open || find("sql-review-scope").value !== "selection" ||
            find("sql-review-statement").textContent !== "SELECT")
          throw Error("SQL confirmation did not reflect the selected range")
        find("sql-review-preview").querySelector("[data-dismiss]").click()
        previewSql.value = "SELECT ';';  SELECT 2;"
        previewSql.setSelectionRange(13,13)
        document.querySelector("[data-sql-review]").click()
        if (find("sql-review-scope").value !== "current" || find("sql-review-statement").textContent !== "SELECT 2;")
          throw Error("SQL confirmation did not respect quoted semicolons and caret range")
        find("sql-review-preview").close()
        previewSql.setSelectionRange(11,13)
        document.querySelector("[data-sql-review]").click()
        if (find("sql-review-scope").value !== "selection" ||
            find("sql-review-statement").textContent !== "请选择 SQL，或点击运行全部")
          throw Error("SQL confirmation treated a whitespace selection as all SQL")
        find("sql-review-scope").value = "all"
        find("sql-review-scope").dispatchEvent(new Event("change"))
        if (find("sql-review-statement").textContent !== previewSql.value)
          throw Error("SQL confirmation did not preview the complete editor after choosing all")
        find("sql-review-preview").close()
        const dbState = document.querySelector("[data-db-state]")
        function showDatabaseState(state) {
          dbState.value = state
          dbState.dispatchEvent(new Event("change"))
        }
        showDatabaseState("paged")
        document.querySelector(".database-modes button").click()
        if (document.querySelector(".database-results tbody").rows.length !== 20)
          throw Error("database page size was not 20")
        const nextPage = document.querySelector("[data-db-next]")
        nextPage.click()
        nextPage.click()
        if (!nextPage.disabled || document.querySelector(".database-results tbody").rows.length !== 2)
          throw Error("last database page did not show its remainder or disable next")
        document.querySelector(".database-tools [data-db-export]").click()
        if (!find("database-export-example").textContent.includes('"41"') || find("database-export-example").textContent.includes('"1"'))
          throw Error("CSV preview exported rows outside the current page")
        find("database-export-preview").close()
        const dbObjects = find("database-objects").querySelectorAll("details button")
        dbObjects[1].click()
        if (document.querySelector("[data-db-page]").textContent !== "1–20")
          throw Error("second database object inherited the first object's page")
        dbObjects[0].click()
        if (document.querySelector("[data-db-page]").textContent !== "41–42")
          throw Error("first database object did not restore its page")
        showDatabaseState("no-object")
        const dbModes = [...document.querySelectorAll(".database-modes button")]
        if (!dbModes.slice(0,3).every(button=>button.disabled) || dbModes[3].disabled)
          throw Error("database modes did not respect missing object")
        showDatabaseState("busy")
        if (!document.querySelector(".database-results").hidden || document.querySelector(".database-stop").disabled)
          throw Error("busy database displayed stale results or hid cancellation")
        dbState.dispatchEvent(new KeyboardEvent("keydown",{key:".",metaKey:true,bubbles:true,cancelable:true}))
        if (dbState.value !== "57014" || !document.querySelector(".database-stop").disabled)
          throw Error("database stop shortcut did not cancel preview")
        showDatabaseState("empty")
        const notice = document.querySelector(".database-notice [role=status]")
        if (notice.textContent !== "查询返回空结果集。") throw Error("empty query result message incorrect")
        document.querySelector(".database-sql [data-db-export]").click()
        if (find("database-export-example").textContent !== '"id","name","status"')
          throw Error("SQL query with no rows did not export its headers")
        find("database-export-preview").close()
        showDatabaseState("affected")
        if (notice.textContent !== "影响 0 行。") throw Error("zero affected rows message incorrect")
        showDatabaseState("object-error")
        if (find("database-objects").querySelector("p").hidden) throw Error("missing object-load error")
        showDatabaseState("08006")
        if (!document.querySelector("[data-sql-review]").disabled) throw Error("disconnected preview allows query confirmation")
        document.querySelector("[data-db-retry]").click()
        document.querySelector(".database-sql [data-db-export]").click()
        const csv = find("database-export-example").textContent
        if (!find("database-export-preview").open || !csv.includes('Example ""item""' + String.fromCharCode(34) + ",") ||
            !csv.includes(String.fromCharCode(13,10)) || find("database-export-filename").value !== "postgres-result.csv")
          throw Error("SQL export preview lost quote, null or line-ending handling")
        find("database-export-preview").close()
        const separator = document.querySelector(".sql-divider")
        const initialSqlHeight = previewSql.closest(".database-sql").offsetHeight
        if (initialSqlHeight !== 340) throw Error("SQL editor did not open at the larger default height")
        separator.dispatchEvent(new KeyboardEvent("keydown",{key:"ArrowDown",bubbles:true,cancelable:true}))
        if (separator.getAttribute("aria-valuenow") !== String(initialSqlHeight + 8)) throw Error("SQL separator keyboard resize did not work")
        search.value = ""
        search.dispatchEvent(new Event("input"))
        const previewTab = title => [...find("tabs").querySelectorAll("button[aria-current]")].find(tab=>tab.textContent===title)
        const closePreviewTab = title => previewTab(title)?.nextElementSibling.click()
        const openTreePreview = id => find("hosts").querySelector('[data-project-row="'+id+'"]').dispatchEvent(new MouseEvent("dblclick"))
        previewSql.focus()
        previewSql.setSelectionRange(13,13)
        const originalObject = find("database-objects").querySelector('button[aria-current="true"]')?.textContent
        openTreePreview("auth-id")
        openTreePreview("second-db-id")
        if (!previewTab("PostgreSQL") || !previewTab("Test authenticator") || !previewTab("Test MySQL"))
          throw Error("mixed preview tabs did not coexist")
        const orderedTabKinds = [...find("tabs").children].map(tab=>tab.dataset.previewTab || (tab.dataset.sessionTab ? "ssh" : "note"))
        if (orderedTabKinds.join(",") !== "postgres,mysql,ssh,ssh,ssh,auth")
          throw Error("mixed tabs did not follow native workspace order")

        previewTab("Test authenticator").click()
        if (projectRow("auth-id").getAttribute("aria-current") !== "true" || projectRow("second-db-id").getAttribute("aria-current") !== "false")
          throw Error("activating an authenticator tab did not update the tree selection")
        previewTab("PostgreSQL").click()
        if (previewSql.value !== "SELECT ';';  SELECT 2;" ||
            document.querySelector(".database-sql textarea") !== previewSql || document.activeElement !== previewSql ||
            previewSql.selectionStart !== 13 || find("database-objects").querySelector('button[aria-current="true"]')?.textContent !== originalObject)
          throw Error("returning to database tab lost its SQL draft or object")
        closePreviewTab("Test authenticator")
        if (previewTab("Test authenticator") || !previewTab("Test MySQL") ||
            previewTab("PostgreSQL").getAttribute("aria-current") !== "true")
          throw Error("closing a background project tab disturbed the current database")
        closePreviewTab("Test MySQL")
        find("close-project-workspace").click()
        if (!find("database-close-preview").open) throw Error("closing changed SQL did not show confirmation")
        find("database-close-preview").querySelector("[data-dismiss]").click()
        if (find("project-workspace-preview").hidden || !previewSql.value.includes("SELECT 2;"))
          throw Error("cancelling database close lost the draft")
        find("close-project-workspace").click()
        find("database-close-confirm").click()
        find("settings-button").click()
        await until(()=>find("settings-dialog").open)
        const language = document.querySelector('[data-settings-panel="appearance"] > label > select:not([id])')
        language.value = "en"
        language.dispatchEvent(new Event("change"))
        if (document.documentElement.lang !== "en" || find("settings-title").textContent !== "Appearance" ||
            [...document.querySelectorAll("[data-sync-reveal]")].some(button => button.textContent !== "Show"))
          throw Error("English settings localization did not apply")
        language.value = "zh"
        language.dispatchEvent(new Event("change"))
        if (document.documentElement.lang !== "zh-Hans" || find("settings-title").textContent !== "外观")
          throw Error("Chinese settings localization did not restore")
        const projectView = find("project-view-mode")
        projectView.querySelector("[data-project-view=category]").click()
        if (!find("hosts").querySelector('[data-group="数据库"]')) throw Error("category workspace did not regroup projects")
        projectView.querySelector("[data-project-view=group]").click()
        document.querySelector('[data-settings="terminal"]').click()
        if(document.querySelector('[data-settings-panel="terminal"]').hidden) throw Error("settings tab did not change")
        const terminalSize = find("terminal-size")
        terminalSize.value = 28
        terminalSize.dispatchEvent(new Event("change"))
        if (getComputedStyle(find("output")).fontSize !== "28px") throw Error("terminal font size did not apply")
        const terminalFont = find("terminal-font")
        terminalFont.value = "Monaco"
        terminalFont.dispatchEvent(new Event("change"))
        if (!getComputedStyle(find("output")).fontFamily.includes("Monaco")) throw Error("terminal font did not apply")
        const confirmPaste = find("terminal-confirm-paste")
        confirmPaste.checked = false
        confirmPaste.dispatchEvent(new Event("change"))
        find("restore-terminal").click()
        if (confirmPaste.checked || getComputedStyle(find("output")).fontSize !== "14px" || !getComputedStyle(find("output")).fontFamily.includes("Source Code Pro"))
          throw Error("terminal preference reset failed")
        document.querySelector('[data-interface-size="2"]').click()
        if (document.documentElement.style.getPropertyValue("--interface-adjust") !== "2px")
          throw Error("interface size did not apply")
        document.querySelector('[data-interface-size="0"]').click()
        document.querySelector('[data-settings="sync"]').click()
        if (find("sync-settings-content").hidden || !find("sync-locked").hidden)
          throw Error("unlocked workspace could not access sync preview")
        const keyField = find("sync-secret-key")
        const showKey = keyField.parentElement.querySelector("[data-sync-reveal]")
        const copyKey = keyField.parentElement.querySelector("[data-sync-copy]")
        const credentialSample = crypto.randomUUID()
        let copiedKey = false
        Object.defineProperty(navigator, "clipboard", {
          configurable: true, value: {writeText: async value => { copiedKey = value === credentialSample }}
        })
        if (!showKey.disabled || !copyKey.disabled || keyField.type !== "password")
          throw Error("empty sync credential should be masked and unavailable")
        keyField.value = credentialSample
        keyField.dispatchEvent(new Event("input"))
        showKey.click()
        if (keyField.type !== "text") throw Error("sync credential did not reveal")
        copyKey.click()
        await until(()=>copiedKey)
        showKey.click()
        if (keyField.type !== "password") throw Error("sync credential did not hide")
        delete navigator.clipboard
        document.querySelector('[data-sync="onedrive"]').click()
        const loginExample = document.querySelector('[data-sync-action="login"]')
        loginExample.click()
        if (!find("onedrive-preview-state").textContent.includes("已连接"))
          throw Error("OneDrive preview did not show the connected state")
        find("sync-fixture-outcome").value = "conflict"
        document.querySelector('[data-sync-panel="onedrive"] [data-sync-action="sync"]').click()
        if (!find("sync-rebuild-preview").open) throw Error("sync conflict did not show rebuild confirmation")
        find("sync-rebuild-cancel").click()
        find("preview-quit-sync").click()
        find("preview-quit-sync-error").click()
        document.querySelector('[data-quit-choice="cancel"]').click()
        if (find("quit-sync-error").open || !find("sync-preview-status").textContent.includes("取消退出"))
          throw Error("quit after sync failure did not cancel")
        document.querySelector('[data-sync-action="disconnect"]').click()
        if (!find("onedrive-preview-state").textContent.includes("未登录"))
          throw Error("OneDrive preview did not restore signed-out state")
        keyField.value = ""
        keyField.dispatchEvent(new Event("input"))
        find("sync-fixture-outcome").value = "success"
        document.querySelector('[data-sync="s3"]').click()
        find("settings-dialog").querySelector("[data-dismiss]").click()
        if (find("settings-dialog").open) throw Error("settings close button did not dismiss")
        find("toggle-sidebar").click()
        if(!document.documentElement.classList.contains("sidebar-hidden")) throw Error("sidebar did not collapse")
        find("toggle-sidebar").click()
        const activeBeforeSync = find("tabs").querySelector('[aria-current="true"]').textContent
        document.dispatchEvent(new KeyboardEvent("keydown",{key:"r",metaKey:true,bubbles:true,cancelable:true}))
        await until(()=>find("settings-dialog").open)
        if (document.querySelector('[data-settings-panel="sync"]').hidden ||
            find("tabs").querySelector('[aria-current="true"]').textContent !== activeBeforeSync)
          throw Error("sync preview shortcut did not preserve the active SSH session")
        find("settings-dialog").close()
        document.dispatchEvent(new KeyboardEvent("keydown",{key:"f",metaKey:true,bubbles:true,cancelable:true}))
        await until(()=>find("history-preview").open && !find("history-error").hidden)
        if (find("history-text").textContent !== "<b>") throw Error("history fallback did not preserve screen output")
        find("history-query").value = "older marker"
        find("history-query").dispatchEvent(new Event("input"))
        find("history-retry").click()
        await until(()=>find("history-text").querySelector("mark")?.textContent==="older marker")
        if (!find("history-error").hidden || find("history-count").textContent!=="1 / 1")
          throw Error("history retry did not restore scrollback and search position")
        find("history-preview").querySelector("[data-dismiss]").click()
        await until(()=>document.activeElement===find("input"))
        function startUploadPreview() {
          find("tabs").querySelector('[aria-current="true"]').dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}))
          openUploadPreview({endpoint:{user:"fixture",address:"localhost"}})
          find("upload-simulate").click()
        }
        startUploadPreview()
        document.querySelector('[data-upload-choice="skip"]').click()
        if (!find("upload-conflict-path").textContent.endsWith("details.md"))
          throw Error("transfer preview did not advance after skipping")
        document.querySelector('[data-upload-choice="replace"]').click()
        if (!find("upload-result-counts").textContent.includes("完成 1，跳过 1"))
          throw Error("transfer preview counts did not reflect per-file choices")
        find("upload-result-preview").close()
        for (const [choice, expected] of [["replace","完成 2，跳过 0"],["cancel","未处理 2"]]) {
          startUploadPreview()
          find("upload-conflict-apply-batch").checked = true
          document.querySelector('[data-upload-choice="'+choice+'"]').click()
          if (!find("upload-result-counts").textContent.includes(expected))
            throw Error("transfer preview did not apply batch or cancel choice")
          find("upload-result-preview").close()
        }
        search.value = ""
        search.dispatchEvent(new Event("input"))
        find("hosts").querySelector('[data-project-row="auth-id"]').dispatchEvent(new MouseEvent("dblclick"))
        document.querySelector(".auth-actions button").click()
        if (!document.querySelector(".auth-preview-feedback").textContent.includes("模拟复制"))
          throw Error("authenticator copy preview feedback missing")
        document.querySelector("[data-preview-qr]").click()
        find("auth-qr-preview").querySelector("[data-dismiss]").click()
        if (find("auth-qr-preview").open) throw Error("authenticator QR preview did not close")
        document.querySelector("[data-preview-auth-edit]").click()
        const authFields = find("project-fields")
        if (authFields.querySelector("[data-auth-issuer]").value !== "PocketSSH" || authFields.querySelector("[data-auth-account]").value !== "example")
          throw Error("authenticator edit lost the project issuer or account")
        const authName = authFields.querySelector("[data-preview-name]")
        const authGroup = authFields.querySelector("[data-preview-group]").value
        authName.value = "Existing draft"
        authFields.querySelector(".preview-actions button").click()
        authFields.querySelector(".auth-preview-picker button:last-child").click()
        if (authName.value !== "Existing draft") throw Error("authenticator import cancel lost the draft")
        const authExample = label => [...authFields.querySelectorAll("button")].find(button=>button.textContent===label)
        authExample("填入无效链接").click()
        authFields.querySelector(".auth-uri button").click()
        if (!authFields.querySelector(".is-error") || authName.value !== "Existing draft")
          throw Error("invalid authenticator URI did not preserve the draft")
        authExample("填入示例链接").click()
        authFields.querySelector(".auth-uri button").click()
        if (authName.value !== "PocketSSH 示例" || authFields.querySelector("[data-preview-group]").value !== authGroup)
          throw Error("authenticator import failed to refresh sample fields or retain its group")
        find("project-preview").close()
        {
        const authDialog = document.createElement("dialog")
        const savedAuth = document.createElement("section")
        savedAuth.append(find("auth-fields").content.cloneNode(true))
        authDialog.append(savedAuth)
        document.body.append(authDialog)
        let outcome = "cancel"
        const sessionKey = crypto.randomUUID().replaceAll("-", "")
        const commands = []
        window.PocketSSHAuthenticatorPreview.mountSavedEditor(savedAuth, null, async (command, args) => {
          commands.push(command)
          if (command === "import_authenticator_uri" && args.uri !== "invalid-test-link")
            throw Error("incorrect URI")
          if (outcome === "cancel") return null
          if (outcome === "invalid") throw Error("No QR")
          return {item:{secret:sessionKey, issuer:"Screen fixture", account:"test",
            algorithm:"SHA1", digits:6, period:30}}
        })
        authDialog.showModal()
        const scan = savedAuth.querySelector(".preview-actions button")
        const keyField = savedAuth.querySelector("[data-auth-secret]")
        keyField.value = "existing draft"
        await scan.onclick()
        if (commands[0] !== "scan_authenticator_screen" || keyField.value !== "existing draft")
          throw Error("screen cancellation changed the active draft")
        outcome = "invalid"
        await scan.onclick()
        if (!savedAuth.querySelector(".auth-preview-feedback").textContent.includes("No QR") ||
            keyField.value !== "existing draft") throw Error("invalid screen capture lost draft")
        outcome = "success"
        await scan.onclick()
        if (keyField.value !== sessionKey || keyField.type !== "password")
          throw Error("screen result was not populated and masked")
        savedAuth.querySelector(".auth-key button").click()
        window.dispatchEvent(new Event("blur"))
        if (keyField.type !== "password") throw Error("backgrounded key remained visible")
        const uriInput = savedAuth.querySelector(".auth-uri input")
        uriInput.value = "invalid-test-link"
        await savedAuth.querySelector(".auth-uri button").onclick()
        if (commands.at(-1) !== "import_authenticator_uri" || uriInput.value)
          throw Error("saved editor URI import was not routed or cleared")
        authDialog.close()
        authDialog.remove()
        }
        find("close-project-workspace").click()
        const startup = window.PocketSSHStartupPreview.open("create")
        const startupForm = startup.querySelector("form")
        const startupError = startup.querySelector("[role=alert]")
        const draftPassword = String(performance.now()) + String(Math.random()).slice(2)
        if (!startupForm.elements.remember.checked || !startupForm.elements.migrate.checked)
          throw Error("startup did not use native creation defaults")
        startupForm.elements.password.value = draftPassword.slice(0,4)
        startupForm.requestSubmit()
        if (!startupError.textContent.includes("至少 6")) throw Error("startup did not validate minimum password length")
        startupForm.elements.password.value = draftPassword
        startupForm.elements.confirmation.value = draftPassword + "1"
        startupForm.requestSubmit()
        if (!startupError.textContent.includes("不一致")) throw Error("startup did not validate password confirmation")
        startupForm.elements.confirmation.value = draftPassword
        startupForm.requestSubmit()
        startup.querySelector("[data-cancel]").click()
        if (startupForm.hidden || !startupError.textContent.includes("取消"))
          throw Error("startup authorization cancel did not return to the form")
        startup.close()
        const fallback = window.PocketSSHStartupPreview.open("auto-unlock-failure")
        if (!fallback.querySelector("[role=alert]").textContent.includes("自动解锁失败"))
          throw Error("startup did not offer fallback after auto-unlock failure")
        fallback.querySelector("[data-sample-password]").click()
        fallback.querySelector("form").requestSubmit()
        if (fallback.querySelector("section").hidden) throw Error("startup fallback did not accept runtime sample")
        fallback.close()
        const tabCount = find("tabs").children.length
        function beginSSH() {
          find("new-session").click()
          document.querySelector('[data-project="ssh"]').click()
          const form = find("connect-form")
          const fields = form.elements
          if (fields.password.value || fields.passphrase.value || fields.pem.value || fields.saveHost.checked || !fields.remember.disabled)
            throw Error("SSH form retained inputs")
          fields.address.value = "fixture.invalid"
          fields.username.value = "fixture-user"
          fields.password.value = crypto.randomUUID()
          fields.saveHost.click()
          fields.remember.click()
          return form
        }
        const startSSH = calls.length
        const privateKeyForm = beginSSH()
        privateKeyForm.querySelector('[data-auth="key"]').click()
        privateKeyForm.elements.pem.value = ["fixture", "multiline"].join(String.fromCharCode(10))
        privateKeyForm.elements.pem.dispatchEvent(new Event("input"))
        privateKeyForm.querySelector('[data-dismiss]').click()
        const reopened = beginSSH()
        reopened.querySelector('[data-auth="key"]').click()
        reopened.elements.pem.value = ["fixture", "multiline"].join(String.fromCharCode(10))
        reopened.elements.pem.dispatchEvent(new Event("input"))
        find("save-ssh-host").click()
        await until(()=>!find("connect-dialog").open)
        if(calls.slice(startSSH).some(c=>c[0]==="connect") ||
           !calls.slice(startSSH).find(c=>c[0]==="save_host")?.[1].draft.hasCredential)
          throw Error("save-only did not persist a credential without opening a session")
        const startBoth = calls.length
        beginSSH().requestSubmit()
        await until(()=>!find("connect-dialog").open)
        if(calls.slice(startBoth).filter(c=>["save_host","connect"].includes(c[0])).map(c=>c[0]).join()!=="save_host,connect")
          throw Error("save-and-connect ran out of order")
        const row = find("hosts").querySelector('[data-project-row="new-host-0"]')
        row.dispatchEvent(new MouseEvent("dblclick",{bubbles:true}))
        await until(()=>calls.some(c=>c[0]==="connect_saved" && c[1].id==="new-host-0"))
        await until(()=>find("output").textContent==="<b>")
        const terminalBeforeDatabase = selected
        function connectDatabaseFixture() {
          find("new-session").click()
          document.querySelector('[data-project="postgres"]').click()
          const fields = find("project-fields")
          for (const [name,value] of [["host","localhost"],["user","fixture"],["database","fixture"]])
            fields.querySelector('[data-db-field='+name+']').value = value
          find("connect-database").click()
        }
        connectDatabaseFixture()
        await until(()=>previewProject?.databaseHandle === 77 && find("database-objects").textContent.includes("public.example"))
        const dbTab = previewProject
        const objectEntry = [...find("database-objects").querySelectorAll("button")].find(button=>button.textContent === "public.example")
        objectEntry.click()
        await until(()=>dbTab.view.querySelector("tbody").textContent.includes("database fixture row"))
        const browseView = dbTab.view.querySelector(".database-tools")
        const browseFilters = browseView.querySelector("form")
        browseFilters.elements.sort.value = "Real result"
        browseFilters.elements.column.value = "Real result"
        browseFilters.elements.column.dispatchEvent(new Event("change"))
        browseFilters.elements.value.value = "filter fixture"
        browseFilters.requestSubmit()
        await until(()=>calls.some(([command,args])=>command==="database" && args.request.selection?.filter_value==="filter fixture"))
        await until(()=>!dbTab.view.querySelector("[data-db-next]").disabled)
        dbTab.view.querySelector("[data-db-next]").click()
        await until(()=>dbTab.view.querySelector("[data-db-page]").textContent === "2")
        const secondEntry = [...find("database-objects").querySelectorAll("button")].find(button=>button.textContent === "public.second")
        secondEntry.click()
        await until(()=>dbTab.view.querySelector("tbody").textContent.includes("other table row"))
        objectEntry.click()
        await until(()=>browseView.querySelector("strong").textContent === "public.example" &&
          dbTab.view.querySelector("[data-db-page]").textContent === "2")
        const lastBrowse = calls.filter(([command,args])=>command==="database" && args.request.op==="preview").at(-1)[1].request
        if (lastBrowse.selection.offset !== 20 || lastBrowse.selection.sort_column !== "Real result" ||
            lastBrowse.selection.filter_value !== "filter fixture")
          throw Error("database did not restore table-specific browse settings")
        const sqlEditor = dbTab.view.querySelector("textarea")
        sqlEditor.value = "SELECT 43"
        dbTab.view.querySelector(".database-modes button:nth-child(4)").click()
        window.delayDatabaseFixture = true
        dbTab.view.querySelector(".database-sql .feature-bar button").click()
        await until(()=>calls.some(([command,args])=>command==="database" && args.request.sql==="SELECT 43" && args.request.op==="query"))
        sqlEditor.focus()
        sqlEditor.dispatchEvent(new KeyboardEvent("keydown",{key:".",metaKey:true,bubbles:true,cancelable:true}))
        await until(()=>calls.some(([command,args])=>command==="database" && args.request.op==="cancel"))
        objectEntry.click()
        secondEntry.click()
        await until(()=>dbTab.view.querySelector("tbody").textContent.includes("other table row"))
        if (browseView.querySelector("strong").textContent !== "public.second") throw Error("queued table title differed from result")
        dbTab.view.querySelector(".database-modes button:nth-child(4)").click()
        sqlEditor.value = "SELECT 42"
        dbTab.view.querySelector(".database-sql .feature-bar button").click()
        await until(()=>calls.some(([command,args])=>command==="database" && args.request.op==="query"))
        await until(()=>!dbTab.view.querySelector(".database-sql .feature-bar button").disabled)
        const databaseResultRows = [...dbTab.view.querySelectorAll("tbody tr")]
        if (databaseResultRows.length !== 3) throw Error("database multiselect fixture did not render three rows")
        const copiedDatabaseResults = []
        Object.defineProperty(navigator, "clipboard", {
          configurable: true, value: { writeText: async text => copiedDatabaseResults.push(text) }
        })
        databaseResultRows[0].cells[0].click()
        databaseResultRows[2].cells[0].dispatchEvent(new MouseEvent("click",{metaKey:true,bubbles:true}))
        databaseResultRows[2].cells[0].dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}))
        const copyAction = label => [...find("project-menu").querySelectorAll("button")].find(control=>control.textContent===label)
        copyAction("复制所选行").click()
        databaseResultRows[0].cells[0].dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true}))
        copyAction("复制所选行及表头").click()
        databaseResultRows[0].cells[0].dispatchEvent(new KeyboardEvent("keydown",{key:"c",metaKey:true,bubbles:true,cancelable:true}))
        const dbTabSeparator = String.fromCharCode(9)
        const dbLineSeparator = String.fromCharCode(10)
        const expectedRows = [
          ["database fixture row","NULL"].join(dbTabSeparator),
          ["third","value","tab"].join(dbTabSeparator)
        ].join(dbLineSeparator)
        if (JSON.stringify(copiedDatabaseResults) !== JSON.stringify([
          expectedRows, ["Real result","Other"].join(dbTabSeparator) + dbLineSeparator + expectedRows, expectedRows
        ])) throw Error("database multiselect copy lost row order, header, NULL, or tabs")
        delete navigator.clipboard
        dbTab.view.querySelector(".database-sql [data-db-export]").click()
        await until(()=>calls.some(([command,args])=>command==="database_export_csv" && args.csv.includes("database fixture row") && args.engine==="postgres" && !args.preview))
        const exportButton = dbTab.view.querySelector(".database-sql [data-db-export]")
        const runAll = dbTab.view.querySelector(".database-sql .feature-bar button:nth-child(2)")
        sqlEditor.value = "SELECT failed_fixture"
        runAll.click()
        await until(()=>dbTab.view.querySelector(".database-notice").textContent.includes("isolated query failure"))
        if (!exportButton.disabled || dbTab.view.querySelector("tbody").textContent)
          throw Error("failed query left stale results available for export")
        sqlEditor.value = "SELECT 42"
        runAll.click()
        await until(()=>!exportButton.disabled && dbTab.view.querySelector("tbody").textContent.includes("database fixture row"))
        connectDatabaseFixture()
        await until(()=>!find("project-preview").open)
        if (previewProject !== dbTab || calls.filter(([command,args])=>command==="database" && args.request.op==="open").length !== 1)
          throw Error("database connection was not reused")
        closeProjectWorkspace(dbTab)
        await until(()=>calls.some(([command,args])=>command==="database" && args.request.op==="close"))
        const savedDatabaseRow = projectRow("database-saved-fixture")
        if (!savedDatabaseRow) throw Error("saved database profile missing from the tree")
        savedDatabaseRow.dispatchEvent(new MouseEvent("dblclick",{bubbles:true}))
        if (find("project-preview").open) throw Error("opening a saved database flashed the project dialog")
        await until(()=>calls.some(([command,args])=>command==="database" && args.request.op==="open_saved" &&
          args.request.profileID==="database-saved-fixture"))
        await until(()=>previewProject?.databaseHandle === 77 && previewProject !== dbTab)
        closeProjectWorkspace(previewProject)
        select(terminalBeforeDatabase)
        const sidebarAuth = {id:"sidebar-auth-fixture",title:"Saved sidebar authenticator",kind:"auth",persistent:true,digits:8,group:"未分组"}
        const hasFocus = document.hasFocus
        document.hasFocus = () => true
        workspacePreviewProjects.push(sidebarAuth)
        renderHosts()
        try {
          const row = projectRow(sidebarAuth.id)
          row.scrollIntoView({block:"nearest"})
          scheduleWorkspaceCodes()
          await until(()=>row.querySelector(".row-auth-code.expiring")?.textContent === "12345678")
          window.dispatchEvent(new Event("blur"))
          if (row.querySelector(".row-auth-code").textContent !== "••••••••")
            throw Error("saved sidebar code did not mask on blur")
        } finally {
          workspacePreviewProjects = workspacePreviewProjects.filter(item=>item!==sidebarAuth)
          document.hasFocus = hasFocus
          renderHosts()
        }
        const liveBeforeHide = [...sessions.values()].some(session => !session.frame?.ended)
        const statusBeforeHide = find("status").textContent
        const outputBeforeHide = find("output").textContent
        const hidesBefore = calls.filter(([command])=>command==="hide_main_after_notes").length
        const quitsBefore = calls.filter(([command])=>command==="finish_workspace_exit").length
        openProjectPreview("postgres", "Window draft")
        const retainedSql = previewProject
        const retainedEditor = retainedSql.view.querySelector(".database-sql textarea")
        const retainedState = retainedSql.view.querySelector("[data-db-state]")
        retainedEditor.value = "SELECT 42;"
        retainedState.value = "busy"
        retainedState.dispatchEvent(new Event("change"))
        openProjectPreview("mysql", "Window idle")
        const discardedSql = previewProject
        discardedSql.view.querySelector(".database-sql textarea").value = ""
        await window.flushNotesBeforeExit(true)
        if (!previewTabs.has(retainedSql) || retainedEditor.value !== "SELECT 42;" ||
            retainedState.value !== "08006" || previewTabs.has(discardedSql))
          throw Error("main-window close did not preserve only disconnected SQL drafts")
        closeProjectWorkspace(retainedSql)
        if (!liveBeforeHide || [...sessions.values()].some(session => !session.frame?.ended) ||
            calls.filter(([command])=>command==="hide_main_after_notes").length !== hidesBefore + 1 ||
            calls.filter(([command])=>command==="finish_workspace_exit").length !== quitsBefore)
          throw Error("main-window close: live=" + liveBeforeHide + ", ended=" +
            [...sessions.values()].map(session=>session.frame?.ended).join(",") +
            ", hides=" + (calls.filter(([command])=>command==="hide_main_after_notes").length - hidesBefore) +
            ", quits=" + (calls.filter(([command])=>command==="finish_workspace_exit").length - quitsBefore) +
            ", error=" + find("error").textContent)
        window.resumeWorkspaceWindow()
        const events=calls.filter(c=>c[1].op==="input")
        return {events, status:statusBeforeHide, trace:calls.map(c=>[c[0],c[1].op??"",c[1].id??0]), output:outputBeforeHide, nodes:find("output").querySelectorAll("b").length,
          tabs:tabCount}
        """, arguments:[:], in:nil, contentWorld:.page)
        guard let data = result as? [String:Any], let events = data["events"] as? [[Any]],
              events.count == 3, let command = events[0].last as? [String:Any],
              command["id"] as? Int == 2, (command["fields"] as? [String:Any])?["text"] as? String == "中文",
              data["output"] as? String == "<b>", data["nodes"] as? Int == 0, data["tabs"] as? Int == 3 else {
            throw SmokeFailure(message:"Workspace smoke test failed: \(String(describing: result))")
        }
        if CommandLine.arguments.count > 2 {
            let output = URL(fileURLWithPath:CommandLine.arguments[2])
            @MainActor func snapshot(_ command: String, suffix: String) async throws {
                _ = try await tested.evaluateJavaScript(command + ";true")
                let config = WKSnapshotConfiguration()
                config.afterScreenUpdates = true
                let screenshot = try await tested.takeSnapshot(configuration:config)
                guard let tiff = screenshot.tiffRepresentation,
                      let png = NSBitmapImageRep(data:tiff)?.representation(using:.png, properties:[:]) else {
                    throw SmokeFailure(message:"Unable to encode fixture screenshot")
                }
                let url = suffix.isEmpty ? output : output.deletingPathExtension()
                    .appendingPathExtension(suffix + ".png")
                try png.write(to:url)
            }
            try await snapshot("""
            document.getElementById('host-search').value='';
            document.getElementById('host-search').dispatchEvent(new Event('input'))
            """, suffix:"")
            try await snapshot("""
            document.querySelector('#hosts summary').dispatchEvent(new MouseEvent('contextmenu', {bubbles:true,cancelable:true}))
            """, suffix:"group-menu")
            _ = try await tested.evaluateJavaScript("document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true}));true")
            try await snapshot("""
            document.querySelector('[data-note="note-id"]').dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true}));
            document.querySelector('#project-menu [aria-controls="project-destination-menu"]').click()
            """, suffix:"move-submenu")
            _ = try await tested.evaluateJavaScript("""
            document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true}));
            document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true}));
            true
            """)
            try await snapshot("document.getElementById('new-session').click()", suffix:"chooser")
            try await snapshot("""
            document.querySelector('[data-project="ssh"]').click();
            document.querySelector('[data-theme="light"]').click()
            """, suffix:"ssh")
            try await snapshot("""
            document.getElementById('connect-dialog').close();
            document.getElementById('settings-button').click();
            document.querySelector('[data-settings="appearance"]').click()
            """, suffix:"settings")
            try await snapshot("""
            document.querySelector('[data-settings="sync"]').click()
            """, suffix:"sync")
            try await snapshot("""
            document.querySelector('[data-sync="onedrive"]').click();
            document.querySelector('[data-sync-action="login"]').click()
            """, suffix:"onedrive")
            try await snapshot("""
            document.getElementById('sync-fixture-outcome').value = 'conflict';
            document.querySelector('[data-sync-panel="onedrive"] [data-sync-action="sync"]').click()
            """, suffix:"sync-rebuild")
            _ = try await tested.evaluateJavaScript("document.getElementById('sync-rebuild-cancel').click();true")
            try await snapshot("""
            document.getElementById('settings-dialog').close();
            document.querySelector('[data-project-row="database-id"]').dispatchEvent(new MouseEvent('dblclick'))
            """, suffix:"database")
            try await snapshot("""
            document.querySelector('[data-project-row="auth-id"]').dispatchEvent(new MouseEvent('dblclick'));
            document.querySelector('[data-project-row="second-db-id"]').dispatchEvent(new MouseEvent('dblclick'));
            [...document.querySelectorAll('#tabs button[aria-current]')].find(tab=>tab.textContent==='Test database').click()
            """, suffix:"mixed-database-tabs")
            _ = try await tested.evaluateJavaScript("""
            for (const title of ['Test authenticator','Test MySQL']) {
              [...document.querySelectorAll('#tabs button[aria-current]')].find(tab=>tab.textContent===title).nextElementSibling.click()
            }
            true
            """)
            try await snapshot("document.querySelector('.database-modes button:nth-child(4)').click()", suffix:"sql")
            try await snapshot("document.querySelector('[data-sql-review]').click()", suffix:"sql-review")
            _ = try await tested.evaluateJavaScript("document.getElementById('sql-review-preview').close();true")
            try await snapshot("document.querySelector('.database-sql [data-db-export]').click()", suffix:"sql-export")
            _ = try await tested.evaluateJavaScript("document.getElementById('database-export-preview').close();true")
            try await snapshot("""
            const state = document.querySelector('[data-db-state]');
            state.value = '08006'; state.dispatchEvent(new Event('change'))
            """, suffix:"db-disconnected")
            try await snapshot("""
            document.getElementById('close-project-workspace').click();
            document.querySelector('[data-note="note-id"]').dispatchEvent(new MouseEvent('dblclick'))
            """, suffix:"note")
            _ = try await tested.callAsyncJavaScript("""
            const view = document.getElementById('note-editor-view')
            for (let i = 0; i < 100 && view.querySelector('.note-draft-pane').dataset.ready !== 'true'; i++)
              await new Promise(resolve => setTimeout(resolve, 25))
            if (view.querySelector('.note-draft-pane').dataset.ready !== 'true') throw Error('shared editor did not start')
            """, arguments:[:], in:nil, contentWorld:.page)
            try await snapshot("", suffix:"note-draft")
            try await snapshot("""
            document.getElementById('close-project-workspace').click();
            document.querySelector('#tabs [aria-label="关闭 Local note"]').click();
            document.querySelector('[data-project-row="auth-id"]').dispatchEvent(new MouseEvent('dblclick'))
            """, suffix:"auth")
            try await snapshot("document.querySelector('[data-preview-auth-edit]').click()", suffix:"auth-edit")
            _ = try await tested.evaluateJavaScript("document.getElementById('project-preview').close();true")
            try await snapshot("document.querySelector('[data-preview-qr]').click()", suffix:"qr")
            _ = try await tested.evaluateJavaScript("document.querySelector('[data-dismiss=auth-qr-preview]').click();true")
            try await snapshot("""
            document.getElementById('close-project-workspace').click();
            document.querySelector('#tabs [aria-current="true"]').dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true}));
            openUploadPreview({endpoint:{user:"fixture",address:"localhost"}})
            """, suffix:"upload")
            try await snapshot("""
            document.getElementById('upload-simulate').click()
            """, suffix:"upload-conflict")
            try await snapshot("""
            document.querySelector('[data-upload-choice="cancel"]').click()
            """, suffix:"upload-result")
            try await snapshot("""
            document.getElementById('upload-result-preview').close();
            document.getElementById('quit-sync-preview').showModal()
            """, suffix:"quit-sync")
            try await snapshot("""
            document.getElementById('quit-sync-preview').close();
            document.getElementById('unlock-workspace').click()
            """, suffix:"unlock")
            try await snapshot("""
            document.getElementById('show-create-workspace').click()
            """, suffix:"create")
            try await snapshot("window.PocketSSHStartupPreview.open('auto-unlock-failure')", suffix:"startup-fallback")



        }
        tested.load(URLRequest(url:URL(string:"pocketssh-fixture://localhost/about.html")!))
        for _ in 0..<100 {
            if (try? await tested.evaluateJavaScript("document.title === '关于 PocketSSH'") as? Bool) == true { break }
            try await Task.sleep(for:.milliseconds(30))
        }
        _ = try await tested.callAsyncJavaScript("""
        const button = document.getElementById('check')
        const scenario = document.getElementById('scenario')
        const wait = async () => {
          for (let i = 0; i < 40 && button.disabled; i++) await new Promise(resolve => setTimeout(resolve, 40))
          if (button.disabled) throw Error('About check did not finish')
        }
        await wait()
        scenario.value = 'failed'
        button.click()
        if (!button.disabled || !scenario.disabled) throw Error('About check allows repeat activation')
        PocketSSHLocalizationPreview.setLanguage('en')
        if (document.title !== 'About PocketSSH' || scenario.value !== 'failed' ||
            document.getElementById('result').textContent !== 'Checking for updates…' || !button.disabled)
          throw Error('About language refresh interrupted the pending check')
        await wait()
        if (button.textContent !== 'Retry') throw Error('About failure did not localize')
        PocketSSHLocalizationPreview.setLanguage('zh')
        if (document.title !== '关于 PocketSSH' || scenario.value !== 'failed' || button.textContent !== '重试')
          throw Error('About language refresh lost the current result')
        scenario.value = 'available'
        button.click()
        await wait()
        if (document.getElementById('release').textContent !== '下载新版本') throw Error('About update action missing')
        """, arguments:[:], in:nil, contentWorld:.page)
        tested.load(URLRequest(url:URL(string:"pocketssh-fixture://localhost/index.html?onedrive-settings")!))
        for _ in 0..<100 {
            if (try? await tested.evaluateJavaScript("location.search === '?onedrive-settings' && document.readyState === 'complete'") as? Bool) == true { break }
            try await Task.sleep(for:.milliseconds(30))
        }
        _ = try await tested.callAsyncJavaScript("""
        const savedKey = document.getElementById('sync-secret-key')
        const accessKey = document.getElementById('sync-access-key')
        const copyKey = savedKey.parentElement.querySelector('[data-sync-copy]')
        for (let i = 0; i < 50 && copyKey.disabled; i++) await new Promise(resolve=>setTimeout(resolve,20))
        for (const field of [savedKey, accessKey]) {
          field.value = crypto.randomUUID()
          field.type = 'text'
        }
        await runWorkspaceSync('test')
        if ([savedKey, accessKey].some(field=>!field.value) ||
            !document.getElementById('sync-preview-status').textContent.includes('isolated connection failure'))
          throw Error('failed S3 connection test discarded unsaved credentials')
        window.s3CommitFixture = true
        const syncPassword = document.getElementById('sync-password')
        const passwordConfirmation = document.getElementById('sync-password-confirm')
        syncPassword.value = passwordConfirmation.value = crypto.randomUUID()
        await runWorkspaceSync('sync')
        window.dispatchEvent(new Event('blur'))
        if ([savedKey, accessKey].some(field=>field.value || field.type !== 'password') ||
            syncPassword.value || passwordConfirmation.value ||
            !document.getElementById('sync-preview-status').textContent.includes('isolated post-commit refresh failure'))
          throw Error('S3 commit with a refresh failure did not clear credentials and preserve the warning')
        copyKey.click()
        const keyConfirmation = document.getElementById('s3-key-confirmation')
        if (!keyConfirmation.open) throw Error('saved S3 key copy did not ask for password verification')
        keyConfirmation.close('cancel')
        await new Promise(resolve=>setTimeout(resolve,50))
        if (window.calls.some(([command])=>command==='workspace_s3_copy_key'))
          throw Error('canceling S3 key verification changed the clipboard')
        copyKey.click()
        keyConfirmation.querySelector('input').value = crypto.randomUUID()
        keyConfirmation.close('verify')
        for (let i = 0; i < 50 && !window.calls.some(([command])=>command==='workspace_s3_copy_key'); i++)
          await new Promise(resolve=>setTimeout(resolve,20))
        if (savedKey.value || savedKey.type !== 'password' ||
            !window.calls.some(([command,args])=>command==='workspace_s3_copy_key' &&
              args.field==='secret' && args.value===null && args.bucket==='fixture-bucket') ||
            window.calls.some(([command])=>command==='workspace_s3_saved_key'))
          throw Error('copying a saved S3 key bypassed the native masked-key route')
        const revealKey = savedKey.parentElement.querySelector('[data-sync-reveal]')
        const revealSavedKey = async () => {
          revealKey.click()
          keyConfirmation.querySelector('input').value = crypto.randomUUID()
          keyConfirmation.close('verify')
          for (let i = 0; i < 50 && savedKey.type !== 'text'; i++) await new Promise(resolve=>setTimeout(resolve,20))
          if (savedKey.value !== 'synthetic-key' || savedKey.type !== 'text') throw Error('verified S3 key did not reveal')
        }
        await revealSavedKey()
        window.dispatchEvent(new Event('blur'))
        if (savedKey.value || savedKey.type !== 'password') throw Error('window blur did not clear the revealed S3 key')
        const originalTimeout = window.setTimeout
        let expireKey
        window.setTimeout = (action, delay, ...args) => {
          if (delay === 30000) { expireKey = action; return 0 }
          return originalTimeout(action, delay, ...args)
        }
        try {
          await revealSavedKey()
          if (!expireKey) throw Error('revealed S3 key has no expiry timer')
          expireKey()
          if (savedKey.value || savedKey.type !== 'password') throw Error('expiry did not clear the revealed S3 key')
        } finally {
          window.setTimeout = originalTimeout
        }
        const tab = document.querySelector('[data-sync=onedrive]')
        const panel = document.querySelector('[data-sync-panel=onedrive]')
        const login = panel.querySelector('[data-sync-action=login]')
        const cancel = panel.querySelector('[data-onedrive-cancel]')
        const disconnect = panel.querySelector('[data-sync-action=disconnect]')
        const sync = panel.querySelector('[data-sync-action=sync]')
        const tick = () => new Promise(resolve => setTimeout(resolve, 25))
        if (getComputedStyle(document.querySelector('.settings-header')).display !== 'none')
          throw Error('native settings still shows the duplicate header')
        if (tab.hidden || tab.parentElement.hidden || tab.disabled ||
            !document.querySelector('[data-sync-demo] select').disabled)
          throw Error('production settings hid OneDrive or exposed preview controls')
        tab.click()
        await tick()
        if (panel.hidden || login.hidden || login.disabled || !sync.hidden)
          throw Error('signed-out OneDrive controls are incorrect')
        window.holdOneDriveLogin = true
        login.click()
        await tick()
        if (cancel.hidden || !login.disabled) throw Error('pending OneDrive login cannot be cancelled')
        cancel.click()
        await tick()
        if (!cancel.hidden || !sync.hidden || login.disabled) throw Error('cancelled login changed account state')
        window.holdOneDriveLogin = false
        login.click()
        await tick()
        if (sync.hidden || disconnect.hidden || login.textContent !== '切换账号')
          throw Error('OneDrive login did not enable the connected settings')
        sync.click()
        await tick()
        if (!calls.some(([command, args]) => command === 'workspace_onedrive_sync' && args.action === 'sync'))
          throw Error('OneDrive settings did not dispatch real sync IPC')
        const rebuild = document.getElementById('onedrive-rebuild')
        window.requireOneDriveRebuild = true
        sync.click()
        await tick()
        if (!rebuild.open || getComputedStyle(rebuild).display === 'none' || rebuild.getBoundingClientRect().width <= 0 ||
            !rebuild.textContent.includes('仅存在于云端的资料不会合并'))
          throw Error('OneDrive rebuild confirmation is hidden or missing the data loss warning')
        rebuild.querySelector('[value=cancel]').click()
        await tick()
        if (rebuild.open || calls.some(([command,args]) => command === 'workspace_onedrive_sync' && args.action === 'rebuild'))
          throw Error('cancelling the confirmation dispatched OneDrive rebuild')
        sync.click()
        await tick()
        rebuild.querySelector('[value=rebuild]').click()
        await tick()
        if (!calls.some(([command,args]) => command === 'workspace_onedrive_sync' && args.action === 'rebuild'))
          throw Error('confirmed rebuild did not dispatch OneDrive rebuild IPC')
        disconnect.click()
        await tick()
        if (!sync.hidden || !disconnect.hidden) throw Error('OneDrive settings stayed connected after disconnect')
        return true
        """, arguments:[:], in:nil, contentWorld:.page)
        tested.customUserAgent = "PocketSSH fixture (Windows NT 10.0; Win64; x64)"
        tested.load(URLRequest(url:URL(string:"pocketssh-fixture://localhost/index.html?windows-shortcuts")!))
        for _ in 0..<120 {
            if (try? await tested.evaluateJavaScript("location.search === '?windows-shortcuts' && document.readyState === 'complete'") as? Bool) == true { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        _ = try await tested.callAsyncJavaScript("""
        const search = document.getElementById('host-search')
        const input = document.getElementById('input')
        const key = (target, key, shiftKey = false) => target.dispatchEvent(
          new KeyboardEvent('keydown', { key, ctrlKey: true, shiftKey, bubbles: true, cancelable: true }))
        key(document, 'k')
        if (document.activeElement !== search ||
            document.getElementById('workspace-search-shortcut').textContent !== 'Ctrl+K')
          throw Error('Windows work area search shortcut did not focus the search field')
        addSession(52, {address:'localhost',port:22}, 'Windows shortcut fixture', null, workspaceWindowGeneration)
        sessions.get(52).frame = {status:'已连接'}
        key(input, 'c')
        key(input, 'w')
        await sessions.get(52).inputQueue
        if (!sessions.has(52) || !calls.some(([, args]) => args.op === 'input' && args.fields.text === String.fromCharCode(3)) ||
            !calls.some(([, args]) => args.op === 'input' && args.fields.text === String.fromCharCode(23)))
          throw Error('Windows workspace shortcuts intercepted SSH control characters')
        Object.defineProperty(navigator, 'clipboard', { value: {readText: async () => 'first' + String.fromCharCode(10) + 'second'} })
        input.focus()
        key(input, 'C', true)
        key(input, 'V', true)
        await Promise.resolve()
        const paste = document.getElementById('paste-dialog')
        if (!paste.open) throw Error('Windows terminal paste shortcut skipped multiline confirmation')
        paste.close()
        const altGraph = new KeyboardEvent('keydown', {key:'@', ctrlKey:true, altKey:true, bubbles:true, cancelable:true})
        Object.defineProperty(altGraph, 'getModifierState', {value: name => name === 'AltGraph'})
        input.dispatchEvent(altGraph)
        await sessions.get(52).inputQueue
        if (altGraph.defaultPrevented || calls.filter(([, args]) => args.op === 'input').length !== 2)
          throw Error('Windows clipboard or AltGr shortcut sent a terminal control character')
        key(input, 'K', true)
        if (document.activeElement !== search) throw Error('Windows terminal shortcut did not focus workspace search')
        return true
        """, arguments:[:], in:nil, contentWorld:.page)
        print("PASS: SSH tabs, trust, IME, mixed project tree, shared Markdown editing, project menus, database, transfer preview, settings, authenticator and About UI")
        window.orderOut(nil)
    }
}
