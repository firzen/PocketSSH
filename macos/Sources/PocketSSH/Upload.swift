import AppKit
import SwiftUI

extension SessionModel {
    func acceptFiles(_ files: [URL]) -> Bool {
        guard status == "已连接", !uploadBusy, !uploadSheet, !files.isEmpty else { return false }
        guard files.allSatisfy({ (try? $0.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])).map { $0.isRegularFile == true && $0.isSymbolicLink != true } == true }) else {
            uploadMessage = L("仅支持普通文件，请勿拖入文件夹或符号链接。"); return false
        }
        uploadDirectory = (try? Core.call(["op":"current_directory","id":handle]))?["directory"] as? String ?? ""
        uploadFiles = files; uploadSheet = true; return true
    }
    func cancelUpload() {
        uploadCancelled = true
        _ = try? Core.call(["op":"transfer_status","id":handle,"cancel":true])
    }
    func startUpload(directory: String, window: NSWindow?) {
        let files = uploadFiles
        uploadDirectory = directory; uploadSheet = false; uploadBusy = true; uploadCancelled = false
        uploadProgress = 0; uploadMessage = L("正在检查远程目录…")
        Task {
            var completed = 0; var skipped = 0; var failed = 0
            var batchChoice: Int?
            let progress = Task { @MainActor in
                while !Task.isCancelled {
                    if let state = try? Core.call(["op":"transfer_status","id":handle,"cancel":uploadCancelled]),
                       let sent = state["sent"] as? Double, let total = state["total"] as? Double {
                        uploadProgress = total > 0 ? min(1,sent / total) : 0
                    }
                    try? await Task.sleep(nanoseconds:150_000_000)
                }
            }
            defer { progress.cancel(); uploadBusy = false; uploadFiles = [] }
            for file in files {
                if uploadCancelled || closed { break }
                let accessed = file.startAccessingSecurityScopedResource()
                defer { if accessed { file.stopAccessingSecurityScopedResource() } }
                do {
                    let handle = self.handle
                    let requested = uploadDirectory
                    let check = try await Task.detached {
                        try Core.call(["op":"upload_check","id":handle,"directory":requested,"name":file.lastPathComponent])
                    }.value
                    guard let resolved = check["directory"] as? String else { throw CoreFailure(message:L("远程目录无效")) }
                    uploadDirectory = resolved
                    var overwrite = false
                    if check["exists"] as? Bool == true {
                        var choice = batchChoice
                        if choice == nil {
                            let alert = NSAlert()
                            alert.messageText = L("远程文件已存在")
                            alert.informativeText = "\(resolved)/\(file.lastPathComponent)"
                            alert.addButton(withTitle:L("跳过")); alert.addButton(withTitle:L("覆盖")); alert.addButton(withTitle:L("取消上传"))
                            alert.showsSuppressionButton = true; alert.suppressionButton?.title = L("应用到本批所有同名文件")
                            let response: NSApplication.ModalResponse
                            if let window {
                                response = await withCheckedContinuation { continuation in
                                    alert.beginSheetModal(for:window) { continuation.resume(returning:$0) }
                                }
                            } else { response = alert.runModal() }
                            choice = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                            if alert.suppressionButton?.state == .on { batchChoice = choice }
                        }
                        if choice != 0 && choice != 1 { cancelUpload(); break }
                        if choice == 0 { skipped += 1; continue }
                        overwrite = true
                    }
                    if uploadCancelled || closed { break }
                    uploadMessage = L("上传 {0}（{1}/{2}）" ,file.lastPathComponent,completed + skipped + failed + 1,files.count)
                    let replace = overwrite
                    _ = try await Task.detached {
                        try Core.call(["op":"upload_file","id":handle,"local":file.path,"directory":resolved,"overwrite":replace])
                    }.value
                    completed += 1
                } catch {
                    if uploadCancelled || closed { break }
                    failed += 1
                    uploadMessage = "\(file.lastPathComponent)：\(error.localizedDescription)"
                    // Keep the failure visible and avoid repeating a server/permission error for every file.
                    uploadMessage += L("；已完成 {0}，跳过 {1}，失败 {2}，剩余未上传。" ,completed,skipped,failed)
                    return
                }
            }
            uploadProgress = 1
            uploadMessage = L("{0}：成功 {1}，跳过 {2}，未上传 {3}。" ,uploadCancelled || closed ? L("上传已停止") : L("上传完成"),completed,skipped,files.count - completed - skipped)
        }
    }
}

struct UploadSheet: View {
    @Environment(\.locale) private var uiLocale
    @ObservedObject var session: SessionModel
    @Environment(\.dismiss) private var dismiss
    @State private var directory = ""
    var body: some View {
        let _ = uiLocale
        VStack(alignment:.leading,spacing:16) {
            SheetHeading(title:L("上传文件"),subtitle:"\(session.host.user)@\(session.host.address)",symbol:"arrow.up.doc")
            ScrollView {
                VStack(alignment:.leading,spacing:6) {
                    ForEach(Array(session.uploadFiles.enumerated()),id:\.offset) { _,file in
                        Label(file.lastPathComponent,systemImage:"doc")
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.padding(12).frame(maxHeight:160).background(Chrome.panel,in:RoundedRectangle(cornerRadius:8))
            FieldCaption(L("远端目录")) { TextField(L("输入目标路径"),text:$directory) }
            Text(L("默认使用拖入文件时的会话目录，可手动修改。同名文件会询问覆盖或跳过。支持普通文件，不支持文件夹。")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                #if WORKSPACE_BASELINE
                Button(L("上传")) {}
                    .keyboardShortcut(.defaultAction)
                    .disabled(true)
                #else
                Button(L("上传")) { session.startUpload(directory:directory,window:NSApp.keyWindow?.sheetParent ?? NSApp.keyWindow) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.status != "已连接" || directory.isEmpty)
                #endif
            }
        }.padding(24).frame(width:480)
        .onAppear { directory = session.uploadDirectory }
    }
}
