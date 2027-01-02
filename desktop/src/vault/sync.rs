//! S3 workspace v4 adapter for the encrypted desktop archive.
mod attachments;

use self::attachments::{Attachments, Received};
use super::*;
use std::collections::{BTreeMap, BTreeSet};

const RECEIPTS: &str = "workspace-conflict-deletions.v1";
const NOTES: &str = "workspace-notes.v3";
type Receipts = BTreeMap<String, BTreeSet<String>>;

#[derive(Deserialize, Serialize, zeroize::Zeroize)]
#[zeroize(drop)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Config {
    endpoint: String,
    region: String,
    access_key: String,
    secret_key: String,
    bucket: String,
    prefix: String,
}

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub(crate) enum Request {
    Test {
        config: Config,
    },
    Sync {
        config: Config,
        password: String,
    },
    Rebuild {
        config: Config,
        password: String,
        confirmed: bool,
    },
}

pub(crate) struct ProviderSync {
    pub(crate) workspace_request: Value,
    pub(crate) attachment_request: Value,
    pub(crate) target: Vec<String>,
    pub(crate) settings: Vec<(String, String)>,
}

impl ProviderSync {
    fn s3(config: &Config, rebuild: bool) -> Result<Self, String> {
        let settings = encode_entry(config)?;
        Ok(Self {
            workspace_request: json!({
                "op": if rebuild { "sync_rebuild" } else { "sync" },
                "workspaceVersion": 4, "confirmed": rebuild, "config": config
            }),
            attachment_request: json!({"op":"s3_attachment","workspaceVersion":4,"config":config}),
            target: vec![
                "s3".into(),
                config.endpoint.clone(),
                config.bucket.clone(),
                config.prefix.clone(),
            ],
            settings: vec![
                ("s3.v1".into(), settings.clone()),
                ("autosync.v1".into(), settings),
                ("sync-provider.v1".into(), STANDARD.encode("s3")),
            ],
        })
    }
}

static SYNCING: Mutex<()> = Mutex::new(());

#[tauri::command]
pub(crate) async fn wait_for_workspace_sync(
    window: tauri::WebviewWindow,
    quitting: bool,
) -> Result<(), String> {
    if window.label() != "main" {
        return Err("只能从主窗口等待工作区同步".into());
    }
    super::onedrive::wait_for_manual_sync(quitting).await;
    tauri::async_runtime::spawn_blocking(|| {
        let _sync = SYNCING.lock().map_err(|_| "同步状态不可用")?;
        Ok(())
    })
    .await
    .map_err(|_| "等待工作区同步中断")?
}

struct Transfer {
    request: Value,
    account: String,
    image: Vec<u8>,
    receipts: Receipts,
    attachments: Attachments,
}

fn prepare(workspace: &Workspace, plan: &ProviderSync, password: &str) -> Result<Transfer, String> {
    let store = workspace.store.as_ref().ok_or("请先解锁工作区")?;
    let mut notes = workspace.notes.sync_items()?;
    // Foundation's JSONEncoder escapes slashes.
    let target = json!(plan.target).to_string().replace('/', "\\/");
    let suffix = STANDARD.encode(ring::digest::digest(
        &ring::digest::SHA256,
        target.as_bytes(),
    ));
    let account = format!("workspace-baseline.v4.{suffix}");
    let legacy = format!("workspace-baseline.v3.{suffix}");
    let attachments = Attachments::prepare(workspace, &account, &mut notes)?;
    let baseline: Option<Value> = decode_account(
        store
            .archive
            .entries
            .get(&account)
            .or_else(|| store.archive.entries.get(&legacy)),
    )?;
    let receipts: Receipts =
        decode_account(store.archive.entries.get(RECEIPTS))?.unwrap_or_default();
    let mut request = plan.workspace_request.clone();
    request["password"] = json!(password);
    request["hosts"] = json!(workspace.hosts);
    request["notes"] = json!(notes);
    request["groups"] = json!(workspace.notes.groups());
    request["postgres"] = json!(store.grouped_records(DATABASE_ACCOUNT)?);
    request["authenticators"] = json!(store.grouped_records(AUTHENTICATOR_ACCOUNT)?);
    request["workspaceDeletions"] = json!(receipts);
    if let Some(baseline) = baseline {
        request["workspaceBaseline"] = baseline;
    }
    Ok(Transfer {
        request,
        account,
        image: store.image.clone(),
        receipts,
        attachments,
    })
}

