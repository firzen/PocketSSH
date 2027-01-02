using System.Diagnostics;
using System.Net.Http;
using System.Reflection;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

using static PocketSSH.Localization;
namespace PocketSSH;

public sealed class SettingsWindow : Window
{
    private const string Releases = "https://github.com/firzen/PocketSSH/releases";
    private static readonly HttpClient Client = new() { Timeout = TimeSpan.FromSeconds(20) };
    private readonly StackPanel navigation = new() { Margin = new Thickness(10, 18, 10, 10) };
    private readonly TextBlock heading = new TextBlock() { FontWeight = FontWeights.Bold, Margin = new Thickness(22, 20, 22, 12) }.WithSize("TitleSize");
    private readonly ScrollViewer content = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(22, 0, 22, 20) };
    private readonly FrameworkElement?[] pages = new FrameworkElement?[4];
    private readonly Func<int, FrameworkElement> create;
    private readonly string[] labels = ["外观", "终端", "同步", "关于"];
    private readonly string[] icons = ["appearance", "ssh", "sync", "about"];
    private int section = -1;
    internal Func<System.Text.Json.Nodes.JsonObject>? ReadSyncDraft { get; set; }
    internal void Relabel()
    {
        if (Owner != null) Language = Owner.Language;
        Array.Clear(pages);
        SelectPage(section, true);
    }
    internal bool Busy { set { navigation.IsEnabled = !value; } }
    internal SettingsWindow(Window owner, Func<int, FrameworkElement> page)
    {
        create = page; Owner = owner; Language = owner.Language; Width = 712; Height = 648;
        MaxHeight = SystemParameters.WorkArea.Height * .94; MaxWidth = SystemParameters.WorkArea.Width * .96;
        MinHeight = Math.Min(400, MaxHeight); MinWidth = Math.Min(650, MaxWidth);
        ShowInTaskbar = false; WindowStartupLocation = WindowStartupLocation.CenterOwner;
        SetResourceReference(BackgroundProperty, "WorkspaceBackground");
        SetResourceReference(ForegroundProperty, "Primary");
        var root = new DockPanel();
        var sidebar = new Border { Width = 180, Child = new ScrollViewer { Content = navigation, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }, BorderThickness = new Thickness(0, 0, 1, 0) };
        sidebar.SetResourceReference(Border.BackgroundProperty, "Sidebar");
        sidebar.SetResourceReference(Border.BorderBrushProperty, "Divider");
        root.Children.Add(sidebar);
        var main = new DockPanel();
        DockPanel.SetDock(heading, Dock.Top); main.Children.Add(heading); main.Children.Add(content);
        root.Children.Add(main); Content = root;
        KeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Escape && !e.Handled) Close(); };
    }
    internal void SelectPage(int selected, bool reset = false)
    {
        if (reset) pages[selected] = null;
        if (section != selected || reset)
        {
            section = selected;
            content.Content = pages[selected] ??= selected == 3 ? About() : create(selected);
            content.ScrollToTop();
        }
        heading.Text = Translate(labels[selected]);
        Title = "PocketSSH · " + Translate("设置");
        navigation.Children.Clear();
        navigation.Children.Add(new TextBlock { Text = Translate("设置"), FontWeight = FontWeights.SemiBold, Margin = new Thickness(10, 0, 0, 14) }.WithSize("TitleSize"));
        for (int i = 0; i < labels.Length; i++)
        {
            int index = i;
            var row = new DockPanel { Width = 120 };
            row.Children.Add(Ui.Icon(icons[i], 16));
            row.Children.Add(new TextBlock { Text = Translate(labels[i]), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(10, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center });
            var link = new Button { Content = row, MinHeight = 40, Padding = new Thickness(6), Margin = new Thickness(0, 2, 0, 2) };
            System.Windows.Automation.AutomationProperties.SetName(link, i switch { 2 => Translate("同步设置"), 3 => Translate("关于 PocketSSH", "About PocketSSH"), _ => Translate(labels[i]) });
            System.Windows.Automation.AutomationProperties.SetItemStatus(link, i == selected ? Translate("已选择", "Selected") : "");
            if (i == selected) link.SetResourceReference(BackgroundProperty, "Tint"); else link.Background = Brushes.Transparent;
            link.Click += (_, _) => { SelectPage(index); navigation.Children[index + 1].Focus(); };
            navigation.Children.Add(link);
        }
    }
    internal static Border PanelFor(UIElement body)
    {
        var card = new Border { Child = body, CornerRadius = new CornerRadius(10), Padding = new Thickness(16, 12, 16, 12), Margin = new Thickness(0, 0, 0, 12) };
        card.SetResourceReference(Border.BackgroundProperty, "Panel"); return card;
    }
    internal static TextBlock Caption(string value)
    {
        var text = new TextBlock { Text = value, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 6, 0, 8) };
        text.SetResourceReference(TextBlock.FontSizeProperty, "CaptionSize");
        text.SetResourceReference(TextBlock.ForegroundProperty, "Secondary"); return text;
    }
    private FrameworkElement About()
    {
        var status = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 16, 0, 12) };
        var check = new Button { Content = Translate("检查更新"), Margin = new Thickness(0, 0, 12, 0) };
        var download = new Button { Content = Translate("查看发布页面") };
        var body = new StackPanel();
        var summary = new StackPanel();
        var version = Assembly.GetExecutingAssembly().GetName().Version;
        summary.Children.Add(Ui.Heading("PocketSSH", Translate("版本", "Version") + " " + (version == null ? "—" : version.ToString(3)), "ssh"));
        summary.Children.Add(Caption(Translate("在同一工作区管理 SSH、数据库、便签和验证器。")));
        body.Children.Add(PanelFor(summary));
        var updates = new StackPanel();
        updates.Children.Add(new TextBlock { Text = Translate("版本更新"), FontWeight = FontWeights.SemiBold }.WithSize("TitleSize"));
        updates.Children.Add(status);
        var actions = new WrapPanel(); actions.Children.Add(check); actions.Children.Add(download); updates.Children.Add(actions);
        updates.Children.Add(Caption(Translate("通过 GitHub 检查 Windows x64 版本。下载 ZIP 后手动解压。", "Check GitHub for Windows x64 releases. Download and extract the ZIP manually.")));
        body.Children.Add(PanelFor(updates));
        check.Click += async (_, _) => await CheckRelease(check, download, status);
        download.Click += (_, _) => { try { Process.Start(new ProcessStartInfo(download.Tag as string ?? Releases) { UseShellExecute = true }); } catch { status.Text = Translate("无法打开浏览器。"); } };
        _ = CheckRelease(check, download, status);
        return body;
    }
    internal static (Version Version, string Tag)? LatestWindowsRelease(JsonElement releases)
    {
        (Version Version, string Tag)? latest = null;
        foreach (var release in releases.EnumerateArray())
        {
            if (release.GetProperty("draft").GetBoolean()) continue;
            var tag = release.GetProperty("tag_name").GetString() ?? "";
            var match = System.Text.RegularExpressions.Regex.Match(tag, @"^v(\d+\.\d+\.\d+)(?:-windows-preview\.(\d+))?$");
            if (!match.Success || !Version.TryParse(match.Groups[1].Value, out var version)) continue;
            bool preview = match.Groups[2].Success;
            if (preview != release.GetProperty("prerelease").GetBoolean()) continue;
            int revision = int.MaxValue;
            if (preview && (!int.TryParse(match.Groups[2].Value, out revision) || revision <= 0)) continue;
            if (!release.GetProperty("assets").EnumerateArray().Any(asset =>
                {
                    var name = asset.GetProperty("name").GetString() ?? "";
                    return name.Contains("-windows-x64-", StringComparison.OrdinalIgnoreCase) && name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase);
                })) continue;
            var candidate = new Version(version.Major, version.Minor, version.Build, revision);
            if (latest == null || candidate > latest.Value.Version) latest = (candidate, tag);
        }
        return latest;
    }
    private async Task CheckRelease(Button check, Button download, TextBlock status)
    {
        if (!check.IsEnabled) return;
        check.IsEnabled = false; status.Text = Translate("正在检查更新…"); download.Content = Translate("查看发布页面");
        download.Tag = null;
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, "https://api.github.com/repos/firzen/PocketSSH/releases?per_page=100");
            request.Headers.UserAgent.ParseAdd("PocketSSH"); request.Headers.Accept.ParseAdd("application/vnd.github+json");
            using var response = await Client.SendAsync(request);
            response.EnsureSuccessStatusCode();
            using var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync());
            if (LatestWindowsRelease(json.RootElement) is not { } latest)
            {
                status.Text = Translate("暂未找到 Windows x64 发布版本。", "No Windows x64 release found.");
                return;
            }
            download.Tag = $"{Releases}/tag/{latest.Tag}";
            var current = Assembly.GetExecutingAssembly().GetName().Version;
            if (current != null && new Version(latest.Version.Major, latest.Version.Minor, latest.Version.Build) > new Version(current.Major, current.Minor, current.Build))
            {
                status.Text = Translate("发现新版本") + " · " + latest.Tag;
                download.Content = Translate("下载新版本");
            }
            else status.Text = Translate("当前已是最新版本。");
        }
        catch { status.Text = Translate("检查更新失败，请稍后重试或前往发布页面。"); }
        finally { check.IsEnabled = true; }
    }
}
