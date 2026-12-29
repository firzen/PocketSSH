using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace PocketSSH;

public static class SidebarLayout
{
    public static readonly DependencyProperty IsFolderProperty = DependencyProperty.RegisterAttached(
        "IsFolder", typeof(bool), typeof(SidebarLayout), new PropertyMetadata(false));
    public static bool GetIsFolder(DependencyObject target) => (bool)target.GetValue(IsFolderProperty);
    public static void SetIsFolder(DependencyObject target, bool value) => target.SetValue(IsFolderProperty, value);
}

public partial class MainWindow
{
    private readonly Dictionary<TextBlock, JsonObject> tokenPreviews = [];
    private void InitSidebar()
    {
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        timer.Tick += (_, _) => RefreshPreviews();
        Activated += (_, _) => RefreshPreviews();
        Deactivated += (_, _) => RefreshPreviews(true);
        Sidebar.IsVisibleChanged += (_, _) => RefreshPreviews();
        Closed += (_, _) => timer.Stop();
        timer.Start();
    }
    private void RefreshPreviews(bool hide = false)
    {
        foreach (var (label, item) in tokenPreviews)
        {
            string code = "••••••"; bool ending = false;
            if (!hide && !locked && IsActive && label.IsVisible)
            {
                try
                {
                    var value = Core.Call(new { op = "authenticator_code", item });
                    code = value.GetProperty("code").GetString()!;
                    ending = value.GetProperty("remaining").GetInt32() <= 5;
                }
                catch (InvalidOperationException) { }
            }
            label.Text = code;
            label.SetResourceReference(TextBlock.ForegroundProperty, ending ? "Warning" : "Primary");
        }
    }
    private void LabelWorkspace()
    {
        void LabelButton(Button button, string icon, string label, bool visible = false, string shortcut = "")
        {
            var line = new StackPanel { Orientation = Orientation.Horizontal };
            line.Children.Add(Ui.Icon(icon, 15));
            if (visible) line.Children.Add(new TextBlock { Text = label, Margin = new Thickness(6, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center });
            button.Content = line; button.ToolTip = label + shortcut;
            AutomationProperties.SetName(button, label);
        }
        LabelButton(NewButton, "plus", Tr("新建项目"), false, " (Ctrl+N)");
        LabelButton(WorkspaceOptions, "more", Tr("工作区选项", "Workspace options"));
        LabelButton(ClearQuery, "close", Tr("清除搜索", "Clear search"));
        LabelButton(SettingsAction, "settings", Tr("设置"), true);
        LabelButton(SyncAction, "sync", Tr("同步"), true);
        LabelButton(LockAction, "lock", Tr("锁定"), false, " (Ctrl+Shift+L)");
        LabelButton(SidebarAction, "sidebar", Tr("切换侧栏"), false, " (Ctrl+Shift+B)");
        LabelButton(DuplicateAction, "plus", Tr("新建同主机会话"), false, " (Ctrl+Shift+T)");
    }
    private void DuplicateActive(object sender, RoutedEventArgs e)
    {
        if ((Tabs.SelectedItem as TabItem)?.Tag is TerminalView t && sessions.TryGetValue(t, out var h)) Connect(h);
    }
    private void ClearSearch(object sender, RoutedEventArgs e) { Search.Clear(); Search.Focus(); }
    private void OpenWorkspaceOptions(object sender, RoutedEventArgs e)
    {
        var menu = new ContextMenu { PlacementTarget = WorkspaceOptions };
        void Entry(string text, Action action, bool? value = null)
        {
            var item = new MenuItem { Header = text, IsCheckable = value.HasValue, IsChecked = value == true };
            item.Click += (_, _) => action(); menu.Items.Add(item);
        }
        void Set(DisplayOptions next)
        {
            var old = workspace.Display; workspace.Display = next;
            try { Vault.Save(workspace); Resources["ProjectRowHeight"] = Typography.ProjectRow(next.Details); RefreshHosts(); }
            catch (Exception ex) { workspace.Display = old; Error(ex); }
        }
        var options = workspace.Display;
        Entry(Tr("工作区显示详情"), () => Set(options with { Details = !options.Details }), options.Details);
        Entry(Tr("分组视图", "Groups"), () => Set(options with { Categories = false }), !options.Categories);
        Entry(Tr("分类视图", "Categories"), () => Set(options with { Categories = true }), options.Categories);
        menu.Items.Add(new Separator());
        void Expand(bool open) { foreach (TreeViewItem group in Hosts.Items) group.IsExpanded = open; }
        Entry(Tr("全部展开", "Expand all"), () => Expand(true));
        Entry(Tr("全部折叠", "Collapse all"), () => Expand(false));
        menu.IsOpen = true;
    }
    private void GroupHeading(TreeViewItem node, string name, bool categories)
    {
        node.Style = (Style)FindResource("WorkspaceRow");
        SidebarLayout.SetIsFolder(node, true);
        node.Padding = new Thickness(22, 0, 0, 0);
        var line = new DockPanel { LastChildFill = true, Background = Brushes.Transparent };
        string label = (string)node.Header;
        line.Children.Add(new Viewbox { Width = 16, Height = 13, Child = Ui.Icon("folder", 13) });
        node.PreviewMouseLeftButtonDown += (_, e) =>
        {
            if (e.OriginalSource is not Visual source) return;
            for (DependencyObject? current = source; current != null && current != node; current = VisualTreeHelper.GetParent(current))
                if (current is Button or TreeViewItem) return;
            if (e.GetPosition(node).Y >= Typography.Row) return;
            node.Focus();
            node.IsSelected = true;
            if (e.ClickCount == 1) node.IsExpanded = !node.IsExpanded;
            e.Handled = true;
        };
        var slot = new Grid { Width = Math.Max(48, Typography.Caption * 3), MinHeight = 26 };
        DockPanel.SetDock(slot, Dock.Right);
        line.Children.Add(slot);
        var count = new TextBlock { HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center, FontSize = Typography.Caption, Margin = new Thickness(0, 0, 8, 0) };
        count.SetResourceReference(TextBlock.ForegroundProperty, "Secondary");
        count.SetBinding(TextBlock.TextProperty, new System.Windows.Data.Binding("Items.Count") { Source = node });
        slot.Children.Add(count);
        line.Children.Add(new TextBlock { Text = label, FontWeight = FontWeights.SemiBold, Margin = new Thickness(5, 0, 5, 0), TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center });
        {
            var add = new Button { Content = Ui.Icon("plus", 12), Padding = new Thickness(5, 3, 5, 3), ToolTip = Tr("新建项目") };
            AutomationProperties.SetName(add, Tr("新建项目") + " " + label);
            add.Click += (_, _) =>
            {
                var menu = new ContextMenu { PlacementTarget = add };
                PopulateNew(menu.Items, categories ? "未分组" : name); menu.IsOpen = true;
            };
            var more = new Button { Content = Ui.Icon("more", 12), Padding = new Thickness(5, 3, 5, 3), ToolTip = Tr("工作区选项", "Workspace options") };
            AutomationProperties.SetName(more, label + " " + Tr("工作区选项", "Workspace options"));
            more.Click += (_, _) => { node.ContextMenu!.PlacementTarget = more; node.ContextMenu.IsOpen = true; };
            var actions = new StackPanel { Orientation = Orientation.Horizontal };
            actions.Children.Add(add); actions.Children.Add(more); slot.Children.Add(actions);
            void ShowActions()
            {
                bool show = line.IsMouseOver || node.IsKeyboardFocused || line.IsKeyboardFocusWithin;
                count.Visibility = show ? Visibility.Hidden : Visibility.Visible;
                actions.Visibility = show ? Visibility.Visible : Visibility.Hidden;
            }
            line.MouseEnter += (_, _) => ShowActions(); line.MouseLeave += (_, _) => ShowActions();
            node.IsKeyboardFocusedChanged += (_, _) => ShowActions();
            line.IsKeyboardFocusWithinChanged += (_, _) => ShowActions();
            ShowActions();
        }
        node.Header = line; AutomationProperties.SetName(node, label);
    }
}
