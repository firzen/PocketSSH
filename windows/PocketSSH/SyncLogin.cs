using System.Diagnostics;
using System.Security.Cryptography;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace PocketSSH;

internal static class SyncLogin
{
    // Register the desktop redirect http://localhost:51239/ in the shared Entra app.
    public static async Task<JsonObject> Authorize(CancellationToken cancellation, bool english, bool traditional, Action callbackReceived)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        limit.CancelAfter(TimeSpan.FromMinutes(3));
        var token = limit.Token;
        var flow = Core.Call(new { op = "onedrive_auth_begin", platform = "windows" });
        var state = flow.GetProperty("state").GetString();
        var verifier = flow.GetProperty("verifier").GetString();
        var uri = new Uri(flow.GetProperty("url").GetString()!);
        var redirect = new Uri(System.Web.HttpUtility.ParseQueryString(uri.Query)["redirect_uri"]!);
        if (!redirect.IsLoopback || redirect.Scheme != "http") throw new InvalidOperationException("登录回调无效");
        using var listener = new TcpListener(IPAddress.Loopback, redirect.Port) { ExclusiveAddressUse = true };
        listener.Start();
        Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });
        while (true)
        {
            using var connection = await listener.AcceptTcpClientAsync(token);
            using var stream = connection.GetStream();
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
            timeout.CancelAfter(TimeSpan.FromSeconds(5));
            var buffer = new byte[16384];
            int length = 0;
            try
            {
                while (length < buffer.Length)
                {
                    int n = await stream.ReadAsync(buffer.AsMemory(length), timeout.Token);
                    if (n == 0) break;
                    length += n;
                    if (buffer.AsSpan(0, length).IndexOf("\r\n\r\n"u8) >= 0) break;
                }
            }
            catch (OperationCanceledException) when (!token.IsCancellationRequested) { continue; }
            var lines = Encoding.ASCII.GetString(buffer, 0, length).Split("\r\n");
            var parts = lines[0].Split(' ');
            if (parts.Length != 3 || parts[0] != "GET" || !parts[1].StartsWith("/?", StringComparison.Ordinal)
                || !lines.Contains("Host: " + redirect.Authority, StringComparer.OrdinalIgnoreCase)
                || System.Web.HttpUtility.ParseQueryString(parts[1][1..])["state"] != state) continue;
            var callback = redirect.GetLeftPart(UriPartial.Authority) + parts[1];
            bool denied = System.Web.HttpUtility.ParseQueryString(parts[1][1..])["error"] != null;
            var page = CallbackResponse(english, traditional, denied);
            try { await stream.WriteAsync(page, timeout.Token); }
            catch (Exception ex) when (ex is System.IO.IOException || (ex is OperationCanceledException && !token.IsCancellationRequested))
            {
                // The authorization result is still valid if the browser closed its tab.
            }
            connection.Close();
            listener.Stop();
            if (!denied) callbackReceived();
            var response = await Task.Run(() => Core.Call(new { op = "onedrive_auth_exchange", platform = "windows", callback, state, verifier }), token).WaitAsync(token);
            return JsonNode.Parse(response.GetRawText())!.AsObject();
        }
    }
    internal static byte[] CallbackResponse(bool english, bool traditional, bool denied)
    {
        string lang = english ? "en" : traditional ? "zh-Hant" : "zh-CN";
        string title = denied
            ? english ? "OneDrive sign-in ended" : traditional ? "OneDrive 登入未完成" : "OneDrive 登录未完成"
            : english ? "OneDrive response received" : traditional ? "已收到 OneDrive 授權回應" : "已收到 OneDrive 授权响应";
        string description = denied
            ? english ? "Return to PocketSSH to try signing in again." : traditional ? "請返回 PocketSSH 重新登入。" : "请返回 PocketSSH 重新登录。"
            : english ? "Return to PocketSSH to see the connection result and sync your workspace." : traditional ? "請返回 PocketSSH 查看連線結果並同步工作區。" : "请返回 PocketSSH 查看连接结果并同步工作区。";
        string close = english ? "You can close this tab." : traditional ? "你可以關閉此分頁。" : "你可以关闭此标签页。";
        // Self-contained page. Clean the address bar without a second request to the listener.
        const string script = "history.replaceState(null,'','/');";
        string hash = Convert.ToBase64String(SHA256.HashData(Encoding.UTF8.GetBytes(script)));
        var html = $$"""
            <!doctype html>
            <html lang="{{lang}}">
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>{{title}} · PocketSSH</title>
            <script>{{script}}</script>
            <style>
            :root { color-scheme: light dark; --bg:#f4f6f7; --card:#fff; --text:#19262e; --muted:#465966; --line:#cbd6dc; --accent:#17694e; }
            @media (prefers-color-scheme: dark) {
              :root { --bg:#121920; --card:#1c252e; --text:#edf4f7; --muted:#b3c1cd; --line:#41515d; --accent:#78d9b8; }
            }
            * { box-sizing:border-box; }
            body { margin:0; min-height:100vh; display:grid; place-items:center; padding:24px;
              background:var(--bg); color:var(--text); font:1rem/1.6 system-ui,sans-serif; }
            main { width:min(100%,32rem); padding:clamp(20px,5vw,36px);
              background:var(--card); border:1px solid var(--line); border-radius:16px; }
            .app { display:flex; align-items:center; gap:12px; color:var(--accent); font-weight:650; }
            .mark { padding:2px 9px; border:1px solid var(--line); border-radius:7px; font-family:monospace; }
            h1 { font-size:clamp(1.25rem,4vw,1.65rem); line-height:1.3; margin:18px 0 8px; }
            p { margin:8px 0 0; color:var(--muted); }
            </style>
            <main>
              <div class="app"><span class="mark" aria-hidden="true">&gt;_</span>PocketSSH</div>
              <h1>{{title}}</h1>
              <p>{{description}}</p>
              <p>{{close}}</p>
            </main>
            </html>
            """;
        return Encoding.UTF8.GetBytes($"HTTP/1.1 200 OK\r\nConnection: close\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nContent-Security-Policy: default-src 'none'; script-src 'sha256-{hash}'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {Encoding.UTF8.GetByteCount(html)}\r\n\r\n{html}");
    }
}