fn apply(
    workspace: &mut Workspace,
    transfer: &Transfer,
    plan: &ProviderSync,
    mut result: Value,
    received: Received,
    password: &str,
) -> Result<Value, String> {
    let store = workspace.store.as_mut().ok_or("请先解锁工作区")?;
    if store.image != transfer.image {
        return Err("本机资料在同步期间发生变化，请重新同步".into());
    }
    let password_changed = password != store.password.as_str();
    #[cfg(target_os = "macos")]
    let directory = store.path.parent().ok_or("工作区目录无效")?.to_path_buf();
    #[cfg(target_os = "macos")]
    let remember = password_changed && legacy::has_remembered(&directory);
    let hosts: Vec<Host> =
        serde_json::from_value(result["hosts"].take()).map_err(|_| "同步主机资料无效")?;
    let groups: Vec<String> =
        serde_json::from_value(result["groups"].take()).map_err(|_| "同步分组资料无效")?;
    let databases: GroupedRecords =
        serde_json::from_value(result["postgres"].take()).map_err(|_| "同步数据库连接资料无效")?;
    let authenticators: GroupedRecords = serde_json::from_value(result["authenticators"].take())
        .map_err(|_| "同步验证器资料无效")?;
    let baseline = result["workspaceBaseline"].take();
    if !baseline["items"].is_object() || !baseline["groups"].is_array() {
        return Err("同步基准无效".into());
    }
    let notes = result["notes"].take();
    let mut receipts = transfer.receipts.clone();
    if let Some(confirmed) = result.get_mut("confirmedDeletions") {
        let confirmed: BTreeMap<String, String> =
            serde_json::from_value(confirmed.take()).map_err(|_| "同步删除记录无效")?;
        for (id, revision) in confirmed {
            receipts.entry(id).or_default().insert(revision);
        }
    }
    let mut entries = vec![
        ("hosts.v1", encode_entry(&hosts)?),
        (DATABASE_ACCOUNT, encode_entry(&databases)?),
        (AUTHENTICATOR_ACCOUNT, encode_entry(&authenticators)?),
        (RECEIPTS, encode_entry(&receipts)?),
        (&transfer.account, encode_entry(&baseline)?),
    ];
    entries.extend(
        plan.settings
            .iter()
            .map(|(account, value)| (account.as_str(), value.clone())),
    );
    let attachment_entries = received.entries(&transfer.account, &transfer.attachments)?;
    entries.extend(
        attachment_entries
            .iter()
            .map(|(account, value)| (account.as_str(), value.clone())),
    );
    let mut pending = Vec::new();
    let staged = (|| {
        let notes = workspace.notes.stage_synced(notes, groups, &mut pending)?;
        entries.push((NOTES, notes.encode_groups()?));
        received.install(
            store
                .path
                .parent()
                .ok_or("工作区目录无效")?
                .join("attachments")
                .as_path(),
        )?;
        store.replace_entries_with_password(entries, password_changed.then_some(password))?;
        Ok::<_, String>(notes)
    })();
    let notes = match staged {
        Ok(notes) => notes,
        Err(error) => {
            for path in pending {
                let _ = fs::remove_file(path);
            }
            return Err(error);
        }
    };
    #[cfg(target_os = "macos")]
    let remember_update_failed =
        remember && legacy::update_remembered(&directory, password, true).is_err();
    #[cfg(target_os = "macos")]
    if remember_update_failed {
        let _ = legacy::update_remembered(&directory, password, false);
    }
    #[cfg(not(target_os = "macos"))]
    let remember_update_failed = false;
    workspace.notes.remove_replaced_bodies(&notes);
    workspace.notes = notes;
    workspace.hosts = hosts;
    let profile_groups = profile_groups(&databases)
        .chain(profile_groups(&authenticators))
        .map(str::to_owned)
        .collect();
    Ok(
        json!({"uploaded":result["uploaded"].as_bool().unwrap_or(false), "projects":workspace_projects(workspace, profile_groups), "rememberUpdateFailed":remember_update_failed}),
    )
}

#[tauri::command]
pub(crate) fn workspace_s3_settings(
    state: tauri::State<'_, Mutex<Workspace>>,
) -> Result<Value, String> {
    let workspace = state.lock().map_err(|_| "工作区暂不可用")?;
    let store = workspace.store.as_ref().ok_or("请先解锁工作区")?;
    let config: Option<Config> = decode_account(store.archive.entries.get("s3.v1"))?;
    Ok(config.map_or(Value::Null, |config| {
        json!({
            "endpoint": config.endpoint, "region": config.region, "bucket": config.bucket,
            "prefix": config.prefix,
            "savedKeys": !config.access_key.is_empty() && !config.secret_key.is_empty()
        })
    }))
}

