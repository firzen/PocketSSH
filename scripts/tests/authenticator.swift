import Foundation
import CoreImage

@main struct AuthenticatorChecks {
    @MainActor static func main() throws {
        let alphabet=Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        let secret=String((0..<32).map { _ in alphabet.randomElement()! })
        let uri="otpauth://totp/Example:alice%2Btest?secret=\(secret)&issuer=Example"
        let imported=try AuthenticatorProfile.imported(uri)
        precondition(imported.issuer == "Example" && imported.account == "alice+test")
        let exported=try AuthenticatorQR.generate(imported)
        let exportedData=exported.tiffRepresentation!
        let restored=try AuthenticatorProfile.imported(AuthenticatorQR.decode(exportedData))
        precondition(restored.secret == secret && restored.account == imported.account && restored.issuer == imported.issuer)
        precondition(restored.algorithm == imported.algorithm && restored.digits == imported.digits && restored.period == imported.period)
        let generator=CIFilter(name:"CIQRCodeGenerator")!
        generator.setValue(Data(uri.utf8),forKey:"inputMessage")
        let image=generator.outputImage!.transformed(by:CGAffineTransform(scaleX:8,y:8))
        let context=CIContext()
        let png=context.pngRepresentation(of:image,format:.RGBA8,colorSpace:CGColorSpaceCreateDeviceRGB())!
        let scanned=try AuthenticatorQR.decode(png)
        precondition(scanned == uri)
        var decoded=try AuthenticatorProfile.imported(scanned)
        decoded.group="Development"
        precondition(decoded.secret == secret)
        let result=try Core.call(["op":"authenticator_code","item":decoded.json,"timestamp":59])
        precondition((result["code"] as? String)?.count == 6 && result["remaining"] as? Int == 1)
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:dir)}
        let vault=LocalVault(directory:dir)
        let password=UUID().uuidString
        try vault.initialize(password:password,remember:false,initial:[AuthenticatorProfile.vaultAccount:JSONEncoder().encode([decoded])])
        let disk=try Data(contentsOf:dir.appendingPathComponent("workspace.enc"))
        precondition(disk.range(of:Data(secret.utf8)) == nil)
        let reopened=LocalVault(directory:dir)
        try reopened.unlock(password:password,remember:false)
        let loaded=try AuthenticatorProfile.decode(reopened.read(AuthenticatorProfile.vaultAccount)!)
        precondition(loaded == [decoded])
        let book=NoteBook(vault:reopened)
        book.load()
        try book.group(decoded.group)
        var moved=decoded
        moved.group="Operations"
        try book.reorganize(decoded.group,to:moved.group,hosts:[],profiles:[],
            updates:[AuthenticatorProfile.vaultAccount:JSONEncoder().encode([moved])])
        let movedValues=try AuthenticatorProfile.decode(reopened.read(AuthenticatorProfile.vaultAccount)!)
        precondition(movedValues == [moved])
        precondition(book.groups.contains("Operations") && !book.groups.contains(decoded.group))
        let index=WorkspaceIndex()
        precondition(index.listing([.authenticator(decoded)],folders:[],query:"alice").owners[decoded.id] != nil)
        precondition(index.listing([.authenticator(decoded)],folders:[],query:secret).owners[decoded.id] == nil)
        print("PASS: QR image decoding, import, TOTP, encrypted vault reopening, and metadata-only search")
    }
}
