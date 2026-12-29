using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;

namespace PocketSSH;

public partial class MainWindow
{
    private void NewDatabase(bool mysql) => DatabaseDialog(null, false, new JsonObject
    {
        ["engine"] = mysql ? "mysql" : "postgres",
        ["port"] = mysql ? 3306 : 5432
    });

    private void DuplicateDatabase(JsonObject item) =>
        DatabaseDialog(null, false, DatabaseProfiles.Copy(item, NewId(), item["name"] + " " + Tr("副本", "Copy")));

    private bool HandleLinkedHostDeletion(Host host)
    {
        JsonObject[] Linked() => workspace.Postgres.Where(x => DatabaseProfiles.Uses(x, host.id)).ToArray();
        var linked = Linked();
        if (linked.Length == 0) return false;
        var choices = workspace.Hosts.Where(h => h.id != host.id).ToArray();
        var dialog = Sheet(Tr("删除主机", "Delete host") + " · " + host.name, out var form);
        form.Children.Add(new TextBlock
        {
            Text = Tr("以下数据库通过此主机连接", "Databases using this tunnel") + "\n" +
                string.Join("\n", linked.Select(p => "• " + p["name"] + " (" + p["database"] + ")")),
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 12)
        });
        if (choices.Length == 0)
        {
            form.Children.Add(new TextBlock { Text = Tr("请先为这些数据库更改 SSH 隧道。", "Change the SSH tunnels for these databases first."), TextWrapping = TextWrapping.Wrap });
            ButtonFor(form, "确定", dialog.Close);
        }
        else
        {
            var picker = Field(form, Tr("选择替代主机，保存后下次连接生效。", "Choose a replacement host for future connections."), new ComboBox
            {
                ItemsSource = choices.Select(h => $"{h.name} · {h.user}@{h.address}:{h.port}").ToArray()
            });
            var actions = new WrapPanel { Margin = new Thickness(0, 12, 0, 0) };
            form.Children.Add(actions);
            ButtonFor(actions, "取消", dialog.Close).IsCancel = true;
            var commit = ButtonFor(actions, Tr("改绑并删除", "Reassign and delete"), () =>
            {
                var replacement = choices[picker.SelectedIndex];
                if (syncing || !workspace.Hosts.Contains(host) || !workspace.Hosts.Contains(replacement) || !Linked().SequenceEqual(linked))
                    throw new InvalidOperationException(Tr("项目已变化，请重试"));
                var originalHosts = workspace.Hosts;
                var originalProfiles = workspace.Postgres;
                var sync = workspace.Sync.DeepClone().AsObject();
                try
                {
                    RecordDeletion("ssh", host.id);
                    workspace.Postgres = DatabaseProfiles.Rebind(originalProfiles, host.id, replacement.id, AppleTime());
                    workspace.Hosts = originalHosts.Where(h => h.id != host.id).ToList();
                    Vault.Save(workspace);
                }
                catch
                {
                    workspace.Hosts = originalHosts;
                    workspace.Postgres = originalProfiles;
                    workspace.Sync = sync;
                    throw;
                }
                dialog.Close();
                RefreshHosts();
            });
            commit.IsEnabled = false;
            picker.SelectionChanged += (_, _) => commit.IsEnabled = picker.SelectedIndex >= 0;
            dialog.Loaded += (_, _) => picker.Focus();
        }
        dialog.ShowDialog();
        return true;
    }

    private sealed record DatabaseState(JsonObject Profile, string Engine, FrameworkElement Objects, Func<bool> HasDraft, Func<bool> Busy);
    private static DatabaseState? DatabaseStateFor(TabItem tab) =>
        (tab.Content as FrameworkElement)?.Tag as DatabaseState;
    private static string? DatabaseEngine(TabItem tab) => DatabaseStateFor(tab)?.Engine;

    private bool ConfirmDatabaseClose(IEnumerable<TabItem> tabs)
    {
        var states = tabs.Select(DatabaseStateFor).OfType<DatabaseState>().ToArray();
        bool draft = states.Any(s => s.HasDraft()), busy = states.Any(s => s.Busy());
        if (!draft && !busy) return true;
        var warnings = new List<string>();
        if (busy) warnings.Add(Tr("正在执行的 SQL 会请求取消，已生效的更改不会撤销。", "Running queries will receive a cancellation request. Applied changes will not be undone."));
        if (draft) warnings.Add(Tr("关闭后无法恢复编辑器内容。", "Closing will discard the SQL editor contents."));
        return MessageBox.Show(this, string.Join("\n", warnings),
            draft ? Tr("放弃编辑器中的 SQL？", "Discard SQL drafts?") : Tr("关闭会话？", "Close sessions?"),
            MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes;
    }
}
