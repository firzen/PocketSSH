using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;
using System.IO;
using System.Text.Json;
using System.Windows.Threading;

namespace PocketSSH;

public partial class MainWindow
{
    // One unused editor per window. A page that has seen note data is never pooled.
    private const string EditorPage = "https://editor.pocketssh.invalid/index.html";
    private WebView2? spareEditor;
    private Task? spareReady;
    private bool warmQueued;

    private System.Drawing.Color EditorPaper => workspace.Light
        ? System.Drawing.Color.FromArgb(250, 251, 247)
        : System.Drawing.Color.FromArgb(18, 25, 32);

    private WebView2 NewEditor() => new()
    {
        CreationProperties = new CoreWebView2CreationProperties { UserDataFolder = Path.Combine(Vault.Folder, "WebView") },
        DefaultBackgroundColor = EditorPaper,
        Visibility = System.Windows.Visibility.Hidden
    };

    private void DropSpare()
    {
        var old = spareEditor;
        spareEditor = null;
        spareReady = null;
        EditorStandby.Child = null;
        old?.Dispose();
    }

    private void WarmEditor()
    {
        if (warmQueued || spareEditor != null || stopped) return;
        warmQueued = true;
        Dispatcher.InvokeAsync(async () =>
        {
            warmQueued = false;
            if (stopped || locked || spareEditor != null) return;
            WebView2? view = null;
            try
            {
                view = spareEditor = NewEditor();
                EditorStandby.Child = view;
                spareReady = PrepareEditor(view);
                await spareReady;
            }
            catch
            {
                // Initialization errors are recoverable. A real open can retry or use source mode.
                if (view == spareEditor) DropSpare();
            }
        }, DispatcherPriority.ApplicationIdle);
    }

    private async Task PrepareEditor(WebView2 view)
    {
        await view.EnsureCoreWebView2Async().WaitAsync(TimeSpan.FromSeconds(15));
        var browser = view.CoreWebView2;
        browser.SetVirtualHostNameToFolderMapping("editor.pocketssh.invalid", Path.Combine(AppContext.BaseDirectory, "Editor"), CoreWebView2HostResourceAccessKind.DenyCors);
        browser.Settings.AreDevToolsEnabled = false;
        browser.Settings.AreDefaultContextMenusEnabled = false;
        bool navigating = false;
        browser.NavigationStarting += (_, e) =>
        {
            e.Cancel = navigating || e.Uri != EditorPage;
            if (!e.Cancel) navigating = true;
        };
        browser.NewWindowRequested += (_, e) => e.Handled = true;
        var loaded = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        browser.NavigationCompleted += (_, e) =>
        {
            if (!e.IsSuccess) loaded.TrySetException(new InvalidDataException());
        };
        browser.ProcessFailed += (_, e) =>
        {
            if (e.ProcessFailedKind is not (CoreWebView2ProcessFailedKind.BrowserProcessExited or CoreWebView2ProcessFailedKind.RenderProcessExited)) return;
            loaded.TrySetException(new InvalidOperationException());
            Dispatcher.InvokeAsync(() => { if (view == spareEditor) DropSpare(); });
        };
        void OnReady(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
        {
            if (e.Source != EditorPage) return;
            using var message = JsonDocument.Parse(e.WebMessageAsJson);
            if (message.RootElement.GetProperty("type").GetString() == "ready") loaded.TrySetResult();
        }
        await browser.AddScriptToExecuteOnDocumentCreatedAsync("""
            window.pocketPrewarm=true;
            window.webkit={messageHandlers:{note:{postMessage:m=>chrome.webview.postMessage(m)}}};
            """);
        browser.WebMessageReceived += OnReady;
        browser.Navigate(EditorPage);
        await loaded.Task.WaitAsync(TimeSpan.FromSeconds(15));
        browser.WebMessageReceived -= OnReady;
    }
}
