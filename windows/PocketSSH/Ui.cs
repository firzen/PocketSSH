using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
namespace PocketSSH;

internal static class Ui
{
    internal static FrameworkElement Icon(string icon, double size)
    {
        if (icon == "auth")
        {
            var ring = new Border { CornerRadius = new CornerRadius(size / 2), BorderThickness = new Thickness(Math.Max(1, size / 15)), Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center };
            ring.SetResourceReference(Border.BorderBrushProperty, "Accent");
            var hash = new TextBlock { Text = "#", FontSize = size * .7, FontWeight = FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            hash.SetResourceReference(TextBlock.ForegroundProperty, "Accent"); ring.Child = hash; return ring;
        }
        if (icon is "mysql" or "postgres")
        {
            var source = new BitmapImage(new Uri($"pack://application:,,,/Icons/{icon}.png"));
            if (icon == "postgres") return new Image { Width = size, Height = size, Source = source };
            var mask = new Border { Width = size, Height = size, OpacityMask = new ImageBrush(source) { Stretch = Stretch.Uniform } };
            mask.SetResourceReference(Border.BackgroundProperty, "SSH");
            return mask;
        }
        var glyph = new TextBlock
        {
            FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"),
            FontSize = size,
            VerticalAlignment = VerticalAlignment.Center,
            Text = icon switch
            {
                "auth" => "\uE72E",
                "note" => "\uE8A5",
                "folder" => "\uE8B7",
                "addFolder" => "\uE8F4",
                "ssh" => "\uE756",
                "more" => "\uE712",
                "edit" => "\uE70F",
                "settings" => "\uE713",
                "sync" => "\uE895",
                "search" => "\uE721",
                "close" => "\uE711",
                "sidebar" => "\uE700",
                "plus" => "\uE710",
                "database" => "\uE8CE",
                "about" => "\uE946",
                "eye" => "\uE7B3",
                "appearance" => "\uE790",
                "lock" => "\uE72E",
                _ => "\uE8A5"
            }
        };
        glyph.SetResourceReference(TextBlock.ForegroundProperty, icon switch
        {
            "ssh" or "addFolder" => "SSH",
            "note" or "database" => "Purple",
            "auth" or "lock" or "sync" => "Accent",
            _ => "Secondary"
        });
        return glyph;
    }
    internal static FrameworkElement Heading(string title, string subtitle, string icon)
    {
        var row = new DockPanel { Margin = new Thickness(0, 0, 0, 16) };
        var badge = new Border { Width = 45, Height = 45, CornerRadius = new CornerRadius(12), Margin = new Thickness(0, 0, 13, 0), Child = new Viewbox { Child = Icon(icon, 21), Margin = new Thickness(11) } };
        badge.SetResourceReference(Border.BackgroundProperty, "Tint");
        row.Children.Add(badge);
        var labels = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        labels.Children.Add(new TextBlock { Text = title, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap }.WithSize("TitleSize"));
        if (subtitle.Length > 0)
        {
            var sub = new TextBlock { Text = subtitle, Margin = new Thickness(0, 4, 0, 0), TextWrapping = TextWrapping.Wrap }.WithSize("CaptionSize");
            sub.SetResourceReference(TextBlock.ForegroundProperty, "Secondary"); labels.Children.Add(sub);
        }
        row.Children.Add(labels);
        return row;
    }
}
