using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
namespace PocketSSH;

public partial class MainWindow
{
    private bool foldsDirty;
    private IEnumerable<JsonObject> Projects => workspace.Postgres.Concat(workspace.Notes).Concat(workspace.Authenticators);
    private IEnumerable<string> GroupNames => workspace.Hosts.Select(h => h.group)
        .Concat(Projects.Select(x => x["group"]?.ToString() ?? "未分组"))
        .Concat(workspace.Sync["groups"]?.AsArray().Select(n => n!.ToString()) ?? []).Distinct();
    private TreeViewItem GroupNode(string name, string category = "")
    {
        bool categories = workspace.Display.Categories;
        if (categories) name = category;
        var existing = Hosts.Items.OfType<TreeViewItem>().FirstOrDefault(t => Equals(t.Tag, name));
        if (existing != null) return existing;
        var foldKey = (categories ? "category/" : "group/") + name;
        var folds = Search.Text.Length > 0 ? searchFolds : workspace.Display.Folds;
        var node = new TreeViewItem { Header = categories || name == "未分组" ? Tr(name) : name, Tag = name, IsExpanded = !folds.Contains(foldKey), ContextMenu = new ContextMenu() };
        node.Collapsed += (_, e) => { if (e.OriginalSource == node && folds.Add(foldKey) && folds != searchFolds) foldsDirty = true; };
        node.Expanded += (_, e) => { if (e.OriginalSource == node && folds.Remove(foldKey) && folds != searchFolds) foldsDirty = true; };
        var create = new MenuItem { Header = Tr("新建项目") };
        PopulateNew(create.Items, categories ? "未分组" : name);
        node.ContextMenu.Items.Add(create);
        foreach (var expand in new[] { true, false })
        {
            var entry = new MenuItem { Header = expand ? Tr("全部展开", "Expand all") : Tr("全部折叠", "Collapse all") };
            entry.Click += (_, _) => { foreach (TreeViewItem g in Hosts.Items) g.IsExpanded = expand; };
            node.ContextMenu.Items.Add(entry);
        }
        if (!categories)
        {
            node.AllowDrop = true;
            node.DragOver += (_, e) => { e.Effects = dragId != null && e.Data.GetDataPresent(DragFormat) ? DragDropEffects.Move : DragDropEffects.None; e.Handled = true; };
            node.Drop += (_, e) => { if (dragId != null && e.Data.GetDataPresent(DragFormat)) MoveTo(dragId, name); e.Handled = true; };
        }

        if (!categories && name != "未分组")
        {

            var rename = new MenuItem { Header = Tr("重命名分组") }; rename.Click += (_, _) => EditGroup(name);
            var remove = new MenuItem { Header = Tr("删除分组") }; remove.Click += (_, _) =>
            {
                if (MessageBox.Show(this, string.Format(Tr("删除「{0}」并将其中的项目移到未分组？", "Delete {0} and move its projects to Ungrouped?"), name), "PocketSSH", MessageBoxButton.YesNo) == MessageBoxResult.Yes)
                    try { UpdateGroup(name, "未分组"); } catch (Exception ex) { Error(ex); }
            };
            node.ContextMenu!.Items.Add(rename); node.ContextMenu.Items.Add(remove);
        }
        GroupHeading(node, name, categories); Hosts.Items.Add(node); return node;
    }
    private void EditGroup(string? old)
    {
        var d = Sheet(Tr(old == null ? "新建分组" : "重命名分组"), out var form);
        var name = Field(form, Tr("名称"), new TextBox { Text = old ?? "" });
        ButtonFor(form, Tr("保存"), () =>
        {
            string value = name.Text.Trim();
            if (value.Length == 0 || value == "未分组" || GroupNames.Contains(value)) throw new InvalidOperationException("请输入未使用的分组名");
            UpdateGroup(old, value); d.Close();
        }).IsDefault = true;
        d.Loaded += (_, _) => { name.Focus(); name.SelectAll(); }; d.ShowDialog();
    }
    private void UpdateGroup(string? old, string name)
    {
        var groups = GroupNames.Where(x => x != old).Append(name).Distinct().ToArray();
        var previous = workspace.Sync["groups"]?.DeepClone();
        var hosts = workspace.Hosts;
        var items = Projects.Where(p => old != null && p["group"]?.ToString() == old).ToList();
        workspace.Sync["groups"] = System.Text.Json.JsonSerializer.SerializeToNode(groups);
        workspace.Hosts = hosts.Select(h => h.group == old ? h with { group = name } : h).ToList();
        foreach (var item in items) item["group"] = name;
        try { Vault.Save(workspace); }
        catch { workspace.Sync["groups"] = previous; workspace.Hosts = hosts; foreach (var item in items) item["group"] = old; throw; }
        RefreshHosts();
    }
    private void ArrangeGroups()
    {
        if (!workspace.Display.Categories) foreach (string name in GroupNames.Where(x => x.Contains(Search.Text, StringComparison.OrdinalIgnoreCase))) GroupNode(name);
        var comparer = StringComparer.Create(System.Globalization.CultureInfo.CurrentCulture, System.Globalization.CompareOptions.NumericOrdering | System.Globalization.CompareOptions.IgnoreCase);
        static int CategoryOrder(string name) => name switch { "SSH" => 0, "数据库" => 1, "便签" => 2, "验证器" => 3, _ => 4 };
        static string Name(TreeViewItem row) => row.Tag is Host host ? host.name :
            (((JsonObject)row.Tag)["name"] ?? ((JsonObject)row.Tag)["title"])?.ToString() ?? "";
        static double Modified(TreeViewItem row) => row.Tag is Host host ? host.modified ?? double.MinValue :
            double.TryParse(((JsonObject)row.Tag)["modified"]?.ToString(), System.Globalization.CultureInfo.InvariantCulture, out double stamp) ? stamp : double.MinValue;
        var nodes = Hosts.Items.OfType<TreeViewItem>()
            .OrderBy(x => workspace.Display.Categories ? CategoryOrder((string)x.Tag) : Equals(x.Tag, "未分组") ? 1 : 0)
            .ThenBy(x => (string)x.Tag, comparer).ThenBy(x => (string)x.Tag, StringComparer.Ordinal).ToArray();
        Hosts.Items.Clear();
        foreach (var node in nodes)
        {
            var rows = node.Items.OfType<TreeViewItem>().OrderByDescending(Modified)
                .ThenBy(Name, comparer).ThenBy(x => RowId(x.Tag), StringComparer.OrdinalIgnoreCase).ToArray();
            node.Items.Clear(); foreach (var row in rows) node.Items.Add(row);
            Hosts.Items.Add(node);
        }
    }
}
