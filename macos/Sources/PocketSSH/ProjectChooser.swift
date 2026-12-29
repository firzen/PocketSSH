import SwiftUI

enum ProjectKind: Int, CaseIterable {
    case ssh = 1, mysql, postgres, note, auth, folder
    var title: String {
        switch self {
        case .ssh: L("SSH 连接")
        case .mysql: "MySQL"
        case .postgres: "PostgreSQL"
        case .note: L("Markdown 便签")
        case .auth: L("验证器")
        case .folder: L("新建分组")
        }
    }
    var icon: String {
        switch self {
        case .ssh: "server.rack"
        case .mysql, .postgres: "cylinder"
        case .note: "note.text"
        case .auth: "number.circle"
        case .folder: "folder.badge.plus"
        }
    }
    func enabled(notes: Bool, auth: Bool) -> Bool {
        switch self {
        case .note, .folder: notes
        case .auth: auth
        default: true
        }
    }
}

struct ProjectChooser: View {
    @State var group: String
    let groups: [String]
    let bundle: Bundle
    let notesReady: Bool
    let authReady: Bool
    let choose: (ProjectKind, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var focused: ProjectKind = .ssh
    @State private var hovered: ProjectKind?

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Text(L("新建项目")).font(.title2.bold())
                Spacer()
                Picker(L("添加到"), selection: $group) {
                    ForEach(groups, id: \.self) { name in
                        Text(name == "未分组" ? L("未分组") : name).tag(name)
                    }
                }.frame(maxWidth: 212)
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title3) }
                    .buttonStyle(.plain).foregroundStyle(Chrome.secondary)
                    .accessibilityLabel(L("关闭")).keyboardShortcut(.cancelAction)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach(ProjectKind.allCases, id: \.self) { kind in
                    card(kind)
                }
            }
            .background(ChooserKeys { direction in
                guard let direction else { choose(focused, group); return }
                let current = focused
                let index = current.rawValue - 1
                let step: Int
                switch direction {
                case .left: step = index % 3 == 0 ? 0 : -1
                case .right: step = index % 3 == 2 ? 0 : 1
                case .up: step = -3
                case .down: step = 3
                default: return
                }
                guard step != 0 else { return }
                var next = current.rawValue + step
                while let target = ProjectKind(rawValue: next) {
                    if abs(step) == 1 && (next - 1) / 3 != index / 3 { break }
                    if target.enabled(notes: notesReady, auth: authReady) { focused = target; break }
                    next += step
                }
            })
        }
        .padding(22).frame(width: 540).background(Chrome.background)
        .foregroundStyle(Chrome.primary).tint(Chrome.mint)
        .onChange(of: group) { focused = .ssh }
    }

    private func card(_ kind: ProjectKind) -> some View {
        let enabled = kind.enabled(notes: notesReady, auth: authReady)
        let active = focused == kind || hovered == kind
        let shape = RoundedRectangle(cornerRadius: 12)
        return Button { choose(kind, group) } label: {
            VStack(spacing: 10) {
                illustration(kind).frame(height: 52).accessibilityHidden(true)
                Text(kind.title).font(.system(size: 13, weight: .medium))
            }
            .frame(maxWidth: .infinity).frame(height: 118)
            .background(Chrome.panel, in: shape)
            .backgroundStyle(Chrome.panel)
            .overlay(shape.fill(Chrome.mint.opacity(active ? 0.07 : 0)))
            .overlay(shape.stroke(active ? Chrome.mint : Chrome.stroke, lineWidth: focused == kind ? 2 : 1))
            .overlay(alignment: .topTrailing) {
                Text(String(kind.rawValue)).font(.caption.monospacedDigit())
                    .foregroundStyle(active ? Chrome.mint : Chrome.secondary)
                    .frame(width: 18, height: 18).background(Chrome.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                    .padding(8).accessibilityHidden(true)
            }.contentShape(shape)
        }
        .buttonStyle(.plain).accessibilityAddTraits(focused == kind ? .isSelected : [])
        .keyboardShortcut(KeyEquivalent(Character(String(kind.rawValue))), modifiers: [])
        .disabled(!enabled).opacity(enabled ? 1 : 0.45)
        .onHover { inside in
            if inside && enabled { hovered = kind } else if hovered == kind { hovered = nil }
        }
    }

    @ViewBuilder private func illustration(_ kind: ProjectKind) -> some View {
        switch kind {
        case .ssh:
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    ForEach(0..<3) { _ in Circle().fill(.white.opacity(0.5)).frame(width: 4, height: 4) }
                }
                Text(">_").font(.system(size: 19, weight: .bold, design: .monospaced)).foregroundStyle(.mint)
            }.frame(width: 60, height: 42, alignment: .leading).padding(.leading, 10)
                .background(Color(red: 0.10, green: 0.16, blue: 0.21), in: RoundedRectangle(cornerRadius: 7))
        case .mysql, .postgres:
            // Simple Icons MySQL dolphin and PostgreSQL.org elephant, packaged locally.
            ZStack(alignment: .bottomTrailing) {
                if let url = bundle.url(forResource: kind == .mysql ? "mysql" : "postgres", withExtension: "png"),
                   let image = NSImage(contentsOf: url) {
                    Image(nsImage: image).renderingMode(kind == .mysql ? .template : .original)
                        .resizable().scaledToFit().foregroundStyle(Chrome.ssh).frame(width: 49, height: 46)
                } else { Image(systemName: kind.icon).font(.largeTitle) }
                Image(systemName: "tablecells.fill").font(.system(size: 16)).foregroundStyle(Chrome.ssh)
                    .padding(2).background(Chrome.panel, in: RoundedRectangle(cornerRadius: 4)).offset(x: 10, y: 2)
            }
        case .note:
            VStack(alignment: .leading, spacing: 4) {
                Text("# Md").font(.system(size: 13, weight: .bold, design: .monospaced))
                ForEach([40, 30, 36], id: \.self) { width in
                    Capsule().frame(width: CGFloat(width), height: 2)
                }
            }.foregroundStyle(Chrome.database).padding(7).background(Chrome.database.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        case .auth:
            HStack(spacing: 6) {
                Text("123 456").font(.system(size: 16, weight: .semibold, design: .rounded))
                Circle().trim(from: 0, to: 0.72).stroke(style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90)).frame(width: 14, height: 14)
            }.foregroundStyle(Chrome.mint).padding(8).background(Chrome.mint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        case .folder:
            Image(systemName: "folder.fill.badge.plus").font(.system(size: 40)).symbolRenderingMode(.palette)
                .foregroundStyle(Chrome.mint, Chrome.ssh)
        }
    }
}

// Only intercept navigation in this sheet. Native popup menus run their own tracking loop.
private struct ChooserKeys: NSViewRepresentable {
    let handle: (MoveCommandDirection?) -> Void
    final class KeyView: NSView {
        var handle: ((MoveCommandDirection?) -> Void)?
        var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.isKeyWindow, event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty
                else { return event }
                switch event.keyCode {
                case 123: self.handle?(.left)
                case 124: self.handle?(.right)
                case 125: self.handle?(.down)
                case 126: self.handle?(.up)
                case 36, 76: if !event.isARepeat { self.handle?(nil) }
                default: return event
                }
                return nil
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        }
    }
    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.handle = handle }
    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }
}