#[tauri::command]
pub(crate) fn workspace_s3_remember_password(
    window: tauri::WebviewWindow,
    state: tauri::State<'_, Mutex<Workspace>>,
    enabled: Option<bool>,
) -> Result<bool, String> {
    if window.label() != "settings" {
        return Err("请从设置窗口管理自动解锁".into());
    }
    let workspace = state.lock().map_err(|_| "工作区暂不可用")?;
    let store = workspace.store.as_ref().ok_or("请先解锁工作区")?;
    #[cfg(target_os = "macos")]
    {
        let directory = store.path.parent().ok_or("工作区目录无效")?;
        if let Some(enabled) = enabled {
            if read_image(&store.path)? != store.image {
                return Err("本机资料已被其他实例修改，请重新解锁".into());
            }
            legacy::update_remembered(directory, &store.password, enabled)?;
        }
        Ok(legacy::has_remembered(directory))
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (store, enabled);
        Ok(false)
    }
}

#[tauri::command]
pub(crate) fn synced_projects(state: tauri::State<'_, Mutex<Workspace>>) -> Result<Value, String> {
    let workspace = state.lock().map_err(|_| "工作区暂不可用")?;
    let store = workspace.store.as_ref().ok_or("请先解锁工作区")?;
    Ok(workspace_projects(&workspace, store.group_names()?))
}

fn resolve_config(workspace: &Workspace, mut config: Config) -> Result<Config, String> {
    let store = workspace.store.as_ref().ok_or("请先解锁工作区")?;
    if config.access_key.is_empty() && config.secret_key.is_empty() {
        let saved: Config = decode_account(store.archive.entries.get("s3.v1"))?
            .ok_or("请输入 Access Key 和 Secret Key")?;
        if config.endpoint != saved.endpoint || config.bucket != saved.bucket {
            return Err("同步目标已更改，请重新输入 Access Key 和 Secret Key".into());
        }
        config.access_key.clone_from(&saved.access_key);
        config.secret_key.clone_from(&saved.secret_key);
    }
    if config.access_key.is_empty() || config.secret_key.is_empty() {
        return Err("请输入 Access Key 和 Secret Key".into());
    }
    Ok(config)
}

type NotePhaseSender = (uuid::Uuid, std::sync::mpsc::SyncSender<bool>);
static NOTE_PHASE: Mutex<Option<NotePhaseSender>> = Mutex::new(None);

#[tauri::command]
pub(crate) fn finish_sync_note_phase(
    window: tauri::WebviewWindow,
    token: uuid::Uuid,
    success: bool,
) -> Result<(), String> {
    if window.label() != "main" {
        return Err("便签确认必须来自主窗口".into());
    }
    let mut pending = NOTE_PHASE.lock().map_err(|_| "便签状态不可用")?;
    if pending
        .as_ref()
        .is_some_and(|(expected, _)| *expected == token)
    {
        if let Some((_, sender)) = pending.take() {
            let _ = sender.send(success);
        }
    }
    Ok(())
}

fn note_phase(main: &tauri::WebviewWindow, phase: &str) -> Result<bool, String> {
    let token = uuid::Uuid::new_v4();
    let (send, receive) = std::sync::mpsc::sync_channel(1);
    *NOTE_PHASE.lock().map_err(|_| "便签状态不可用")? = Some((token, send));
    let command = format!("window.runSyncNotePhase?.('{phase}', '{token}')");
    let reply = main.eval(command).ok().and_then(|()| {
        receive
            .recv_timeout(std::time::Duration::from_secs(20))
            .ok()
    });
    NOTE_PHASE.lock().map_err(|_| "便签状态不可用")?.take();
    reply.ok_or_else(|| "主窗口未能确认便签状态".into())
}

