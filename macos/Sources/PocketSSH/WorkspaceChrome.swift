import SwiftUI

enum Chrome {
    private static var light: Bool { AppPreferences.shared.isLight }
    private static func color(_ value:Int) -> Color { Color(red:Double((value >> 16) & 255)/255,green:Double((value >> 8) & 255)/255,blue:Double(value & 255)/255) }
    static var background: Color { color(light ? 0xf3f3f7 : 0x121920) }
    static var sidebar: Color { color(light ? 0xf8f8fb : 0x1c252e) }
    static var terminal: Color { color(light ? 0xfafbf7 : 0x121920) }
    static var panel: Color { color(light ? 0xffffff : 0x222e36) }
    static var primary: Color { color(light ? 0x202326 : 0xe6e6e6) }
    static var stroke: Color { light ? color(0xe4e5ea) : Color.white.opacity(0.1) }
    static var secondary: Color { color(light ? 0x686b7c : 0x8a96a6) }
    static var mint: Color { color(light ? 0x4d7d2d : 0x78d9b8) }
    static func hostColor(_ name:String) -> Color {
        let index = name.utf8.reduce(0) { ($0 + Int($1)) % 3 }
        return color((light ? [0x568bcc,0x8870c9,0x389da2] : [0x7aa5d8,0xa18bd4,0x70bec2])[index])
    }
    static var ssh: Color { color(light ? 0x316eb3 : 0x80b6f2) }
    static var database: Color { color(light ? 0x7450b0 : 0xb9a0ff) }
    static var onAccent: Color { light ? .white : background }
}

struct AccentButton: ButtonStyle {
    var primary = true
    var verticalPadding: CGFloat = 10
    var height: CGFloat? = nil
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(size:12,weight:.semibold)).padding(.horizontal,15).padding(.vertical,verticalPadding).frame(height:height)
            .foregroundStyle(primary ? Chrome.onAccent : Chrome.primary)
            .background(primary ? Chrome.mint.opacity(configuration.isPressed ? 0.7 : 1) : Chrome.primary.opacity(configuration.isPressed ? 0.10 : 0.055),in:RoundedRectangle(cornerRadius:8))
    }
}
struct FieldCaption<Content:View>:View {
    @Environment(\.locale) private var uiLocale
    let title:String
    @ViewBuilder let content:()->Content
    init(_ title:String,@ViewBuilder content:@escaping ()->Content) {self.title=title;self.content=content}
    var body:some View {
        let _ = uiLocale
        VStack(alignment:.leading,spacing:7){Text(title).font(.system(size:10,weight:.medium)).foregroundStyle(Chrome.secondary);content()}.frame(maxWidth:.infinity,alignment:.leading)}
}
struct SheetHeading:View {
    @Environment(\.locale) private var uiLocale
    let title:String;let subtitle:String;let symbol:String
    var body:some View {
        let _ = uiLocale
        HStack(spacing:13){Image(systemName:symbol).font(.system(size:20)).foregroundStyle(Chrome.mint).frame(width:45,height:45).background(Chrome.mint.opacity(0.08),in:RoundedRectangle(cornerRadius:12));VStack(alignment:.leading,spacing:5){Text(title).font(.system(size:21,weight:.semibold));Text(subtitle).font(.system(size:11)).foregroundStyle(Chrome.secondary)}}.padding(.bottom,9)}
}

struct WorkspaceTab<Mark:View>:View {
    @ObservedObject private var prefs = AppPreferences.shared
    let title:String
    let detail:String
    let selected:Bool
    let select:()->Void
    let close:()->Void
    @ViewBuilder var mark:()->Mark

    var body:some View {
        Button(action: select) {
            HStack(spacing: 7) {
                mark()
                Text(title).lineLimit(1)
            }
            .font(.system(size: 14 + prefs.interfaceSize))
            .padding(.leading, 16)
            .padding(.trailing, 49)
            .frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(detail)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .background(selected ? Chrome.mint.opacity(0.16) : Chrome.primary.opacity(0.035),
                    in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .bottom) {
            if selected {
                Rectangle().fill(Chrome.mint).frame(height: 2).padding(.horizontal, 10)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .trailing) {
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 9))
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("关闭会话"))
            .accessibilityLabel(L("关闭 {0} 会话", title))
            .padding(.trailing, 16)
        }
    }
}

/// Suppress short-lived indicators without delaying the operation or its result.
struct DelayedProgress: View {
    private let label: String?
    @State private var visible = false
    init(_ label: String? = nil) { self.label = label }
    var body: some View {
        Group {
            if let label { ProgressView(label) } else { ProgressView() }
        }
        .opacity(visible ? 1 : 0)
        .accessibilityHidden(!visible)
        .task {
            do {
                try await Task.sleep(for: .milliseconds(250))
                visible = true
            } catch { return }
        }
        .onDisappear { visible = false }
    }
}

struct ProjectActionStyle:ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        Row(configuration:configuration)
    }
    private struct Row:View {
        let configuration:ButtonStyleConfiguration
        @State private var hovered=false
        var body:some View {
            configuration.label.labelStyle(.titleAndIcon).frame(maxWidth:.infinity,alignment:.leading)
                .padding(.horizontal,8).frame(height:30).contentShape(Rectangle())
                .background(Chrome.mint.opacity(configuration.isPressed ? 0.26 : hovered ? 0.14 : 0),in:RoundedRectangle(cornerRadius:6))
                .onHover { hovered=$0 }
        }
    }
}
