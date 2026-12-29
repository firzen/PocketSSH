using System.IO;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Threading;

namespace PocketSSH;

public partial class MainWindow
{
    private bool syncing, syncDialogOpen, syncAgain;
    private readonly DispatcherTimer syncTimer = new() { Interval = TimeSpan.FromMinutes(5) };
    private readonly SemaphoreSlim tokenLock = new(1, 1);
    private readonly DispatcherTimer afterEdit = new() { Interval = TimeSpan.FromSeconds(8) };
    private bool syncExitApproved, syncExitPending;

    // A transfer browser is modeless and never edits workspace records.
    private bool HasWorkspaceDialog => OwnedWindows.OfType<Window>().Any(w => w is not TransferWindow);
    private string? lastSyncError;
    private int syncConflicts;
    private string SyncResult() => syncConflicts > 0
        ? string.Format(Tr("同步完成，保留了 {0} 个冲突副本，请搜索 (Conflict) 查看", "Synced. Search for (Conflict) to review {0} conflict copies."), syncConflicts)
        : Tr("同步完成 · ", "Synced · ") + workspace.Sync["last"];
    private void HideSyncBanner(object sender, RoutedEventArgs args)
    {
        lastSyncError = null; syncConflicts = 0;
        RefreshSyncBanner();
    }
    private void RefreshSyncBanner()
    {
        bool waiting = syncExitPending && lastSyncError == null;
        SyncBanner.Visibility = waiting || lastSyncError != null || syncConflicts > 0 ? Visibility.Visible : Visibility.Collapsed;
        SyncProgress.Visibility = waiting ? Visibility.Visible : Visibility.Collapsed;
        DismissSync.Visibility = waiting ? Visibility.Collapsed : Visibility.Visible;
        DismissSync.Content = Tr("关闭", "Close");
        SyncMessage.SetResourceReference(ForegroundProperty, waiting ? "Primary" : "Warning");
        SyncMessage.Text = waiting ? Tr("正在保存并同步，即将退出…", "Saving and syncing before quitting…")
            : lastSyncError == null ? SyncResult() : Tr("自动同步失败 · ", "Auto-sync failed · ") + Tr(lastSyncError);
        SyncMessage.ToolTip = SyncMessage.Text;
        var last = workspace.Sync["last"]?.ToString();
        SyncStamp.Visibility = last == null ? Visibility.Collapsed : Visibility.Visible;
        SyncStamp.Text = last == null ? "" : Tr("同步", "Sync") + " · " + last.Split(' ').Last();
        SyncStamp.ToolTip = Tr("上次同步 · ", "Last sync · ") + last;
        if (SyncBanner.IsVisible)
            System.Windows.Automation.Peers.UIElementAutomationPeer.FromElement(SyncMessage)?.RaiseAutomationEvent(System.Windows.Automation.Peers.AutomationEvents.LiveRegionChanged);
    }
    private void ScheduleSync()
    {
        if (!Dispatcher.CheckAccess()) { Dispatcher.InvokeAsync(ScheduleSync); return; }
        if (syncExitPending) return;
        if (syncing) { syncAgain = true; return; }
        afterEdit.Stop();
        afterEdit.Start();
    }

