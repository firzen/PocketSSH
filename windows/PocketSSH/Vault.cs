using System.IO;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
namespace PocketSSH;

internal sealed record Host(string name, string address, string user, int port, string group,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] Credential? credential)
{
    public string id { get; init; } = Guid.NewGuid().ToString().ToUpperInvariant();
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public double? modified { get; init; }
}
internal sealed record Credential(string password = "", string pem = "", string passphrase = "")
{
    public static Credential ForMethod(string password, string pem, string passphrase) =>
        string.IsNullOrWhiteSpace(pem) ? new Credential(password) : new Credential("", pem, passphrase);
}
internal sealed partial class Workspace
{
    public List<Host> Hosts { get; set; } = [];
    public Dictionary<string, string> Trust { get; set; } = [];
    public List<JsonObject> Notes { get; set; } = [];
    public List<JsonObject> Authenticators { get; set; } = [];
    public List<JsonObject> Postgres { get; set; } = [];
    public JsonObject Sync { get; set; } = new();
    public Dictionary<string, string> AttachmentKeys { get; set; } = [];
    public bool Light { get; set; }
    public bool Traditional { get; set; }
    public bool English { get; set; }
    public string EditorMode { get; set; } = "live";
}
internal static partial class Vault
{
    internal static string DataFolder(string? testId) => ResolveDataFolder(AppContext.BaseDirectory, testId);

    internal static string ResolveDataFolder(string appDirectory, string? testId)
    {
        var app = new DirectoryInfo(appDirectory);
        // Flat builds use their executable directory. Packaged builds put the
        // executable under App and mark it so both layouts share the same Data.
        string root = app.Name.Equals("App", StringComparison.OrdinalIgnoreCase) &&
            File.Exists(Path.Combine(app.FullName, ".pocketssh-portable")) && app.Parent is { } parent
            ? parent.FullName : app.FullName;
        return Path.Combine(root, Guid.TryParseExact(testId, "N", out var smoke) ? "Smoke-" + smoke.ToString("N") : "Data");
    }
    internal static readonly string Folder = DataFolder(Environment.GetEnvironmentVariable("POCKETSSH_SMOKE_ID"));
    private static readonly string FileName = Path.Combine(Folder, "workspace.enc");

    // Keep an exclusive writer across Windows sessions. Never substitute AppData or
    // the launcher's working directory if the program directory is read-only.
    internal static FileStream OpenFolder()
    {
        Directory.CreateDirectory(Folder);
        var lease = new FileStream(Path.Combine(Folder, ".workspace.lock"), FileMode.OpenOrCreate,
            FileAccess.ReadWrite, FileShare.None, 1, FileOptions.DeleteOnClose);
        try
        {
            // Do not mistake an unreadable vault or a partial backup for a fresh workspace.
            if (Directory.EnumerateFileSystemEntries(Folder, "workspace.enc").Any())
            {
                using var file = File.Open(FileName, FileMode.Open, FileAccess.ReadWrite, FileShare.Read);
            }
            else if (new[] { "notes-v4", "attachments" }.Select(name => Path.Combine(Folder, name))
                     .Any(dir => Directory.Exists(dir) && Directory.EnumerateFiles(dir, "*.enc").Any()))
                throw new InvalidDataException("缺少 workspace.enc，请恢复完整的 Data 目录。");
            return lease;
        }
        catch { lease.Dispose(); throw; }
    }

    public static bool Exists => File.Exists(FileName);
    public static string Password { get; private set; } = "";
    private static byte[] key = [];
    private static string envelope = "";
    private sealed record Archive(string Key, byte[] Data, string? Remember = null);
    internal static byte[] Crypt(byte[] bytes, byte[] secret, bool seal)
    {
        using var aes = new AesGcm(secret, 16);
        if (seal)
        {
            var output = new byte[bytes.Length + 28];
            RandomNumberGenerator.Fill(output.AsSpan(0, 12));
            aes.Encrypt(output.AsSpan(0, 12), bytes, output.AsSpan(12, bytes.Length), output.AsSpan(bytes.Length + 12));
            return output;
        }
        if (bytes.Length < 28) throw new InvalidDataException();
        var clear = new byte[bytes.Length - 28];
        aes.Decrypt(bytes.AsSpan(0, 12), bytes.AsSpan(12, clear.Length), bytes.AsSpan(12 + clear.Length), clear);
        return clear;
    }
    private static string Wrap(string password) => Core.Call(new { op = "vault_encrypt", password, bytes = Convert.ToBase64String(key) }).GetProperty("bytes").GetString()!;
    public static Workspace Unlock(string password, DisplayOptions? initialDisplay = null)
    {
        if (!Exists)
        {
            key = RandomNumberGenerator.GetBytes(32);
            envelope = Wrap(password);
            var fresh = new Workspace();
            if (initialDisplay != null) fresh.Display = initialDisplay;
            Password = password;
            Save(fresh);
            return fresh;
        }
        var archive = JsonSerializer.Deserialize<Archive>(ProtectedData.Unprotect(File.ReadAllBytes(FileName), null, DataProtectionScope.CurrentUser)) ?? throw new InvalidDataException();
        var secret = Core.Call(new { op = "vault_decrypt", password, bytes = archive.Key }).GetProperty("bytes").GetBytesFromBase64();
        var plain = Crypt(archive.Data, secret, false);
        try
        {
            var result = JsonSerializer.Deserialize<Workspace>(plain) ?? throw new InvalidDataException();
            RestoreBodies(result, secret);
            remember = archive.Remember != null;
            CryptographicOperations.ZeroMemory(key);
            key = secret; envelope = archive.Key; Password = password;
            return result;
        }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }
    public static void Change(Workspace workspace, string password)
    {
        var old = envelope; var oldPassword = Password;
        envelope = Wrap(password);
        try { Password = password; Save(workspace); }
        catch { envelope = old; Password = oldPassword; throw; }
    }
    internal static event Action? Saved;
    public static void Save(Workspace workspace)
    {
        var (disk, bodies) = PrepareBodies(workspace);
        var plain = JsonSerializer.SerializeToUtf8Bytes(disk);
        try
        {
            var encrypted = ProtectedData.Protect(JsonSerializer.SerializeToUtf8Bytes(new Archive(envelope, Crypt(plain, key, true), remember ? Password : null)), null, DataProtectionScope.CurrentUser);
            Directory.CreateDirectory(Folder);
            var temporary = Path.Combine(Folder, Guid.NewGuid() + ".tmp");
            try { File.WriteAllBytes(temporary, encrypted); File.Move(temporary, FileName, true); }
            finally { File.Delete(temporary); }
            CommitBodies(workspace, disk, bodies);
            Saved?.Invoke();
        }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }
}
