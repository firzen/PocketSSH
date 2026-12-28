import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

final class AttachmentStore {
    init(vault:LocalVault) { self.vault = vault }
    // Editor undo can put a reference back after autosave has removed its file.
    // Keep only recent encrypted bytes in memory, never a trash directory.
    private var undo:[(id:String,bytes:Data,key:Data)] = []
    private(set) var pending = Set<String>()
    func remember(_ ids:Set<String>) {
        for id in ids {
            guard let data = try? encrypted(id),let secret = try? key(id) else { continue }
            undo.removeAll { $0.id == id }
            undo.append((id,data,secret))
            while undo.reduce(0,{ $0 + $1.bytes.count }) > 64*1024*1024 { undo.removeFirst() }
        }
    }
    func restore(_ refs:Set<String>) throws {
        for item in undo where refs.contains(item.id) {
            try cache(item.bytes,id:item.id,key:item.key)
            let clear = try AES.GCM.open(AES.GCM.SealedBox(combined:item.bytes),using:SymmetricKey(data:item.key))
            try vault.commit(["attachment."+item.id:item.key,"attachment-index."+Self.digest(clear):Data(item.id.utf8)])
            pending.remove(item.id)
        }
        undo.removeAll { refs.contains($0.id) }
    }
    func unlink(_ ids:Set<String>,keeping:Set<String>) -> Bool {
        pending.formUnion(ids)
        pending.subtract(keeping)
        for id in pending {
            do {
                try FileManager.default.removeItem(at:url(id))
                pending.remove(id)
            } catch let error as CocoaError where error.code == .fileNoSuchFile { pending.remove(id) }
            catch { continue }
        }
        return pending.isEmpty
    }
    let vault: LocalVault
    static let limit = 16 * 1024 * 1024
    static var invalid:CoreFailure { CoreFailure(message:L("附件缺失或损坏")) }
    static var badImage:CoreFailure { CoreFailure(message:L("请选择有效图片，单张不超过 16 MiB")) }
    static func references(_ text:String) -> Set<String> {
        Set(text.matches(of: #/attachment://([0-9a-f]{64})/#).map { String($0.1) })
    }
    static func digest(_ data:Data) -> String {
        SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }
    static func imageType(_ data:Data) throws -> UTType {
        guard data.count <= limit,let source = CGImageSourceCreateWithData(data as CFData,nil),
              let name = CGImageSourceGetType(source),let type = UTType(name as String),
              [.png,.jpeg,.gif,.webP].contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0,h > 0,w <= 40_000_000 / h else { throw badImage }
        return type
    }
    private var directory:URL { vault.directory.appendingPathComponent("attachments",isDirectory:true) }
    private func url(_ id:String) throws -> URL {
        guard id.count == 64,id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw Self.invalid }
        return directory.appendingPathComponent(id+".enc")
    }
    func key(_ id:String) throws -> Data {
        guard let data = try vault.read("attachment."+id),data.count == 32 else { throw Self.invalid }
        return data
    }
    func encrypted(_ id:String) throws -> Data {
        let data = try Data(contentsOf:url(id))
        guard data.count <= Self.limit+28,Self.digest(data) == id else { throw Self.invalid }
        return data
    }
    var fetch: (@MainActor (String) async throws -> Data)?
    @MainActor func ensureCached(_ id:String) async throws {
        if (try? encrypted(id)) != nil { return }
        let secret = try key(id)
        guard let fetch else { throw Self.invalid }
        let bytes = try await fetch(id)
        guard try key(id) == secret else { throw Self.invalid }
        try cache(bytes,id:id,key:secret)
    }
    func read(_ id:String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined:encrypted(id)),using:SymmetricKey(data:key(id)))
    }
    func cache(_ bytes:Data,id:String,key:Data) throws {
        guard key.count == 32,bytes.count <= Self.limit+28,Self.digest(bytes) == id else { throw Self.invalid }
        _ = try AES.GCM.open(AES.GCM.SealedBox(combined:bytes),using:SymmetricKey(data:key))
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try bytes.write(to:url(id),options:.atomic)
    }
    func add(_ data:Data) throws -> String {
        guard data.count <= Self.limit else { throw Self.badImage }
        let index = "attachment-index."+Self.digest(data)
        if let saved = try vault.read(index),let id = String(data:saved,encoding:.utf8),
           (try? read(id)) == data { return id }
        let secret = SymmetricKey(size:.bits256)
        guard let bytes = try AES.GCM.seal(data,using:secret).combined else { throw Self.invalid }
        let id = Self.digest(bytes)
        let raw = secret.withUnsafeBytes { Data($0) }
        try cache(bytes,id:id,key:raw)
        try vault.commit(["attachment."+id:raw,index:Data(id.utf8)])
        return id
    }
    func export(_ text:String,to destination:URL) throws {
        var result = text
        let refs = Self.references(text)
        let folder = destination.deletingLastPathComponent().appendingPathComponent("assets-"+UUID().uuidString.prefix(8))
        if !refs.isEmpty { try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false) }
        do {
            for id in refs {
                let data = try read(id)
                let file = id+"."+(try Self.imageType(data).preferredFilenameExtension ?? "bin")
                try data.write(to:folder.appendingPathComponent(file),options:.withoutOverwriting)
                result = result.replacingOccurrences(of:"attachment://"+id,with:folder.lastPathComponent+"/"+file)
            }
            try result.write(to:destination,atomically:true,encoding:.utf8)
        } catch {
            if !refs.isEmpty { try? FileManager.default.removeItem(at:folder) }
            throw error
        }
    }
}
