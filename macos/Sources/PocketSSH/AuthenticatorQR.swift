import AppKit
import CoreImage
import Vision
import ImageIO
import UniformTypeIdentifiers

enum AuthenticatorQR {
    static func generate(_ profile:AuthenticatorProfile) throws -> NSImage {
        let result = try Core.call(["op":"authenticator_export","item":profile.json])
        guard let uri = result["uri"] as? String,
              let filter = CIFilter(name:"CIQRCodeGenerator") else { throw CoreFailure(message:L("无法生成二维码")) }
        filter.setValue(Data(uri.utf8),forKey:"inputMessage")
        filter.setValue("M",forKey:"inputCorrectionLevel")
        guard let output = filter.outputImage else { throw CoreFailure(message:L("无法生成二维码")) }
        let padded = output.composited(over:CIImage(color:CIColor.white).cropped(to:output.extent.insetBy(dx:-4,dy:-4)))
        let scaled = padded.transformed(by:CGAffineTransform(scaleX:8,y:8))
        guard let image = CIContext().createCGImage(scaled,from:scaled.extent) else { throw CoreFailure(message:L("无法生成二维码")) }
        return NSImage(cgImage:image,size:NSSize(width:scaled.extent.width,height:scaled.extent.height))
    }
    static func decode(_ data:Data) throws -> String {
        guard data.count <= 32*1024*1024,
              let source = CGImageSourceCreateWithData(data as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:4096,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary) else {
            throw CoreFailure(message:L("无法读取二维码图片"))
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage:image).perform([request])
        let values = Set((request.results ?? []).compactMap(\.payloadStringValue))
        guard values.count == 1,let value = values.first else {
            throw CoreFailure(message:L("请选择只包含一个验证器二维码的图片或选区"))
        }
        return value
    }
    static func image() throws -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png,.jpeg,.tiff,.heic,.bmp]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard size <= 32*1024*1024 else { throw CoreFailure(message:L("二维码图片超过 32 MiB")) }
        return try decode(Data(contentsOf:url))
    }
    @MainActor static func screen() async throws -> String? {
        let board = NSPasteboard.general
        let previous = (board.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType:type).map { (type,$0) } }
        }
        let before = board.changeCount
        let process = Process()
        process.executableURL = URL(fileURLWithPath:"/usr/sbin/screencapture")
        process.arguments = ["-i","-c","-x"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        await withCheckedContinuation { (continuation:CheckedContinuation<Void,Never>) in
            process.terminationHandler = { _ in continuation.resume() }
            // terminationHandler is also invoked if the process has already exited.
        }
        guard board.changeCount != before else { return nil }
        defer {
            board.clearContents()
            let items = previous.map { values in
                let item = NSPasteboardItem()
                for (type,data) in values { item.setData(data,forType:type) }
                return item
            }
            board.writeObjects(items)
        }
        guard process.terminationStatus == 0,let data = board.data(forType:.png) ?? board.data(forType:.tiff) else {
            throw CoreFailure(message:L("屏幕选区识别失败，请检查屏幕录制权限或导入图片"))
        }
        return try decode(data)
    }
}
