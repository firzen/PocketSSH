using System.IO;
using System.Security.Cryptography;
using System.Text.Json;
namespace PocketSSH;
internal sealed record Host(string name, string address, string user, int port, string group, Credential? credential);
internal sealed record Credential(string password = "", string pem = "", string passphrase = "");
internal sealed class Workspace
{
    public List<Host> Hosts { get; set; } = [];
    public Dictionary<string, string> Trust { get; set; } = [];
}
internal static class Vault
{
    private static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PocketSSH");
    private static readonly string FileName = Path.Combine(Folder, "workspace.dpapi");
    public static Workspace Load()
    {
        if (!File.Exists(FileName)) return new();
        var plain = ProtectedData.Unprotect(File.ReadAllBytes(FileName), null, DataProtectionScope.CurrentUser);
        try { return JsonSerializer.Deserialize<Workspace>(plain) ?? throw new InvalidDataException("本机资料无效"); }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }
    public static void Save(Workspace workspace)
    {
        var plain = JsonSerializer.SerializeToUtf8Bytes(workspace);
        try
        {
            var encrypted = ProtectedData.Protect(plain, null, DataProtectionScope.CurrentUser);
            Directory.CreateDirectory(Folder);
            var temporary = Path.Combine(Folder, Guid.NewGuid() + ".tmp");
            try { File.WriteAllBytes(temporary, encrypted); File.Move(temporary, FileName, true); }
            finally { if (File.Exists(temporary)) File.Delete(temporary); }
        }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }
}
