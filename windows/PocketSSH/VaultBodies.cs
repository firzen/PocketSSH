using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace PocketSSH;

internal sealed partial class Workspace
{
    internal Workspace HeadersOnly()
    {
        var copy = (Workspace)MemberwiseClone();
        copy.Notes = [];
        copy.AttachmentKeys = new(AttachmentKeys);
        return copy;
    }
}

internal static partial class Vault
{
    // Remember is inside the DPAPI envelope, never a separate preferences file.
    private static bool remember;
    public static bool Remembered { get => remember; set => remember = value; }
    public static Workspace? TryAutoUnlock()
    {
        if (!Exists) return null;
        try
        {
            var archive = JsonSerializer.Deserialize<Archive>(ProtectedData.Unprotect(File.ReadAllBytes(FileName), null, DataProtectionScope.CurrentUser));
            return archive?.Remember is string password ? Unlock(password) : null;
        }
        catch { return null; }
    }

    private sealed record Body(string File, string Text, HashSet<string> Images) { public required string Hash { get; init; } }
    private static Dictionary<string, Body> savedBodies = new();
    private static readonly string BodyDir = Path.Combine(Folder, "notes-v4");
    private static readonly string ImagesDir = Path.Combine(Folder, "attachments");
    private static readonly Regex ImagePattern = new("attachment://([a-f0-9]{64})");
    private static HashSet<string> Images(string text) => ImagePattern.Matches(text).Select(m => m.Groups[1].Value).ToHashSet();
    // Keep references needed by an open editor's undo stack until it closes.
    internal static readonly Dictionary<string, HashSet<string>> ImagePins = new(StringComparer.OrdinalIgnoreCase);
    private static void RestoreBodies(Workspace data, byte[] secret)
    {
        var loaded = new Dictionary<string, Body>();
        foreach (var note in data.Notes)
        {
            if (note["text"] != null) continue; // first save of an inline preview workspace
            var id = note["id"]!.ToString();
            var file = Guid.ParseExact(note["localBody"]!.ToString(), "N").ToString("N");
            var bytes = Crypt(File.ReadAllBytes(Path.Combine(BodyDir, file + ".enc")), secret, false);
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(SHA256.HashData(bytes), Convert.FromHexString(note["bodyHash"]!.ToString())))
                    throw new InvalidDataException("便签正文校验失败");
                var text = Encoding.UTF8.GetString(bytes);
                note.Remove("localBody"); note.Remove("bodyHash"); note["text"] = text;
                loaded.Add(id, new Body(file, text, Images(text)) { Hash = Convert.ToHexString(SHA256.HashData(bytes)) });
            }
            finally { CryptographicOperations.ZeroMemory(bytes); }
        }
        savedBodies = loaded;
    }
    private static (Workspace, Dictionary<string, Body>) PrepareBodies(Workspace data)
    {
        var disk = data.HeadersOnly();
        var bodies = new Dictionary<string, Body>();
        var live = ImagePins.Values.SelectMany(x => x).ToHashSet();
        foreach (var note in data.Notes)
        {
            string id = note["id"]!.ToString(), text = note["text"]!.GetValue<string>();
            if (!savedBodies.TryGetValue(id, out var body) || body.Text != text || !File.Exists(Path.Combine(BodyDir, body.File + ".enc")))
            {
                if (Encoding.UTF8.GetByteCount(text) > 2097152) throw new InvalidDataException("单条便签超过 2 MiB，未保存");
                var bytes = Encoding.UTF8.GetBytes(text);
                try
                {
                    var file = Guid.NewGuid().ToString("N");
                    Directory.CreateDirectory(BodyDir);
                    File.WriteAllBytes(Path.Combine(BodyDir, file + ".enc"), Crypt(bytes, key, true));
                    body = new Body(file, text, Images(text)) { Hash = Convert.ToHexString(SHA256.HashData(bytes)) };
                }
                finally { CryptographicOperations.ZeroMemory(bytes); }
            }
            live.UnionWith(body.Images);
            bodies.Add(id, body);
            var header = new JsonObject();
            foreach (var pair in note) if (pair.Key != "text") header[pair.Key] = pair.Value?.DeepClone();
            header["localBody"] = body.File; header["bodyHash"] = body.Hash;
            disk.Notes.Add(header);
        }
        foreach (var id in disk.AttachmentKeys.Keys.Except(live).ToArray()) disk.AttachmentKeys.Remove(id);
        return (disk, bodies);
    }
    private static bool sweep = true;
    private static void CommitBodies(Workspace data, Workspace disk, Dictionary<string, Body> bodies)
    {
        var previous = savedBodies;
        savedBodies = bodies;
        var discarded = data.AttachmentKeys.Keys.Except(disk.AttachmentKeys.Keys).ToArray();
        foreach (var id in discarded) data.AttachmentKeys.Remove(id);
        try
        {
            foreach (var old in previous)
                if (!bodies.TryGetValue(old.Key, out var current) || current.File != old.Value.File)
                    File.Delete(Path.Combine(BodyDir, old.Value.File + ".enc"));
            foreach (var id in discarded)
                if (Regex.IsMatch(id, @"\A[0-9a-f]{64}\z")) File.Delete(Path.Combine(ImagesDir, id + ".enc"));
            if (!sweep) return;
            // Orphans can remain if a prior process exited before the atomic index swap.
            var files = bodies.Values.Select(b => b.File).ToHashSet();
            foreach (var dir in new[] { BodyDir, ImagesDir })
                if (Directory.Exists(dir)) foreach (var path in Directory.EnumerateFiles(dir, "*.enc"))
                {
                    var id = Path.GetFileNameWithoutExtension(path);
                    if (dir == BodyDir ? !files.Contains(id) : !data.AttachmentKeys.ContainsKey(id)) File.Delete(path);
                }
            sweep = false;
        }
        catch (IOException) { sweep = true; }
        catch (UnauthorizedAccessException) { sweep = true; }
    }
}