#[tauri::command]
pub(crate) async fn workspace_s3(app: AppHandle, request: Request) -> Result<Value, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let _operation = SYNCING.try_lock().map_err(|_| "同步正在进行，请稍后重试")?;
        let state = app.state::<Mutex<Workspace>>();
        let lock = || state.lock().map_err(|_| "工作区暂不可用".to_owned());
        let (config, password, rebuild) = match request {
            Request::Test { config } => {
                let (config, image) = {
                    let workspace = lock()?;
                    let config = resolve_config(&workspace, config)?;
                    let image = workspace
                        .store
                        .as_ref()
                        .ok_or("请先解锁工作区")?
                        .image
                        .clone();
                    (config, image)
                };
                let result = call(json!({"op":"s3_test","workspaceVersion":4,"config":config}))?;
                let mut workspace = lock()?;
                let store = workspace.store.as_mut().ok_or("请先解锁工作区")?;
                if store.image != image {
                    return Err("本机资料在连接测试期间发生变化，请重试".into());
                }
                store.replace_account("s3.v1", &config)?;
                return Ok(result);
            }
            Request::Sync { config, password } => (config, Zeroizing::new(password), false),
            Request::Rebuild {
                config,
                password,
                confirmed,
            } => {
                let password = Zeroizing::new(password);
                if !confirmed {
                    return Err("重建同步空间需要明确确认".into());
                }
                (config, password, true)
            }
        };
        if !password.is_empty() && password.chars().count() < 6 {
            return Err("请输入至少 6 个字符的同步加密密码".into());
        }
        let plan = ProviderSync::s3(&resolve_config(&*lock()?, config)?, rebuild)?;
        let result = sync_locked(&app, plan, password);
        if result
            .as_ref()
            .is_ok_and(|result| result.get("projects").is_some())
        {
            if let Some(main) = app.get_webview_window("main") {
                let _ = main.eval("window.reloadS3Automatic?.()");
            }
        }
        result
    })
    .await
    .map_err(|_| "同步任务中断")?
}

pub(crate) async fn run_provider_sync(
    app: AppHandle,
    plan: ProviderSync,
    password: Zeroizing<String>,
    wait_for_active: bool,
) -> Result<Value, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let _operation = if wait_for_active {
            SYNCING.lock().map_err(|_| "同步状态不可用")?
        } else {
            SYNCING.try_lock().map_err(|_| "同步正在进行，请稍后重试")?
        };
        sync_locked(&app, plan, password)
    })
    .await
    .map_err(|_| "同步任务中断")?
}

fn s3_auto_config(store: &UnlockedArchive) -> Result<(Option<Config>, bool), String> {
    let provider = store
        .archive
        .entries
        .get("sync-provider.v1")
        .map(|encoded| STANDARD.decode(encoded).map_err(|_| "同步服务设置无效"))
        .transpose()?;
    let config = decode_account(store.archive.entries.get("autosync.v1"))?;
    Ok((config, matches!(provider.as_deref(), None | Some(b"s3"))))
}

#[tauri::command]
pub(crate) fn workspace_s3_auto_state(
    app: AppHandle,
    enabled: Option<bool>,
) -> Result<Value, String> {
    let state = app.state::<Mutex<Workspace>>();
    let mut workspace = state.lock().map_err(|_| "工作区暂不可用")?;
    let Some(store) = workspace.store.as_mut() else {
        return Ok(json!({"available":false,"enabled":false}));
    };
    let (config, selected) = s3_auto_config(store)?;
    if let Some(enabled) = enabled {
        let _operation = SYNCING.try_lock().map_err(|_| "同步正在进行，请稍后重试")?;
        if config.is_none() {
            return Err("请先完成一次 S3 同步".into());
        }
        if enabled || selected {
            store.replace_entries([(
                "sync-provider.v1",
                STANDARD.encode(if enabled { "s3" } else { "none" }),
            )])?;
        }
        if let Some(main) = app.get_webview_window("main") {
            let _ = main.eval("window.reloadS3Automatic?.()");
        }
    }
    let (config, selected) = s3_auto_config(store)?;
    let onedrive = super::onedrive::automatic_configured(store)?;
    Ok(
        json!({"available":config.is_some(),"enabled":config.is_some() && selected,"onedrive":onedrive}),
    )
}

#[tauri::command]
pub(crate) async fn workspace_s3_automatic(
    app: AppHandle,
    wait_for_active: bool,
) -> Result<Value, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let _operation = if wait_for_active {
            SYNCING.lock().map_err(|_| "同步状态不可用")?
        } else {
            match SYNCING.try_lock() {
                Ok(lock) => lock,
                Err(_) => return Ok(json!({"busy":true})),
            }
        };
        let state = app.state::<Mutex<Workspace>>();
        let config = {
            let workspace = state.lock().map_err(|_| "工作区暂不可用")?;
            workspace.store.as_ref().map(s3_auto_config).transpose()?
        };
        let Some((Some(config), true)) = config else {
            return Ok(json!({"skipped":true}));
        };
        sync_locked(
            &app,
            ProviderSync::s3(&config, false)?,
            Zeroizing::new(String::new()),
        )
    })
    .await
    .map_err(|_| "同步任务中断")?
}

