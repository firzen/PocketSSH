import SwiftUI
import AppKit

enum Chrome {
    static let background = Color(red:0.065,green:0.078,blue:0.095)
    static let sidebar = Color(red:0.085,green:0.10,blue:0.12)
    static let panel = Color(red:0.105,green:0.122,blue:0.145)
    static let stroke = Color.white.opacity(0.075)
    static let secondary = Color(red:0.54,green:0.59,blue:0.65)
    static let mint = Color(red:0.47,green:0.85,blue:0.72)
}
struct AccentButton: ButtonStyle {
    var primary = true
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(size:12,weight:.semibold)).padding(.horizontal,15).padding(.vertical,10)
            .foregroundStyle(primary ? Chrome.background : Color.white.opacity(0.85))
            .background(primary ? Chrome.mint.opacity(configuration.isPressed ? 0.7 : 1) : Color.white.opacity(configuration.isPressed ? 0.10 : 0.055),in:RoundedRectangle(cornerRadius:8))
    }
}
struct SidebarLink: View {
    let title:String;let symbol:String;var count:Int? = nil;var selected=false;let action:()->Void
    var body: some View {
        Button(action:action) { HStack(spacing:11) {
            Image(systemName:symbol).font(.system(size:14)).frame(width:20)
            Text(title).font(.system(size:13,weight:selected ? .semibold : .regular));Spacer()
            if let count { Text("\(count)").font(.system(size:10,weight:.medium,design:.monospaced)).foregroundStyle(selected ? Chrome.mint : Chrome.secondary).padding(.horizontal,6).padding(.vertical,3).background(Color.white.opacity(0.045),in:RoundedRectangle(cornerRadius:4)) }
        }.foregroundStyle(selected ? Chrome.mint : Color.white.opacity(0.64)).padding(.horizontal,12).padding(.vertical,10).background(selected ? Chrome.mint.opacity(0.08) : Color.clear,in:RoundedRectangle(cornerRadius:7)) }.buttonStyle(.plain)
    }
}
struct HostCard: View {
    let host:Host;let open:()->Void
    @State private var hovered=false
    var body: some View {
        Button(action:open) {
            VStack(alignment:.leading,spacing:17) {
                HStack {
                    Image(systemName:"server.rack").font(.system(size:19,weight:.medium)).foregroundStyle(Chrome.mint).frame(width:44,height:44).background(Chrome.mint.opacity(0.08),in:RoundedRectangle(cornerRadius:11))
                    Spacer()
                    Text("SSH").font(.system(size:10,weight:.medium,design:.monospaced)).foregroundStyle(Chrome.secondary).padding(.horizontal,8).padding(.vertical,4).overlay(RoundedRectangle(cornerRadius:5).stroke(Chrome.stroke))
                }
                VStack(alignment:.leading,spacing:6) {
                    Text(host.name).font(.system(size:15,weight:.semibold)).foregroundStyle(.white).lineLimit(1)
                    Text("\(host.user)@\(host.address)").font(.system(size:11,design:.monospaced)).foregroundStyle(Chrome.secondary).lineLimit(1)
                }
                HStack { Label(host.group,systemImage:"folder").lineLimit(1);Spacer();Text(":\(host.port)").fontDesign(.monospaced);Image(systemName:"arrow.up.right").foregroundStyle(hovered ? Chrome.mint : Chrome.secondary) }.font(.system(size:10)).foregroundStyle(Chrome.secondary)
            }.padding(18).background(hovered ? Color.white.opacity(0.065) : Chrome.panel,in:RoundedRectangle(cornerRadius:12))
                .overlay(RoundedRectangle(cornerRadius:12).stroke(hovered ? Chrome.mint.opacity(0.35) : Chrome.stroke))
        }.buttonStyle(.plain).onHover { hovered=$0 }.help("连接 \(host.name)")
    }
}
struct Workspace: View {
    @StateObject private var model=WorkspaceModel()
    @State private var connecting:Host?
    @State private var sync=false
    @State private var query=""
    @State private var group:String?
    @State private var browsing=true
    @FocusState private var searchFocused:Bool
    private var groups:[String] { Array(Set(model.hosts.map(\.group))).sorted() }
    private var filtered:[Host] { model.hosts.filter { (group == nil || $0.group == group) && (query.isEmpty || "\($0.name) \($0.address) \($0.user)".localizedCaseInsensitiveContains(query)) } }
    private func newHost() { connecting=Host(name:"",address:"",user:"",port:22) }
    private var sidebar:some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                Image(systemName:"terminal.fill").font(.system(size:16,weight:.bold)).foregroundStyle(Chrome.mint).frame(width:34,height:34).background(Chrome.mint.opacity(0.10),in:RoundedRectangle(cornerRadius:9))
                VStack(alignment:.leading,spacing:3) {Text("PocketSSH").font(.system(size:15,weight:.semibold));Text("个人工作空间").font(.system(size:10)).foregroundStyle(Chrome.secondary)}
            }.padding(.horizontal,22).padding(.top,22).padding(.bottom,30)
            Text("工作空间").font(.system(size:10,weight:.semibold)).tracking(1.6).foregroundStyle(Chrome.secondary).padding(.horizontal,23).padding(.bottom,10)
            VStack(spacing:4) {
                SidebarLink(title:"所有主机",symbol:"square.grid.2x2",count:model.hosts.count,selected:browsing && group == nil) { browsing=true;group=nil }
                SidebarLink(title:"会话",symbol:"terminal",count:model.tabs.count,selected:!browsing) { browsing=false }
            }.padding(.horizontal,12)
            HStack {Text("分组").font(.system(size:10,weight:.semibold)).tracking(1.6);Spacer();Image(systemName:"folder")}.foregroundStyle(Chrome.secondary).padding(.horizontal,23).padding(.top,29).padding(.bottom,10)
            ScrollView {
                VStack(spacing:3) {
                    ForEach(groups,id:\.self) { name in
                        SidebarLink(title:name,symbol:"folder",count:model.hosts.filter{$0.group==name}.count,selected:browsing && group==name) { group=name;browsing=true }
                    }
                    if groups.isEmpty { Text("保存主机后在此显示分组").font(.system(size:11)).foregroundStyle(Chrome.secondary.opacity(0.7)).frame(maxWidth:.infinity,alignment:.leading).padding(12) }
                }.padding(.horizontal,12)
            }
            Divider().overlay(Chrome.stroke).padding(.horizontal,18)
            SidebarLink(title:"加密同步",symbol:"arrow.triangle.2.circlepath") { sync=true }.padding(12)
            HStack(spacing:6) {Image(systemName:"lock.shield");Text("凭据由系统钥匙串保护")}.font(.system(size:10)).foregroundStyle(Chrome.secondary).padding(.horizontal,24).padding(.bottom,20)
        }.frame(width:232).background(Chrome.sidebar)
    }
    private var topbar:some View {
        HStack(spacing:14) {
            HStack(spacing:8) {Image(systemName:browsing ? "square.grid.2x2" : "terminal").foregroundStyle(Chrome.mint);Text(browsing ? "主机库" : "终端会话").font(.system(size:12,weight:.medium))}
            Spacer()
            HStack(spacing:7) {Image(systemName:"magnifyingglass").foregroundStyle(Chrome.secondary);TextField("搜索主机…",text:$query).textFieldStyle(.plain).focused($searchFocused);Text("⌘F").font(.system(size:10)).foregroundStyle(Chrome.secondary)}.padding(9).frame(width:220).background(Color.white.opacity(0.035),in:RoundedRectangle(cornerRadius:7))
                .onChange(of:query) { _,_ in if !query.isEmpty { browsing=true } }
            Button { newHost() } label:{Label("新建连接",systemImage:"plus")}.buttonStyle(AccentButton()).keyboardShortcut("n",modifiers:.command)
        }.padding(.horizontal,28).frame(height:70).background(Chrome.background)
    }
    private var library:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:24) {
                HStack(alignment:.top) {
                    VStack(alignment:.leading,spacing:8) {Text(group ?? "所有主机").font(.system(size:28,weight:.semibold));Text("你的服务器，你的工作空间。").font(.system(size:12)).foregroundStyle(Chrome.secondary)}
                    Spacer()
                    HStack(spacing:6) {Circle().fill(Chrome.mint).frame(width:5,height:5);Text("\(filtered.count) 台主机").font(.system(size:11)).foregroundStyle(Chrome.secondary)}.padding(.top,12)
                }
                if filtered.isEmpty {
                    VStack(spacing:0) {
                        ZStack {
                            RoundedRectangle(cornerRadius:28).stroke(Chrome.stroke).frame(width:140,height:140).rotationEffect(.degrees(-12))
                            RoundedRectangle(cornerRadius:23).fill(Chrome.panel).overlay(RoundedRectangle(cornerRadius:23).stroke(Chrome.mint.opacity(0.2))).frame(width:104,height:104)
                            Image(systemName:query.isEmpty ? "terminal" : "magnifyingglass").font(.system(size:35,weight:.light)).foregroundStyle(Chrome.mint)
                        }.padding(.bottom,32)
                        Text(query.isEmpty ? "从第一个连接开始" : "没有匹配的主机").font(.system(size:21,weight:.medium)).padding(.bottom,10)
                        Text(query.isEmpty ? "将常用服务器放在一起，随时打开安全的 SSH 会话。" : "尝试其他名称、地址或用户名。").font(.system(size:12)).foregroundStyle(Chrome.secondary).padding(.bottom,25)
                        if query.isEmpty { Button { newHost() } label:{Label("添加 SSH 主机",systemImage:"plus")}.buttonStyle(AccentButton()) }
                        else { Button("清除搜索") {query=""}.buttonStyle(AccentButton(primary:false)) }
                    }.frame(maxWidth:.infinity).padding(.vertical,76)
                    if model.hosts.isEmpty && query.isEmpty {
                        HStack(spacing:18) {
                            feature("server.rack","组织连接","按分组管理常用主机")
                            feature("rectangle.on.rectangle","独立会话","多标签切换终端工作区")
                            feature("lock.shield","安全保存","凭据保存在系统钥匙串")
                        }
                    }
                } else {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:235),spacing:16)],spacing:16) {ForEach(filtered) {host in HostCard(host:host) {connecting=host}}}
                }
            }.padding(32)
        }
    }
    private func feature(_ symbol:String,_ title:String,_ detail:String)->some View {
        HStack(alignment:.top,spacing:12) {Image(systemName:symbol).font(.system(size:16)).foregroundStyle(Chrome.secondary);VStack(alignment:.leading,spacing:6){Text(title).font(.system(size:11,weight:.medium));Text(detail).font(.system(size:10)).foregroundStyle(Chrome.secondary)}}.frame(maxWidth:.infinity,alignment:.leading).padding(17).background(Chrome.panel.opacity(0.55),in:RoundedRectangle(cornerRadius:9)).overlay(RoundedRectangle(cornerRadius:9).stroke(Chrome.stroke))
    }
    private var sessions:some View {
        VStack(spacing:0) {
            if !model.tabs.isEmpty {
                ScrollView(.horizontal) {HStack(spacing:3) {ForEach(model.tabs) {tab in
                    SessionTab(session:tab,selected:model.selected==tab.id,select:{model.selected=tab.id},close:{model.close(tab)})
                } } }.padding(8).background(Chrome.sidebar)
            }
            if let session=model.tabs.first(where:{$0.id==model.selected}) {
                SessionPanel(session:session,reconnect:{session.disconnect();connecting=model.hosts.first(where:{$0.id==session.host.id}) ?? session.host}).id(session.id)
            } else {
                VStack(spacing:18) {Image(systemName:"terminal").font(.system(size:40,weight:.light)).foregroundStyle(Chrome.mint);Text("没有打开的会话").font(.system(size:20));Text("选择主机，或创建一个快速连接。").font(.system(size:12)).foregroundStyle(Chrome.secondary);Button("选择主机") {browsing=true;group=nil}.buttonStyle(AccentButton())}.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }
    }
    var body:some View {
        HStack(spacing:0) {
            sidebar
            Rectangle().fill(Chrome.stroke).frame(width:1)
            VStack(spacing:0) {
                topbar
                Rectangle().fill(Chrome.stroke).frame(height:1)
                if browsing {library} else {sessions}
                HStack(spacing:7) {Image(systemName:"lock.fill").font(.system(size:9));Text("本地工作空间");Spacer();Text("SSH · UTF-8");Text("•");Text("\(model.tabs.count) 个会话")}.font(.system(size:10)).foregroundStyle(Chrome.secondary).padding(.horizontal,24).frame(height:32).overlay(alignment:.top){Rectangle().fill(Chrome.stroke).frame(height:1)}
            }
        }.background(Chrome.background).foregroundStyle(Color.white.opacity(0.9)).frame(minWidth:1000,minHeight:680)
        .background(Button(""){searchFocused=true}.keyboardShortcut("f",modifiers:.command).hidden())
        .sheet(item:$connecting) {host in ConnectSheet(host:host) {h,c,s,r in model.connect(h,credential:c,save:s,remember:r);if model.selected != nil {browsing=false}}.preferredColorScheme(.dark)}
        .sheet(isPresented:$sync) {SyncSheet(workspace:model).preferredColorScheme(.dark)}
        .alert("PocketSSH",isPresented:Binding(get:{!model.message.isEmpty},set:{if !$0{model.message=""}})){Button("确定"){model.message=""}} message:{Text(model.message)}
        .task {model.load();while !Task.isCancelled {model.poll();try? await Task.sleep(nanoseconds:80_000_000)}}
        .onDisappear {for tab in model.tabs {tab.disconnect()}}
    }
}
struct SessionTab:View {
    @ObservedObject var session:SessionModel
    let selected:Bool;let select:()->Void;let close:()->Void
    var body:some View {
        HStack(spacing:9) {Button(action:select){HStack(spacing:7){Circle().fill(session.status=="已连接" ? Chrome.mint : Chrome.secondary).frame(width:5,height:5);Text(session.host.name).lineLimit(1)}};Button(action:close){Image(systemName:"xmark").font(.system(size:9))}.help("关闭会话")}.buttonStyle(.plain).font(.system(size:12)).padding(.horizontal,14).padding(.vertical,10).background(selected ? Chrome.panel : Color.clear,in:RoundedRectangle(cornerRadius:7)).overlay(alignment:.bottom){if selected {Rectangle().fill(Chrome.mint).frame(height:2).padding(.horizontal,10)}}
    }
}

struct FieldCaption<Content:View>:View {
    let title:String
    @ViewBuilder let content:()->Content
    init(_ title:String,@ViewBuilder content:@escaping ()->Content) {self.title=title;self.content=content}
    var body:some View {VStack(alignment:.leading,spacing:7){Text(title).font(.system(size:10,weight:.medium)).foregroundStyle(Chrome.secondary);content()}.frame(maxWidth:.infinity,alignment:.leading)}
}
struct SheetHeading:View {
    let title:String;let subtitle:String;let symbol:String
    var body:some View {HStack(spacing:13){Image(systemName:symbol).font(.system(size:20)).foregroundStyle(Chrome.mint).frame(width:45,height:45).background(Chrome.mint.opacity(0.08),in:RoundedRectangle(cornerRadius:12));VStack(alignment:.leading,spacing:5){Text(title).font(.system(size:21,weight:.semibold));Text(subtitle).font(.system(size:11)).foregroundStyle(Chrome.secondary)}}.padding(.bottom,9)}
}
