using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
namespace PocketSSH;

public partial class MainWindow
{
    private void ChooseProject()
    {
        var dialog = Sheet(Tr("打开项目", "Open project"), out var panel);
        dialog.Width = 550;
        var query = Field(panel, "搜索项目", new TextBox());
        var results = new ListBox { Height = 300, DisplayMemberPath = "Title" };
        results.SetResourceReference(BackgroundProperty, "Sidebar");
        results.SetResourceReference(ForegroundProperty, "Primary");
        panel.Children.Add(results);
        var choices = new List<Choice>();
        foreach (TabItem tab in Tabs.Items)
        {
            var header = (StackPanel)tab.Header;
            var title = header.Children.OfType<TextBlock>().Last().Text;
            choices.Add(new Choice(Tr("已打开") + "   " + title, title, () => Tabs.SelectedItem = tab));
        }
        foreach (var h in workspace.Hosts) choices.Add(new Choice($"{h.group}  /  SSH   {h.name}", h.address + " " + h.user, () => Connect(h)));
        foreach (var item in Projects)
        {
            var title = (item["title"] ?? item["name"])!.ToString();
            var kind = workspace.Notes.Contains(item) ? Tr("便签") : workspace.Postgres.Contains(item) ? Tr("数据库") : Tr("验证器");
            choices.Add(new Choice(item["group"] + "  /  " + kind + "   " + title, (item["text"] ?? item["host"] ?? item["account"])?.ToString() ?? "", () => OpenProject(item)));
        }
        void Filter()
        {
            results.ItemsSource = choices.Where(c => c.Title.Contains(query.Text, StringComparison.OrdinalIgnoreCase) || c.Search.Contains(query.Text, StringComparison.OrdinalIgnoreCase)).ToList();
            results.SelectedIndex = results.Items.Count > 0 ? 0 : -1;
        }
        Filter(); query.TextChanged += (_, _) => Filter();
        void Open() { if (results.SelectedItem is Choice choice) { dialog.Close(); choice.Run(); } }
        dialog.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter) { e.Handled = true; Open(); }
            if (e.Key is Key.Up or Key.Down && results.Items.Count > 0)
            {
                results.SelectedIndex = (results.SelectedIndex + (e.Key == Key.Down ? 1 : -1) + results.Items.Count) % results.Items.Count;
                results.ScrollIntoView(results.SelectedItem); e.Handled = true;
            }
        };
        results.MouseDoubleClick += (_, _) => Open();
        dialog.Loaded += (_, _) => query.Focus(); dialog.ShowDialog();
    }
    private sealed record Choice(string Title, string Search, Action Run);
}