#[tauri::command]
pub(crate) fn workspace_s3_saved_key(
    window: tauri::WebviewWindow,
    state: tauri::State<'_, Mutex<Workspace>>,
    field: &str,
    endpoint: &str,
    bucket: &str,
    password: String,
) -> Result<String, String> {
    let password = Zeroizing::new(password);
    if window.label() != "settings" {
        return Err("请从同步设置读取已保存的密钥".into());
    }
    let workspace = state.lock().map_err(|_| "工作区暂不可用")?;
    let store = workspace.store.as_ref().ok_or("请先解锁工作区")?;
    if password.as_str() != store.password.as_str() {
        return Err("统一加密密码不正确".into());
    }
    let config: Config =
        decode_account(store.archive.entries.get("s3.v1"))?.ok_or("尚未保存 S3 密钥")?;
    if config.endpoint != endpoint || config.bucket != bucket {
        return Err("当前目标与已保存的 S3 目标不同".into());
    }
    match field {
        "access" => Ok(config.access_key.clone()),
        "secret" => Ok(config.secret_key.clone()),
        _ => Err("S3 密钥字段无效".into()),
    }
}

#[tauri::command]
pub(crate) fn workspace_s3_copy_key(
    window: tauri::WebviewWindow,
    state: tauri::State<'_, Mutex<Workspace>>,
    field: &str,
    endpoint: &str,
    bucket: &str,
    value: Option<String>,
    password: Option<String>,
) -> Result<(), String> {
    let value = value.map(Zeroizing::new);
    let mut password = Zeroizing::new(password.unwrap_or_default());
    if window.label() != "settings" {
        return Err("请从同步设置复制密钥".into());
    }
    let key = match value {
        Some(value) => value,
        None => Zeroizing::new(workspace_s3_saved_key(
            window.clone(), state, field, endpoint, bucket, std::mem::take(&mut *password),
        )?),
    };
    #[cfg(target_os = "macos")]
    return super::pasteboard::copy(window.app_handle(), &key, true);
    #[cfg(target_os = "windows")]
    return super::pasteboard::copy(&window, &key);
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        let _ = key;
        Err("当前平台不支持此剪贴板操作".into())
    }
}

