using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;
namespace PocketSSH;

internal static class ProjectArtwork
{
    internal static Grid Card(int index, string title)
    {
        var grid = new Grid { Height = 114 };
        var body = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        var illustration = new Grid { Height = 52, HorizontalAlignment = HorizontalAlignment.Center };
        body.Children.Add(illustration);
        body.Children.Add(new TextBlock { Text = title, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 10, 0, 0) });
        grid.Children.Add(body);
        var number = new TextBlock { Text = (index + 1).ToString(), FontFamily = new FontFamily("Consolas"), FontSize = 12, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        number.SetResourceReference(TextBlock.ForegroundProperty, "Secondary");
        var key = new Border { CornerRadius = new CornerRadius(5), Width = 18, Height = 18, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(7), Child = number };
        key.SetResourceReference(Border.BackgroundProperty, "Action"); grid.Children.Add(key);
        if (index is 1 or 2)
        {
            illustration.Children.Add(Ui.Icon(index == 1 ? "mysql" : "postgres", 46));
            var badge = new Border { Child = Ui.Icon("database", 16), CornerRadius = new CornerRadius(4), Padding = new Thickness(2), Margin = new Thickness(0, 0, -9, 0), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom };
            badge.SetResourceReference(Border.BackgroundProperty, "Panel"); illustration.Children.Add(badge);
        }
        else if (index == 5) illustration.Children.Add(Ui.Icon("addFolder", 40));
        else
        {
            var stack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var box = new Border { CornerRadius = new CornerRadius(7), Padding = new Thickness(8, 5, 8, 5), VerticalAlignment = VerticalAlignment.Center, Child = stack };
            box.SetResourceReference(Border.BackgroundProperty, "Tint");
            illustration.Children.Add(box);
            if (index == 0)
            {
                box.Background = new SolidColorBrush(Color.FromRgb(26, 41, 54)); box.Width = 70; box.Height = 42;
                var dots = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(1, 1, 0, 4) };
                for (int i = 0; i < 3; i++) dots.Children.Add(new Ellipse { Width = 4, Height = 4, Fill = Brushes.White, Opacity = .55, Margin = new Thickness(0, 0, 3, 0) });
                stack.Children.Add(dots);
            }
            var text = new TextBlock { Text = index == 0 ? ">_" : index == 3 ? "# Md" : "123 456", FontSize = index == 0 ? 19 : index == 3 ? 13 : 16, FontWeight = FontWeights.Bold, FontFamily = new FontFamily("Consolas") };
            text.SetResourceReference(TextBlock.ForegroundProperty, index == 3 ? "Purple" : "Accent"); stack.Children.Add(text);
            if (index == 0) text.Foreground = new SolidColorBrush(Color.FromRgb(120, 217, 184));
            if (index == 3)
            {
                box.Background = new SolidColorBrush(Color.FromArgb(32, 160, 119, 255));
                foreach (var width in new[] { 40, 30, 36 })
                {
                    var line = new Rectangle { Width = width, Height = 2, RadiusX = 1, RadiusY = 1, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 4, 0, 0) };
                    line.SetResourceReference(Shape.FillProperty, "Purple"); stack.Children.Add(line);
                }
            }
            if (index == 4)
            {
                stack.Orientation = Orientation.Horizontal;
                var ring = new Ellipse { Width = 15, Height = 15, StrokeThickness = 3, StrokeDashArray = new DoubleCollection { 9, 6 }, Margin = new Thickness(6, 0, 0, 0) };
                ring.SetResourceReference(Shape.StrokeProperty, "Accent"); stack.Children.Add(ring);
            }
        }
        return grid;
    }
}
