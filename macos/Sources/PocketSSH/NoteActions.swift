import SwiftUI
import UniformTypeIdentifiers

struct NotePrompt: Identifiable {
    let id = UUID()
    var note: MarkdownNote?
    var group: String
    var folder = false
    var originalFolder:String?
}

struct NoteForm: View {
    let prompt:NotePrompt
    let groups:[String]
    let save:(String,String)throws->Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var group = ""
    @State private var error = ""
    @FocusState private var focused:Bool
    private var title:String { prompt.folder ? (prompt.originalFolder == nil ? L("新建分组") : L("重命名分组")) : (prompt.note == nil ? L("新建便签") : L("编辑便签")) }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            SheetHeading(title:title,subtitle:L("工作区"),symbol:prompt.folder ? "folder" : "note.text")
            FieldCaption(L("名称")) { TextField("",text:$name).focused($focused) }
            if !prompt.folder {
                FieldCaption(L("分组")) {
                    HStack {
                        TextField(L("未分组"),text:$group)
                        Menu(L("选择分组")) {
                            ForEach(groups,id:\.self) { value in
                                Button(value == "未分组" ? L("未分组") : value) { group = value == "未分组" ? "" : value }
                            }
                        }.fixedSize()
                    }
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Button(L("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("保存")) {
                    let trimmed = group.trimmingCharacters(in:.whitespacesAndNewlines)
                    do { try save(name.trimmingCharacters(in:.whitespacesAndNewlines),trimmed.isEmpty ? "未分组" : trimmed); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.controlSize(.large).padding(26).frame(width:420).background(Chrome.panel)
        .onAppear { name = prompt.originalFolder ?? prompt.note?.title ?? ""; group = prompt.group == "未分组" ? "" : prompt.group; focused = true }
    }
}
