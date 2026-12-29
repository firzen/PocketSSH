using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;

namespace PocketSSH;

public partial class MainWindow
{
    private bool changingPassword;
    private async Task ChangePassword(string password, Window owner)
    {
        if (changingPassword || locked || syncing) throw new InvalidOperationException(Tr("正在同步"));
        changingPassword = true;
        try { await RotatePassword(password, owner); }
        finally { changingPassword = false; lastInput = DateTime.UtcNow; }
    }

    private async Task RotatePassword(string password, Window owner)
    {
        if (password == Vault.Password) return;
        if (password.EnumerateRunes().Count() < 6) throw new InvalidOperationException(Tr("密码至少需要 6 个字符", "Use at least six characters"));
        if (syncing) throw new InvalidOperationException(Tr("正在同步"));
        if (workspace.Sync["provider"] == null) { Vault.Change(workspace, password); return; }
        if (MessageBox.Show(owner, Tr("更换密码需要先同步，再用合并后的资料重建云端。其他设备需要改用新密码。继续吗？", "Sync first, then rebuild the cloud workspace using the merged data and new password? Other devices must use the new password."), Tr("更改解锁密码"), MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes)
            throw new OperationCanceledException(Tr("已取消"));
        // An old-password peer may already have rekeyed this destination. Never
        // rebuild over unreadable data. Try joining with the proposed password.
        try { await Synchronize(false, workspace.Sync); }
        catch (InvalidOperationException ex) when (ex.Message == "加密密码错误或资料已损坏")
        {
            await Synchronize(false, workspace.Sync, password);
            return;
        }
        await Synchronize(true, workspace.Sync, password);
    }

    private List<(string Id, TabItem Tab)> ReconcileNotes(Workspace next)
    {
        var changed = new List<(string, TabItem)>();
        foreach (var old in workspace.Notes)
        {
            string id = old["id"]!.ToString();
            if (!toolTabs.TryGetValue(id, out var tab)) continue;
            int index = next.Notes.FindIndex(n => string.Equals(n["id"]!.ToString(), id, StringComparison.OrdinalIgnoreCase));
            if (index >= 0 && JsonNode.DeepEquals(next.Notes[index], old))
                next.Notes[index] = old;
            else changed.Add((id, tab));
        }
        return changed;
    }

    private void RefreshNoteTabs(List<(string Id, TabItem Tab)> changed)
    {
        var active = Tabs.SelectedItem;
        foreach (var (id, tab) in changed)
        {
            int index = Tabs.Items.IndexOf(tab);
            if (index < 0) continue;
            if (tab.Tag is Action cleanup) cleanup();
            Tabs.Items.RemoveAt(index);
            var incoming = workspace.Notes.Find(n => string.Equals(n["id"]!.ToString(), id, StringComparison.OrdinalIgnoreCase));
            if (incoming == null) continue;
            OpenNote(incoming);
            var fresh = toolTabs[id];
            Tabs.Items.Remove(fresh);
            Tabs.Items.Insert(index, fresh);
            if (active == tab) active = fresh;
        }
        if (active != null && Tabs.Items.Contains(active)) Tabs.SelectedItem = active;
        UpdateChrome();
    }
}
