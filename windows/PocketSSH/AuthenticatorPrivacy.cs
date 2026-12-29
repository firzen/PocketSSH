using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using ZXing;

namespace PocketSSH;

internal static class AuthenticatorPrivacy
{
    [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] private static extern bool OpenClipboard(IntPtr handle);
    [DllImport("user32.dll")] private static extern bool CloseClipboard();
    [DllImport("user32.dll")] private static extern bool EmptyClipboard();
    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out NativePoint point);
    [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr hwnd, IntPtr dc);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleBitmap(IntPtr dc, int width, int height);
    [DllImport("gdi32.dll")] private static extern IntPtr SelectObject(IntPtr dc, IntPtr bitmap);
    [DllImport("gdi32.dll")] private static extern bool BitBlt(IntPtr target, int x, int y, int width, int height, IntPtr source, int sx, int sy, uint op);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr handle);
    [DllImport("gdi32.dll")] private static extern bool DeleteDC(IntPtr dc);
    [DllImport("dwmapi.dll")] private static extern int DwmFlush();
    [StructLayout(LayoutKind.Sequential)] private struct NativePoint { public int X, Y; }

    public static void Copy(string value)
    {
        if (string.IsNullOrEmpty(value)) return;
        Clipboard.SetText(value);
        var revision = GetClipboardSequenceNumber();
        if (revision == 0 || Clipboard.GetText() != value) return;
        int attempts = 0;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            if (GetClipboardSequenceNumber() != revision) return;
            if (OpenClipboard(IntPtr.Zero))
            {
                try { if (GetClipboardSequenceNumber() != revision || EmptyClipboard()) return; }
                finally { CloseClipboard(); }
            }
            if (++attempts >= 21) return;
            timer.Interval = TimeSpan.FromMilliseconds(250);
            timer.Start();
        };
        timer.Start();
    }

    public static string Decode(BitmapSource source)
    {
        if ((long)source.PixelWidth * source.PixelHeight > 16_777_216) throw new InvalidOperationException(Localization.Translate("图片过大", "Image too large"));
        var image = new FormatConvertedBitmap(source, PixelFormats.Bgra32, null, 0);
        var pixels = new byte[image.PixelWidth * image.PixelHeight * 4];
        try
        {
            image.CopyPixels(pixels, image.PixelWidth * 4, 0);
            var scanner = new BarcodeReaderGeneric { AutoRotate = true };
            scanner.Options.PossibleFormats = [BarcodeFormat.QR_CODE];
            scanner.Options.TryHarder = true;
            var results = scanner.DecodeMultiple(pixels, image.PixelWidth, image.PixelHeight, RGBLuminanceSource.BitmapFormat.BGRA32);
            var values = (results ?? []).Select(x => x.Text).Where(x => !string.IsNullOrEmpty(x)).Distinct().ToArray();
            if (values.Length != 1) throw new InvalidOperationException(Localization.Translate("请选择只包含一个验证器二维码的图片或选区"));
            return values[0];
        }
        finally { CryptographicOperations.ZeroMemory(pixels); }
    }

    // Work in physical screen coordinates so the region can span monitors of different scales.
    public static string? SelectRegion(Window owner)
    {
        var surface = new Canvas { Background = new SolidColorBrush(Color.FromArgb(65, 0, 0, 0)) };
        var border = new Border { BorderBrush = Brushes.White, BorderThickness = new Thickness(2) };
        surface.Children.Add(border);
        var hint = new Border
        {
            Background = new SolidColorBrush(Color.FromArgb(230, 18, 25, 32)),
            Padding = new Thickness(14, 8, 14, 8),
            CornerRadius = new CornerRadius(8),
            IsHitTestVisible = false,
            Child = new TextBlock { Foreground = Brushes.White, Text = Localization.Translate("拖动框选一个二维码，按 Esc 取消", "Drag to select one QR code. Press Esc to cancel.") }
        };
        surface.Children.Add(hint);
        surface.Loaded += (_, _) =>
        {
            var point = surface.PointFromScreen(owner.PointToScreen(new Point(owner.ActualWidth / 2, 0)));
            Canvas.SetLeft(hint, Math.Max(0, point.X - hint.ActualWidth / 2));
            Canvas.SetTop(hint, Math.Max(0, point.Y + 18));
        };
        var overlay = new Window { Owner = owner, Title = Localization.Translate("框选二维码", "Select QR code"), WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent, ResizeMode = ResizeMode.NoResize, Topmost = true, ShowInTaskbar = false, Cursor = Cursors.Cross, Content = surface };
        NativePoint start = default, end = default;
        overlay.SourceInitialized += (_, _) => SetWindowPos(new WindowInteropHelper(overlay).Handle, new IntPtr(-1), GetSystemMetrics(76), GetSystemMetrics(77), GetSystemMetrics(78), GetSystemMetrics(79), 0);
        overlay.KeyDown += (_, e) => { if (e.Key == Key.Escape) overlay.Close(); };
        surface.MouseLeftButtonDown += (_, _) => { if (GetCursorPos(out start)) { hint.Visibility = Visibility.Collapsed; surface.CaptureMouse(); } };
        surface.MouseMove += (_, e) =>
        {
            if (!surface.IsMouseCaptured) return;
            var a = surface.PointFromScreen(new Point(start.X, start.Y)); var b = e.GetPosition(surface);
            Canvas.SetLeft(border, Math.Min(a.X, b.X)); Canvas.SetTop(border, Math.Min(a.Y, b.Y));
            border.Width = Math.Abs(a.X - b.X); border.Height = Math.Abs(a.Y - b.Y);
        };
        surface.MouseLeftButtonUp += (_, _) =>
        {
            if (!surface.IsMouseCaptured) return;
            surface.ReleaseMouseCapture();
            overlay.DialogResult = GetCursorPos(out end);
        };
        if (overlay.ShowDialog() != true) return null;
        int w = Math.Abs(end.X - start.X), h = Math.Abs(end.Y - start.Y);
        if (w < 8 || h < 8) return null;
        if ((long)w * h > 16_777_216) throw new InvalidOperationException(Localization.Translate("图片过大", "Image too large"));
        DwmFlush();
        var screen = GetDC(IntPtr.Zero);
        if (screen == IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
        var dc = CreateCompatibleDC(screen);
        var bitmap = CreateCompatibleBitmap(screen, w, h);
        var old = SelectObject(dc, bitmap);
        try
        {
            if (old == IntPtr.Zero || !BitBlt(dc, 0, 0, w, h, screen, Math.Min(start.X, end.X), Math.Min(start.Y, end.Y), 0x40CC0020))
                throw new System.ComponentModel.Win32Exception();
            return Decode(Imaging.CreateBitmapSourceFromHBitmap(bitmap, IntPtr.Zero, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions()));
        }
        finally
        {
            SelectObject(dc, old); DeleteObject(bitmap); DeleteDC(dc); ReleaseDC(IntPtr.Zero, screen);
        }
    }
}
