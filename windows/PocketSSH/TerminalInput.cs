using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Documents;
using System.Windows.Media;
using static PocketSSH.Localization;

namespace PocketSSH;

internal sealed partial class TerminalView
{
    // Keep an actual WPF text store at the cursor. TSF owns candidate
    // placement, composition and cancellation. Only committed text goes to SSH.
    private readonly TextBox input = new()
    {
        IsUndoEnabled = false,
        IsTabStop = false,
        BorderThickness = new Thickness(0),
        Padding = new Thickness(0),
        Margin = new Thickness(0),
        ContextMenu = null,
        Foreground = Brushes.White,
        Background = Brushes.Transparent,
        CaretBrush = Brushes.Transparent,
        IsHitTestVisible = false,
        FocusVisualStyle = null
    };
    private bool composing;
    private readonly TextBox reader = new()
    {
        IsReadOnly = true,
        IsTabStop = false,
        IsHitTestVisible = false,
        Focusable = false,
        Opacity = 0,
        AcceptsReturn = true,
        IsUndoEnabled = false,
        Width = 1,
        Height = 1
    };
    private bool accessible;
    private void InitializeInput()
    {
        Children.Add(reader); Children.Add(input);
        GotKeyboardFocus += (_, e) => { if (e.NewFocus == this) input.Focus(); };
        InputMethod.SetIsInputMethodEnabled(input, true);
        TextCompositionManager.AddPreviewTextInputStartHandler(input, (_, _) => composing = true);
        TextCompositionManager.AddPreviewTextInputUpdateHandler(input, (_, e) => composing = e.TextComposition.CompositionText.Length > 0);
        input.PreviewTextInput += (_, e) =>
        {
            composing = false;
            // WM_SYSCHAR carries the layout-resolved character. Never consume
            // Alt+F4, Alt+Tab, Alt+Space or right-Alt/AltGr input as Meta.
            if (e.SystemText.Length != 0)
            {
                if (TerminalKeys.Meta(e.SystemText, Keyboard.IsKeyDown(Key.LeftAlt),
                    Keyboard.IsKeyDown(Key.RightAlt) || Keyboard.Modifiers.HasFlag(ModifierKeys.Control)) is { } sequence)
                {
                    Send(sequence);
                    e.Handled = true;
                }
                return;
            }
            if (e.Text.Length != 0) Send(e.Text);
            // Do not suppress the TSF commit. WPF may still be applying
            // composition edits; clear the transient text after that dispatch.
            if (e.TextComposition is not FrameworkTextComposition) e.Handled = true;
            Dispatcher.InvokeAsync(() => { if (!composing) input.Clear(); });
        };
        input.LostKeyboardFocus += (_, _) => { composing = false; input.Clear(); };
        DataObject.AddPastingHandler(input, (_, e) => e.CancelCommand());
        input.CommandBindings.Add(new CommandBinding(ApplicationCommands.Paste, (_, e) => { e.Handled = true; PasteText(); }));
    }
    private void PlaceInput()
    {
        if (Frame.ValueKind != JsonValueKind.Object) return;
        var cursor = Frame.GetProperty("cursor");
        double x = cursor[1].GetInt32() * cellWidth;
        SetLeft(input, x); SetTop(input, cursor[0].GetInt32() * cellHeight);
        input.Width = Math.Max(cellWidth, ActualWidth - x);
        input.Height = cellHeight;
    }
    protected override AutomationPeer OnCreateAutomationPeer()
    {
        // Expose output independently of the IME's editable text store.
        // The standard read-only TextBox peer supplies UIA TextPattern.
        accessible = true;
        reader.Text = screen.Text;
        return new TerminalPeer(this);
    }
    private sealed class TerminalPeer(TerminalView terminal) : FrameworkElementAutomationPeer(terminal)
    {
        protected override string GetClassNameCore() => "Terminal";
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Document;
        public override object? GetPattern(PatternInterface pattern)
        {
            if (pattern is PatternInterface.Text or PatternInterface.Value)
                return UIElementAutomationPeer.CreatePeerForElement(terminal.reader)?.GetPattern(pattern);
            return base.GetPattern(pattern);
        }
    }
    private void PasteText()
    {
        string text;
        try { text = Clipboard.GetText(); }
        catch (COMException) { MessageBox.Show(Window.GetWindow(this), Translate("无法访问剪贴板", "Clipboard unavailable")); return; }
        if (confirmPaste && text.IndexOfAny(['\n', '\r']) >= 0)
        {
            var dialog = new Window { Owner = Window.GetWindow(this), Title = Translate("确认粘贴", "Confirm paste"), Width = 520, SizeToContent = SizeToContent.Height, WindowStartupLocation = WindowStartupLocation.CenterOwner };
            var panel = new StackPanel { Margin = new Thickness(20) };
            dialog.Content = panel;
            dialog.SetResourceReference(BackgroundProperty, "Panel");
            panel.Children.Add(Ui.Heading(dialog.Title, Translate("粘贴内容包含换行，可能直接执行命令", "Pasting line breaks may execute commands immediately."), "ssh"));
            panel.Children.Add(new TextBox { IsReadOnly = true, FontFamily = new("Cascadia Mono, Consolas"), Text = text.Length <= 400 ? text : text[..400] + "…", MaxHeight = 220, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, TextWrapping = TextWrapping.Wrap });
            var actions = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right };
            panel.Children.Add(actions);
            var cancel = new Button { Content = Translate("取消", "Cancel"), IsCancel = true, IsDefault = true };
            actions.Children.Add(cancel); dialog.Loaded += (_, _) => cancel.Focus();
            void Choice(string label, bool trim)
            {
                var button = new Button { Content = label };
                button.Click += (_, _) => { if (trim) text = text.TrimEnd('\r', '\n'); dialog.DialogResult = true; };
                actions.Children.Add(button);
            }
            if (text[^1] is '\n' or '\r') Choice(Translate("移除末尾换行并粘贴", "Paste without trailing line breaks"), true);
            Choice(Translate("粘贴", "Paste"), false);
            if (dialog.ShowDialog() != true) return;
        }
        if (text.Length > 0) Send(text, paste: true);
    }
}
