using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace PocketSSH;

internal static partial class Vault
{
    private static void Check(bool success)
    {
        if (!success) throw new InvalidDataException("Vault regression");
    }

    private static Workspace Commit(Workspace workspace)
    {
        var (disk, bodies) = PrepareBodies(workspace);
        CommitBodies(workspace, disk, bodies);
        return JsonSerializer.Deserialize<Workspace>(JsonSerializer.SerializeToUtf8Bytes(disk))!;
    }

    public static void Run(string profile)
    {
        Check(DataFolder(null) == Path.Combine(AppContext.BaseDirectory, "Data"));
        Check(DataFolder("../invalid") == DataFolder(null));
        Check(Folder == Path.Combine(AppContext.BaseDirectory, "Smoke-" + profile));
        Check(Path.GetFileName(Folder) == "Smoke-" + profile);
        Check(!Directory.Exists(Folder));
        try
        {
            var fakeApp = Path.Combine(Folder, "App");
            Directory.CreateDirectory(fakeApp);
            Check(ResolveDataFolder(fakeApp, null) == Path.Combine(fakeApp, "Data"));
            File.WriteAllText(Path.Combine(fakeApp, ".pocketssh-portable"), "");
            Check(ResolveDataFolder(fakeApp, null) == Path.Combine(Folder, "Data"));
            Check(ResolveDataFolder(fakeApp, profile) == Path.Combine(Folder, "Smoke-" + profile));
            using (var lease = OpenFolder())
            {
                try { using var other = OpenFolder(); throw new Exception("Duplicate writer"); }
                catch (IOException) { }
            }
            Directory.CreateDirectory(BodyDir);
            var orphan = Path.Combine(BodyDir, "orphan.enc");
            File.WriteAllBytes(orphan, [1]);
            try { using var partial = OpenFolder(); throw new Exception("Accepted partial workspace"); }
            catch (InvalidDataException) { }
            Check(File.Exists(orphan));
            File.Delete(orphan);
            using var active = OpenFolder();
            var random = Convert.ToHexString(RandomNumberGenerator.GetBytes(16));
            Check(Credential.ForMethod(random, "", random) == new Credential(random));
            Check(Credential.ForMethod(random, random, random) == new Credential("", random, random));
            key = RandomNumberGenerator.GetBytes(32);
            var image = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(32));
            Directory.CreateDirectory(ImagesDir);
            string file = Path.Combine(ImagesDir, image + ".enc");
            File.WriteAllBytes(file, RandomNumberGenerator.GetBytes(32));
            var workspace = new Workspace();
            workspace.AttachmentKeys[image] = Convert.ToBase64String(RandomNumberGenerator.GetBytes(32));
            workspace.Notes.Add(new JsonObject { ["id"]="a", ["text"]="attachment://" + image });
            workspace.Notes.Add(new JsonObject { ["id"]="b", ["text"]="始终保留" });
            var first = Commit(workspace);
            Check(first.Notes.All(x=>x["text"]==null));
            ImagePins["a"]=[image];
            workspace.Notes[0]["text"]="正文已改变";
            var next = Commit(workspace);
            Check(File.Exists(file) && workspace.AttachmentKeys.ContainsKey(image));
            Check(first.Notes[0]["localBody"]!.ToString()!=next.Notes[0]["localBody"]!.ToString());
            Check(first.Notes[1]["localBody"]!.ToString()==next.Notes[1]["localBody"]!.ToString());
            ImagePins.Clear();
            var restored=Commit(workspace);
            Check(!File.Exists(file) && !workspace.AttachmentKeys.ContainsKey(image));
            RestoreBodies(restored,key);
            Check(restored.Notes[0]["text"]!.ToString()=="正文已改变");
            Check(restored.Notes[1]["text"]!.ToString()=="始终保留");
            restored.Notes[0]["text"]=new string('x',2097153);
            try { Commit(restored); throw new Exception("Oversized write succeeded"); }
            catch(InvalidDataException) { }
            var body=Path.Combine(BodyDir,next.Notes[0]["localBody"]!.ToString()+".enc");
            var bytes=File.ReadAllBytes(body);bytes[^1]^=1;File.WriteAllBytes(body,bytes);
            try { RestoreBodies(next,key); throw new Exception("Tampered body accepted"); }
            catch(CryptographicException) { }
            Console.WriteLine("PASS: body reuse, round trip, undo pins, cleanup, size limit and tamper rejection");
        }
        finally { if(Directory.Exists(Folder))Directory.Delete(Folder,true); }
    }
}

internal static class Program
{
    public static void Main()
    {
        string profile = Guid.NewGuid().ToString("N");
        Environment.SetEnvironmentVariable("POCKETSSH_SMOKE_ID",profile);
        Vault.Run(profile);
    }
}
