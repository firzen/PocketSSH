using System.Globalization;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;

namespace PocketSSH;

public partial class MainWindow
{
    private sealed record NoteStatus(string Count, string Time, string State, bool Saved);
    private readonly Dictionary<TabItem, Func<NoteStatus>> noteSummaries = new();
    private NoteStatus? CurrentNoteStatus() =>
        Tabs.SelectedItem is TabItem selected && noteSummaries.TryGetValue(selected, out var summary) ? summary() : null;

    private NoteStatus NoteSummary(JsonObject note, int count, string state)
    {
        var time = note["modified"]?.GetValue<double>() ?? 0;
        var date = new DateTime(2001, 1, 1, 0, 0, 0, DateTimeKind.Utc);
        var modified = time > 0 && time < (DateTime.MaxValue - date).TotalSeconds
            ? date.AddSeconds(time).ToLocalTime().ToString("t", CultureInfo.CurrentCulture) : "—";
        return new NoteStatus(string.Format(Tr("{0} 字", "{0} characters"), count), modified, Tr(state), state == "已保存");
    }

    private TextBox NoteGroupPicker(StackPanel form, string initial)
    {
        var value = new TextBox { Text = initial == "未分组" ? "" : initial, ToolTip = Tr("未分组") };
        var label = Tr("分组");
        form.Children.Add(new Label { Target = value, Content = label });
        System.Windows.Automation.AutomationProperties.SetName(value, label);
        var row = new DockPanel();
        var menu = new ContextMenu();
        var choose = ButtonFor(row, "⌄", () => menu.IsOpen = true);
        choose.Margin = new Thickness(6, 2, 0, 8);
        choose.Padding = new Thickness(10, 5, 10, 5);
        choose.ToolTip = Tr("选择分组", "Choose group");
        System.Windows.Automation.AutomationProperties.SetName(choose, (string)choose.ToolTip);
        menu.PlacementTarget = choose;
        menu.Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom;
        foreach (var group in GroupNames.Prepend("未分组").Distinct())
        {
            var option = new MenuItem { Header = group == "未分组" ? Tr(group) : group };
            option.Click += (_, _) => { value.Text = group == "未分组" ? "" : group; value.Focus(); };
            menu.Items.Add(option);
        }
        DockPanel.SetDock(choose, Dock.Right);
        var box = new Grid();
        box.Children.Add(value);
        var placeholder = new TextBlock { Text = Tr("未分组"), IsHitTestVisible = false, Margin = new Thickness(9, 2, 4, 8), VerticalAlignment = VerticalAlignment.Center };
        placeholder.SetResourceReference(TextBlock.ForegroundProperty, "Secondary");
        box.Children.Add(placeholder);
        void Hint() => placeholder.Visibility = value.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        value.TextChanged += (_, _) => Hint(); Hint();
        row.Children.Add(box); form.Children.Add(row);
        return value;
    }

    private Grid NoteButtons(StackPanel form, Window dialog)
    {
        var row = new Grid { Margin = new Thickness(-3, 12, -3, 0) };
        var cancel = ButtonFor(row, "取消", dialog.Close);
        cancel.HorizontalAlignment = HorizontalAlignment.Left;
        cancel.MinWidth = 82;
        form.Children.Add(row);
        return row;
    }

    private async void EditOpenNote(JsonObject item)
    {
        try
        {
            string id = item["id"]!.ToString();
            if (!toolTabs.TryGetValue(id, out var tab) || !await PrepareNoteClose(tab) || locked || !workspace.Notes.Contains(item)) return;
            var dialog = Sheet(Tr("编辑便签", "Edit note"), out var form);
            dialog.Width = 460; form.Children.Clear();
            form.Children.Add(Ui.Heading(dialog.Title, Tr("工作区"), "note"));
            var title = Field(form, "名称", new TextBox { Text = item["title"]!.ToString() });
            var group = NoteGroupPicker(form, item["group"]?.ToString() ?? "未分组");
            var save = ButtonFor(NoteButtons(form, dialog), "保存", () =>
            {
                if (locked || !workspace.Notes.Contains(item)) throw new InvalidOperationException(Tr("项目已变化，请重试"));
                string name = title.Text.Trim();
                if (name.Length == 0) throw new InvalidOperationException(Tr("请输入名称"));
                string destination = string.IsNullOrWhiteSpace(group.Text) ? "未分组" : group.Text.Trim();
                if (name != item["title"]!.ToString() || destination != item["group"]?.ToString())
                {
                    var before = new[] { "title", "group", "modified", "revision" }.ToDictionary(k => k, k => item[k]?.DeepClone());
                    item["title"] = name; item["group"] = destination;
                    item["modified"] = AppleTime(); item["revision"] = NewId();
                    try { Vault.Save(workspace); }
                    catch { foreach (var pair in before) item[pair.Key] = pair.Value; throw; }
                    // Preserve the live editor and its undo/selection state.
                    ((StackPanel)tab.Header).Children.OfType<TextBlock>().Last().Text = name;
                    noteTitles[tab].Text = name;
                    ConfigureTab(tab); RefreshHosts(); UpdateChrome();
                }
                dialog.DialogResult = true;
            });
            save.IsDefault = true; save.HorizontalAlignment = HorizontalAlignment.Right; save.MinWidth = 82;
            title.TextChanged += (_, _) => save.IsEnabled = !string.IsNullOrWhiteSpace(title.Text);
            dialog.Loaded += (_, _) => { title.Focus(); title.SelectAll(); };
            dialog.ShowDialog();
        }
        catch (Exception ex) { Error(ex); }
    }

    private async void DeleteOpenNote(JsonObject item)
    {
        try
        {
            string id = item["id"]!.ToString();
            if (!toolTabs.TryGetValue(id, out var tab) || !await PrepareNoteClose(tab) || locked || !workspace.Notes.Contains(item)) return;
            if (MessageBox.Show(this, string.Format(Tr("删除便签「{0}」并关闭标签？", "Delete note “{0}” and close its tab?"), item["title"]),
                "PocketSSH", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
            int index = workspace.Notes.IndexOf(item);
            if (index < 0 || !Tabs.Items.Contains(tab) || locked || syncExitPending) return;
            var previous = workspace.Sync.DeepClone().AsObject();
            Vault.ImagePins.Remove(id, out var pins);
            try
            {
                RecordDeletion("markdown", id);
                workspace.Notes.RemoveAt(index);
                Vault.Save(workspace);
            }
            catch
            {
                if (pins != null) Vault.ImagePins[id] = pins;
                workspace.Sync = previous;
                if (!workspace.Notes.Contains(item)) workspace.Notes.Insert(index, item);
                throw;
            }
            if (tab.Tag is Action cleanup) cleanup();
            Tabs.Items.Remove(tab); notePositions.Remove(id); RefreshHosts(); UpdateChrome();
        }
        catch (Exception ex) { Error(ex); }
    }
}
