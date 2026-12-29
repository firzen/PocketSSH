using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace PocketSSH;

internal static class SyncLogin
{
    // Register the desktop redirect http://localhost:51239/ in the shared Entra app.
    public static async Task<JsonObject> Authorize(CancellationToken cancellation)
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
            await stream.WriteAsync("HTTP/1.1 200 OK\r\nConnection: close\r\nCache-Control: no-store\r\nContent-Type: text/plain\r\n\r\nReturn to PocketSSH to check your sign-in."u8.ToArray(), token);
            connection.Close();
            listener.Stop();
            var response = await Task.Run(() => Core.Call(new { op = "onedrive_auth_exchange", platform = "windows", callback, state, verifier }), token);
            return JsonNode.Parse(response.GetRawText())!.AsObject();
        }
    }
}
