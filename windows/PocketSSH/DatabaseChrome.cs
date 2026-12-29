using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Automation;
using System.Windows.Media;
using System.Windows.Input;

namespace PocketSSH;

public partial class MainWindow
{
    private static ScrollViewer? DbScroll(DependencyObject root)
    {
        if (root is ScrollViewer viewer) return viewer;
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
            if (DbScroll(VisualTreeHelper.GetChild(root, i)) is { } child) return child;
        return null;
    }
    private ContentControl? dbObjectsHost;
    private void AttachDatabaseObjects()
    {
        if (dbObjectsHost != null) return;
        var area = ProjectTreeArea;
        var tree = new RowDefinition();
        var divider = new RowDefinition { Height = GridLength.Auto };
        var objects = new RowDefinition();
        area.RowDefinitions.Add(tree);
        area.RowDefinitions.Add(divider);
        area.RowDefinitions.Add(objects);
        var split = new GridSplitter
        {
            Height = 5,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            ResizeDirection = GridResizeDirection.Rows,
            ResizeBehavior = GridResizeBehavior.PreviousAndNext,
            Background = Brushes.Transparent
        };
        AutomationProperties.SetName(split, Tr("数据库对象", "Database objects"));
        Grid.SetRow(split, 1);
        area.Children.Add(split);
        dbObjectsHost = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
        Grid.SetRow(dbObjectsHost, 2);
        area.Children.Add(dbObjectsHost);
        double height = 210;
        void Switch()
        {
            var next = Tabs.SelectedItem is TabItem selected ? DatabaseStateFor(selected)?.Objects : null;
            if (dbObjectsHost.Content != null && objects.ActualHeight > 0) height = objects.ActualHeight;
            dbObjectsHost.Content = next;
            tree.MinHeight = next == null ? 0 : 100;
            tree.Height = new GridLength(1, GridUnitType.Star);
            objects.MinHeight = next == null ? 0 : 110;
            objects.Height = new GridLength(next == null ? 0 : Math.Min(height, Math.Max(110, area.ActualHeight - 105)));
            split.Visibility = dbObjectsHost.Visibility = next == null ? Visibility.Collapsed : Visibility.Visible;
        }
        Tabs.SelectionChanged += (_, e) => { if (e.OriginalSource == Tabs) Switch(); };
        area.SizeChanged += (_, _) => { if (dbObjectsHost.Content != null && objects.ActualHeight > area.ActualHeight - 105) objects.Height = new GridLength(Math.Max(110, area.ActualHeight - 105)); };
        Switch();
    }

    private Button DbAction(Panel parent, string title, Action run, string color = "Primary")
    {
        var button = ButtonFor(parent, title, run);
        button.Margin = new Thickness(1);
        button.Padding = new Thickness(8, 4, 8, 4);
        button.Background = Brushes.Transparent;
        button.BorderThickness = new Thickness(0);
        button.SetResourceReference(ForegroundProperty, color);
        return button;
    }

    private static void DbIcon(Button b, string glyph, string title)
    {
        b.Content = glyph;
        b.FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets");
        b.ToolTip = title;
        AutomationProperties.SetName(b, title);
    }

    private static TextBlock DbText(string color = "Secondary")
    {
        var text = new TextBlock { VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
        text.SetResourceReference(ForegroundProperty, color);
        return text;
    }

    private static void DbDock(DockPanel parent, FrameworkElement child, Dock side)
    {
        DockPanel.SetDock(child, side);
        parent.Children.Add(child);
    }

    private static Border DbBar(FrameworkElement child, bool shade = false)
    {
        var border = new Border { Child = child, Padding = new Thickness(12, 0, 12, 0), BorderThickness = new Thickness(0, 0, 0, 1) };
        border.SetResourceReference(Border.BorderBrushProperty, "Divider");
        if (shade) border.SetResourceReference(Border.BackgroundProperty, "Sidebar");
        return border;
    }
}