fn sync_locked(
    app: &AppHandle,
    plan: ProviderSync,
    mut password: Zeroizing<String>,
) -> Result<Value, String> {
    let rebuild = matches!(
        plan.workspace_request["op"].as_str(),
        Some("sync_rebuild" | "onedrive_rebuild")
    );
    if rebuild && plan.workspace_request["confirmed"] != true {
        return Err("重建同步空间需要明确确认".into());
    }
    let state = app.state::<Mutex<Workspace>>();
    let lock = || state.lock().map_err(|_| "工作区暂不可用".to_owned());
    let main = app
        .get_webview_window("main")
        .ok_or("主窗口不可用，无法保存便签草稿")?;
    match note_phase(&main, "prepare") {
        Ok(true) => (),
        Ok(false) => return Err("便签草稿未保存，已停止同步".into()),
        Err(error) => {
            let _ = main.eval("window.cancelSyncNotePreparation?.()");
            return Err(error);
        }
    }
    let mut result = (|| {
        let mut transfer = {
            let workspace = lock()?;
            if password.is_empty() {
                let store = workspace.store.as_ref().ok_or("请先解锁工作区")?;
                password.push_str(&store.password);
            }
            prepare(&workspace, &plan, &password)?
        };
        // Upload only after the core authenticates the remote index and
        // requests the exact attachments needed by the merged snapshot.
        let mut attempts = 0;
        let mut response = loop {
            attempts += 1;
            if attempts > 8 {
                return Err("云端附件清单持续变化，请重新同步".into());
            }
            transfer.attachments.authorize(&mut transfer.request);
            let mut response = crate::call_envelope(transfer.request.clone())?;
            if let Some(required) = response["data"].get("requiredUploads") {
                transfer
                    .attachments
                    .upload_required(&plan.attachment_request, required)?;
            } else if let Some(required) = response["data"].get_mut("requiredAttachmentKeys") {
                transfer
                    .attachments
                    .stage_required(&plan.attachment_request, required.take())?;
            } else {
                break response;
            }
        };
        if response["ok"] != true {
            return Ok(json!({
                "error": response["error"].as_str().unwrap_or("同步失败"),
                "rebuildSuggested": response["rebuildSuggested"] == true,
            }));
        }
        let mut result = response["data"].take();
        let received = transfer
            .attachments
            .receive(&plan.attachment_request, &mut result["notes"])?;
        let (mut result, image) = {
            let mut workspace = lock()?;
            let result = apply(
                &mut workspace,
                &transfer,
                &plan,
                result,
                received,
                &password,
            )?;
            let image = workspace
                .store
                .as_ref()
                .ok_or("请先解锁工作区")?
                .image
                .clone();
            (result, image)
        };
        if transfer.attachments.has_cleanup() {
            let cleared = transfer
                .attachments
                .cleanup(&plan.attachment_request, &password)
                && lock().is_ok_and(|mut workspace| {
                    let account = format!("{}.attachments.pending", transfer.account);
                    workspace.store.as_mut().is_some_and(|store| {
                        store.image == image
                            && store
                                .replace_account(&account, &Vec::<String>::new())
                                .is_ok()
                    })
                });
            result["attachmentCleanupPending"] = json!(!cleared);
        }
        Ok(result)
    })();
    let applied = result
        .as_ref()
        .is_ok_and(|result| result.get("projects").is_some());
    let refreshed = note_phase(&main, if applied { "refresh" } else { "resume" });
    if let Ok(result) = &mut result {
        if applied && !matches!(refreshed, Ok(true)) {
            result["error"] = json!("工作区已同步，主窗口未能完成便签刷新或保存冲突稿");
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn isolated_archive_commit_and_stale_result() {
        let root = std::env::temp_dir().join(format!("pocketssh-sync-{}", uuid::Uuid::new_v4()));
        let path = root.join("workspace.enc");
        let password = Zeroizing::new(uuid::Uuid::new_v4().to_string());
        let config = Config {
            endpoint: "https://example.invalid/bucket".into(),
            region: "auto".into(),
            access_key: uuid::Uuid::new_v4().to_string(),
            secret_key: uuid::Uuid::new_v4().to_string(),
            prefix: "PocketSSH".into(),
            bucket: String::new(),
        };
        let plan = ProviderSync::s3(&config, false).unwrap();
        create_archive(&path, &password).unwrap();
        let (mut workspace, _) = open(&path, &password).unwrap();
        let mut transfer = prepare(&workspace, &plan, &password).unwrap();
        let mut stale = prepare(&workspace, &plan, &password).unwrap();
        let id = uuid::Uuid::new_v4();
        let mut result = json!({
            "hosts": [], "postgres": [], "authenticators": [], "groups": ["Sync"],
            "notes": [{"id":id,"group":"Sync","title":"test","text":"example",
                       "modified":123.0,"revision":uuid::Uuid::new_v4()}],
            "workspaceBaseline": {"items": {}, "groups": ["Sync"]}
        });
        let received = transfer
            .attachments
            .receive(&plan.attachment_request, &mut result["notes"])
            .unwrap();
        let new_password = Zeroizing::new(uuid::Uuid::new_v4().to_string());
        #[cfg(target_os = "macos")]
        legacy::update_remembered(&root, &password, true).unwrap();
        let reply = apply(
            &mut workspace,
            &transfer,
            &plan,
            result.clone(),
            received,
            &new_password,
        )
        .unwrap();
        assert!(reply["projects"]["notes"].is_array());
        assert!(!reply.to_string().contains(&config.access_key));
        let image = read_image(&path).unwrap();
        let received = stale
            .attachments
            .receive(&plan.attachment_request, &mut result["notes"])
            .unwrap();
        assert!(apply(&mut workspace, &stale, &plan, result, received, &password).is_err());
        assert!(read_image(&path).unwrap() == image);
        assert!(open(&path, &password).is_err());
        #[cfg(target_os = "macos")]
        assert_eq!(*legacy::remembered(&root).unwrap(), *new_password);
        let (reopened, _) = open(&path, &new_password).unwrap();
        assert_eq!(reopened.notes.read(id).unwrap(), "example");
        let next = prepare(&reopened, &plan, &new_password).unwrap();
        assert!(next.request["workspaceBaseline"].is_object());
        fs::remove_dir_all(root).unwrap();
    }
}
