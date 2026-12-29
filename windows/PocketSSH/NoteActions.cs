using System.IO;
using System.Text;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;

namespace PocketSSH;

public partial class MainWindow
{
    private async Task FlushOpenNotes()
    {
        foreach (var snapshot in noteSnapshots.Values.ToArray()) await snapshot(true);
    }

    private async Task<bool> PrepareNoteClose(TabItem tab)
    {
        var id = toolTabs.FirstOrDefault(x => x.Value == tab).Key;
        if (id == null || !noteSnapshots.TryGetValue(id, out var snapshot)) return true;
        if (!tab.IsEnabled) return false;
        tab.IsEnabled = false;
        try { await snapshot(true); return Tabs.Items.Contains(tab) && !syncExitPending; }
        catch (Exception ex) { Error(ex); return false; }
        finally { tab.IsEnabled = true; }
    }
    private void NoteActions(JsonObject item, Action<string, Action> entry)
    {
        entry(Tr("复制便签"), () => RunNoteAction(item, "duplicate"));
        entry(Tr("复制正文"), () => RunNoteAction(item, "copy"));
        entry(Tr("导出 Markdown…"), () => RunNoteAction(item, "export"));
    }
    private async void RunNoteAction(JsonObject note, string action)
    {
        try
        {
            if (action != "rescue" && noteSnapshots.TryGetValue(note["id"]!.ToString(), out var snapshot)) await snapshot(action == "duplicate");
            if (!workspace.Notes.Contains(note) || locked) return;
            string text = note["text"]!.ToString();
            if (action == "copy") { Clipboard.SetText(text); return; }
            if (action == "duplicate")
            {
                var copy = note.DeepClone().AsObject();
                copy["title"] = note["title"] + " " + Tr("副本");
                copy["revision"] = NewId(); copy["id"] = NewId(); copy["modified"] = AppleTime();
                workspace.Notes.Add(copy);
                try { Vault.Save(workspace); } catch { workspace.Notes.Remove(copy); throw; }
                RefreshHosts(); OpenNote(copy); return;
            }
            var invalid = Path.GetInvalidFileNameChars();
            var name = new string(note["title"]!.ToString().Select(c => invalid.Contains(c) ? '_' : c).ToArray());
            var picker = new Microsoft.Win32.SaveFileDialog { FileName = name + ".md", DefaultExt = ".md", Filter = "Markdown|*.md", Title = action == "rescue" ? Tr("恢复正文（未加密，不含图片文件）", "Recovered text (unencrypted, without image files)") : Tr("导出 Markdown 和图片（未加密）", "Export unencrypted Markdown and images") };
            if (picker.ShowDialog(this) != true || locked) return;
            string target = picker.FileName;
            string assets = "assets-" + Guid.NewGuid().ToString("N");
            string folder = Path.Combine(Path.GetDirectoryName(target)!, assets);
            string temp = Path.Combine(Path.GetDirectoryName(target)!, Guid.NewGuid() + ".tmp");
            var created = new List<string>();
            try
            {
                foreach (var id in action == "rescue" ? Enumerable.Empty<string>() : References(note))
                {
                    var clear = await ImageBytes(id);
                    if (locked || !IsLoaded) throw new OperationCanceledException();
                    var file = id + "." + ImageType(clear).Split('/')[1];
                    Directory.CreateDirectory(folder);
                    created.Add(Path.Combine(folder, file));
                    File.WriteAllBytes(created.Last(), clear);
                    text = text.Replace("attachment://" + id, assets + "/" + file);
                }
                File.WriteAllText(temp, text, new UTF8Encoding(false));
                File.Move(temp, target, true);
            }
            catch
            {
                File.Delete(temp);
                foreach (var file in created) File.Delete(file);
                if (created.Count > 0) Directory.Delete(folder);
                throw;
            }
        }
        catch (Exception ex) { if (!locked && IsLoaded) Error(ex); }
    }
}