    private bool DelayExitForSync(System.ComponentModel.CancelEventArgs args)
    {
        if (syncExitApproved || !ready) return false;
        args.Cancel = true;
        syncExitPending = true;
        Dispatcher.InvokeAsync(async () =>
        {
            var previousFocus = System.Windows.Input.Keyboard.FocusedElement;
            IsEnabled = false;
            lastSyncError = null;
            RefreshSyncBanner();
            try
            {
                while (syncing) await Task.Delay(150);
                await FlushOpenNotes();
                if (foldsDirty) { Vault.Save(workspace); foldsDirty = false; }
                if (!locked && workspace.Sync["automatic"]?.GetValue<bool>() == true)
                {
                    try { await Synchronize(false); }
                    catch (Exception ex)
                    {
                        lastSyncError = ex.Message;
                        if (MessageBox.Show(this, Tr(ex.Message) + "\n" + Tr("本机资料已保存，仍要退出吗？", "Local data is saved. Exit anyway?"), Tr("自动同步失败"), MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
                    }
                }
                syncExitApproved = true;
            }
            catch (Exception ex) { Error(ex); }
            finally
            {
                IsEnabled = true; syncExitPending = false; RefreshSyncBanner();
                if (!syncExitApproved && previousFocus != null) System.Windows.Input.Keyboard.Focus(previousFocus);
            }
            if (syncExitApproved) Close();
        });
        return true;
    }

    private void InitSync()
    {
        syncTimer.Tick += async (_, _) => await AutoSync();
        Vault.Saved += ScheduleSync;
        afterEdit.Tick += async (_, _) => { afterEdit.Stop(); await AutoSync(); };
        Closed += (_, _) => { Vault.Saved -= ScheduleSync; afterEdit.Stop(); syncTimer.Stop(); };
        syncTimer.Start();
        _ = AutoSync();
    }

    private async Task AutoSync()
    {
        if (syncExitPending || locked || syncing || syncDialogOpen || HasWorkspaceDialog || !IsEnabled || !IsVisible || Vault.Password.Length == 0
            || workspace.Sync["automatic"]?.GetValue<bool>() != true) return;
        try { await Synchronize(false); }
        catch (Exception ex) { lastSyncError = ex.Message; RefreshSyncBanner(); }
    }

    private static JsonObject ObjectOf(JsonElement value) => JsonNode.Parse(value.GetRawText())!.AsObject();

    private void RecordDeletion(string kind, string id)
    {
        object item = kind == "ssh" ? workspace.Hosts.Single(x => x.id == id)
            : (kind switch
            {
                "markdown" => workspace.Notes,
                "postgres" => workspace.Postgres,
                "authenticator" => workspace.Authenticators,
                _ => throw new ArgumentException(nameof(kind))
            })
                .Single(x => x["id"]!.GetValue<string>() == id);
        var result = Core.Call(new { op = "workspace_deletion", kind, item, receipts = workspace.Sync["receipts"] ?? new JsonObject() });
        workspace.Sync["receipts"] = ObjectOf(result.GetProperty("receipts"));
    }

    private static async Task<JsonObject> SendCloud(JsonObject request) =>
        await Task.Run(() => ObjectOf(Core.Call(request)));

    private async Task<JsonObject> Transport(JsonObject settings)
    {
        var request = new JsonObject { ["workspaceVersion"] = 4 };
        if (settings["provider"]?.ToString() == "s3")
        {
            request["config"] = settings["s3"]?.DeepClone() ?? throw new InvalidOperationException("请先设置 S3");
            return request;
        }
        await tokenLock.WaitAsync();
        try
        {
            var tokens = settings["tokens"]?.AsObject() ?? throw new InvalidOperationException("请先登录 OneDrive");
            if (tokens["expires_at"]!.GetValue<long>() < DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 120)
            {
                var refresh = tokens["refresh_token"]?.GetValue<string>() ?? throw new InvalidOperationException("请重新登录 OneDrive");
                var updated = await Task.Run(() => ObjectOf(Core.Call(new { op = "onedrive_auth_refresh", refresh_token = refresh })));
                updated["refresh_token"] ??= refresh;
                settings["tokens"] = tokens = updated;
                if (ReferenceEquals(settings, workspace.Sync)) Vault.Save(workspace);
            }
            request["access_token"] = tokens["access_token"]!.GetValue<string>();
            request["target"] = settings["target"]?.ToString() ?? "";
            return request;
        }
        finally { tokenLock.Release(); }
    }

    private static string Target(JsonObject sync)
    {
        if (sync["provider"]?.ToString() != "s3") return "drive/" + sync["target"]!.ToString();
        var config = sync["s3"]!;
        return JsonSerializer.Serialize(new[] { config["endpoint"]!.ToString(), config["bucket"]!.ToString(), config["prefix"]!.ToString() });
    }

    private static async Task<JsonObject> Attachment(JsonObject transport, string id, byte[]? content = null)
    {
        var request = transport.DeepClone().AsObject();
        request["attachment"] = id;
        request["op"] = request.ContainsKey("config") ? "s3_attachment" : "onedrive_attachment";
        if (content != null) request["ciphertext"] = Convert.ToBase64String(content);
        return await SendCloud(request);
    }

    private async Task<byte[]> DownloadAttachment(string id)
    {
        var result = await Attachment(await Transport(workspace.Sync), id);
        return Convert.FromBase64String(result["ciphertext"]!.ToString());
    }

    private static HashSet<string> References(JsonObject note) =>
        Regex.Matches(note["text"]!.GetValue<string>(), "attachment://([0-9a-f]{64})").Select(m => m.Groups[1].Value).ToHashSet();

    private static string SnapshotOf(Workspace data) => JsonSerializer.Serialize(new
    {
        data.Hosts,
        data.Postgres,
        data.Notes,
        data.Authenticators,
        data.AttachmentKeys,
        groups = data.Sync["groups"],
        receipts = data.Sync["receipts"]
    });

    private async Task<string> Synchronize(bool rebuild, JsonObject? proposed = null, string? newPassword = null)
    {
        if (syncing) throw new InvalidOperationException("正在同步");

        syncing = true;
        try
        {
            await FlushOpenNotes();
            var previous = workspace.Sync;
            var initialPassword = Vault.Password;
            var settings = proposed ?? previous;
            var target = Target(settings);
            var transport = await Transport(settings);
            bool s3 = transport.ContainsKey("config");
            var snapshot = SnapshotOf(workspace);
            var request = transport.DeepClone().AsObject();
            request["op"] = s3 ? (rebuild ? "sync_rebuild" : "sync") : (rebuild ? "onedrive_rebuild" : "onedrive_sync");
            request["confirmed"] = rebuild;
            if (rebuild && newPassword != null) request["rotatePassword"] = true;
            request["password"] = newPassword ?? Vault.Password;
            request["hosts"] = JsonSerializer.SerializeToNode(workspace.Hosts);
            request["postgres"] = JsonSerializer.SerializeToNode(workspace.Postgres);
            request["authenticators"] = JsonSerializer.SerializeToNode(workspace.Authenticators);
            var notes = JsonSerializer.SerializeToNode(workspace.Notes)!.AsArray();
            foreach (var node in notes)
            {
                var note = node!.AsObject();
                var refs = References(note);
                note.Remove("attachmentKeys");
                if (refs.Count > 0) note["attachmentKeys"] = JsonSerializer.SerializeToNode(refs.ToDictionary(id => id, id => workspace.AttachmentKeys[id]));
            }
            request["notes"] = notes;
            request["groups"] = settings["groups"]?.DeepClone() ?? new JsonArray();
            request["workspaceDeletions"] = settings["receipts"]?.DeepClone() ?? new JsonObject();
            if (settings["baselines"]?[target] is JsonNode baseline) request["workspaceBaseline"] = baseline.DeepClone();
            var response = await SendCloud(request);
            if (response["requiredUploads"] is JsonArray required)
            {
                foreach (var item in required)
                {
                    var id = item!.ToString();
                    byte[] ciphertext;
                    try { ciphertext = ReadAttachment(id); }
                    catch (IOException) when (previous["provider"] != null)
                    {
                        // A note pulled from the old provider may not have been viewed locally yet.
                        ciphertext = await DownloadAttachment(id);
                    }
                    var result = await Attachment(transport, id, ciphertext);
                    if (result["verified"]?.GetValue<bool>() != true) throw new InvalidDataException("附件上传验证失败");
                }
                request["verifiedAttachments"] = required.DeepClone();
                response = await SendCloud(request);
            }
            if (response["workspaceBaseline"]?["items"] is not JsonObject || response["groups"] is not JsonArray)
                throw new InvalidDataException("云端资料已变化，请重新同步");
            await FlushOpenNotes();
            if (locked || (proposed == null && HasWorkspaceDialog) || !ReferenceEquals(workspace.Sync, previous) || snapshot != SnapshotOf(workspace)
                || Vault.Password != initialPassword || !IsLoaded)
                throw new InvalidOperationException("本机资料已变化，请重新同步");
            var next = workspace.HeadersOnly();
            next.Sync = settings.DeepClone().AsObject();
            next.Hosts = response["hosts"]!.Deserialize<List<Host>>()!;
            next.Postgres = response["postgres"]!.Deserialize<List<JsonObject>>()!;
            next.Authenticators = response["authenticators"]!.Deserialize<List<JsonObject>>()!;
            next.Notes = response["notes"]!.Deserialize<List<JsonObject>>()!;
            var received = new HashSet<string>();
            foreach (var note in next.Notes)
            {
                var keys = note["attachmentKeys"]?.Deserialize<Dictionary<string, string>>() ?? [];
                if (!References(note).SetEquals(keys.Keys)) throw new InvalidDataException("附件密钥缺失");
                foreach (var (id, key) in keys)
                {
                    if (Convert.FromBase64String(key).Length != 32) throw new InvalidDataException("附件密钥无效");
                    received.Add(id);
                    next.AttachmentKeys[id] = key;
                }
                note.Remove("attachmentKeys");
            }
            var known = next.Sync["attachments"] ??= new JsonObject();
            var pending = next.Sync["cleanup"] ??= new JsonObject();
            var obsolete = known[target]?.Deserialize<HashSet<string>>() ?? [];
            obsolete.UnionWith(pending[target]?.Deserialize<HashSet<string>>() ?? []);
            obsolete.ExceptWith(received);
            known[target] = JsonSerializer.SerializeToNode(received);
            pending[target] = JsonSerializer.SerializeToNode(obsolete);
            next.Sync["groups"] = response["groups"]!.DeepClone();
            (next.Sync["baselines"] ??= new JsonObject())[target] = response["workspaceBaseline"]!.DeepClone();
            var receipts = next.Sync["receipts"] ??= new JsonObject();
            if (response["confirmedDeletions"] is JsonObject confirmed)
                foreach (var (id, revision) in confirmed)
                {
                    var history = (receipts[id] ??= new JsonArray()).AsArray();
                    if (!history.Any(entry => JsonNode.DeepEquals(entry, revision))) history.Add(revision!.DeepClone());
                }
            next.Sync["last"] = DateTimeOffset.Now.ToString("yyyy-MM-dd HH:mm");
            var changed = ReconcileNotes(next);
            if (newPassword != null) Vault.Change(next, newPassword); else Vault.Save(next);
            syncAgain = false;
            workspace = next;
            RefreshNoteTabs(changed);
            RefreshHosts();
            var conflicts = next.Hosts.Select(h => h.name).Concat(next.Notes.Concat(next.Postgres).Concat(next.Authenticators)
                .Select(x => (x["title"] ?? x["name"])!.ToString())).Count(x => x.EndsWith(" (Conflict)", StringComparison.Ordinal));
            // Each delete is rechecked against the latest authenticated V4 index by Rust.
            if (obsolete.Count > 0)
            {
                foreach (var id in obsolete.ToArray())
                {
                    if (!ReferenceEquals(next, workspace) || locked || !IsLoaded) break;
                    var cleanup = transport.DeepClone().AsObject();
                    cleanup["op"] = s3 ? "s3_attachment" : "onedrive_attachment";
                    cleanup["attachment"] = id;
                    cleanup["remove"] = true;
                    cleanup["password"] = request["password"]!.ToString();
                    try
                    {
                        var status = await SendCloud(cleanup);
                        if (status["removed"]?.GetValue<bool>() == true || status["retained"]?.GetValue<bool>() == true)
                            obsolete.Remove(id);
                    }
                    catch { break; } // Leave pending receipts for the next successful sync.
                }
                if (ReferenceEquals(next, workspace) && IsLoaded)
                {
                    pending[target] = JsonSerializer.SerializeToNode(obsolete);
                    var scheduled = syncAgain; Vault.Save(workspace); syncAgain = scheduled;
                }
            }
            lastSyncError = null;
            syncConflicts = conflicts;
            RefreshSyncBanner();
            return SyncResult();
        }
        finally { syncing = false; if (syncAgain) { syncAgain = false; ScheduleSync(); } }
    }
}
