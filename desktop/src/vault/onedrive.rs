use super::*;
use std::{
    io::{BufRead, BufReader},
    net::{Ipv4Addr, TcpListener},
    sync::atomic::{AtomicBool, Ordering},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use tauri::WebviewWindow;

const AUTH: &str = "onedrive-auth.v1";
const AUTO: &str = "onedrive-auto.v1";
const PROVIDER: &str = "sync-provider.v1";
const REDIRECT: &str = "http://localhost:51239/";
const OPERATION_BUSY: &str = "OneDrive 操作正在进行";
static OPERATION: tauri::async_runtime::Mutex<()> = tauri::async_runtime::Mutex::const_new(());
static MANUAL_SYNC: tauri::async_runtime::Mutex<()> = tauri::async_runtime::Mutex::const_new(());
static EXIT_PENDING: AtomicBool = AtomicBool::new(false);

pub(super) async fn wait_for_manual_sync(quitting: bool) {
    if quitting {
        // Close admission before draining the operation already holding the lock.
        EXIT_PENDING.store(true, Ordering::SeqCst);
    }
    let _sync = MANUAL_SYNC.lock().await;
}

pub(crate) fn cancel_workspace_exit() {
    EXIT_PENDING.store(false, Ordering::SeqCst);
}

fn permit_manual_sync() -> Result<(), &'static str> {
    if EXIT_PENDING.load(Ordering::SeqCst) {
        return Err("应用正在退出，请取消退出后重试");
    }
    Ok(())
}
static CANCEL: Mutex<Option<std::sync::Arc<AtomicBool>>> = Mutex::new(None);

// Taking the cancellation handle ends the cancellable phase. A cancellation
// that wins before this point prevents any write of the new credentials.
fn begin_login_commit(cancel: &mut Option<std::sync::Arc<AtomicBool>>) -> Result<(), String> {
    let flag = cancel.take().ok_or("OneDrive 登录已取消")?;
    if flag.load(Ordering::Acquire) {
        return Err("OneDrive 登录已取消".into());
    }
    Ok(())
}

#[derive(Deserialize, Serialize, Zeroize)]
#[zeroize(drop)]
struct Authorization {
    access_token: String,
    refresh_token: String,
    expires_at: u64,
    target: String,
}

fn saved(store: &UnlockedArchive) -> Result<Option<Authorization>, String> {
    let value: Option<Value> = decode_account(store.archive.entries.get(AUTH))?;
    value
        .filter(|value| value.as_object().is_some_and(|object| !object.is_empty()))
        .map(|value| {
            serde_json::from_value(value).map_err(|_| "OneDrive 授权无效，请重新登录".into())
        })
        .transpose()
}

fn permit(window: &WebviewWindow) -> Result<(), String> {
    if window.label() == "settings" {
        Ok(())
    } else {
        Err("请在设置中操作 OneDrive".into())
    }
}

fn field<'a>(value: &'a Value, key: &str) -> Result<&'a str, String> {
    value[key]
        .as_str()
        .filter(|text| !text.is_empty())
        .ok_or_else(|| "OneDrive 授权响应无效，请重新登录".into())
}

fn authorization(mut value: Value, target: String) -> Result<Authorization, String> {
    value["target"] = json!(target);
    let credentials: Authorization =
        serde_json::from_value(value).map_err(|_| "OneDrive 未返回完整授权，请重新登录")?;
    if credentials.access_token.is_empty()
        || credentials.refresh_token.is_empty()
        || credentials.target.is_empty()
    {
        return Err("OneDrive 未返回完整授权，请重新登录".into());
    }
    Ok(credentials)
}

fn request_target(line: &str, state: &str) -> Option<String> {
    let path = line.strip_prefix("GET ")?.split_ascii_whitespace().next()?;
    let query = path.strip_prefix("/?")?;
    let callback = format!("{REDIRECT}?{query}");
    let url = reqwest::Url::parse(&callback).ok()?;
    let states: Vec<_> = url
        .query_pairs()
        .filter(|(key, _)| key == "state")
        .map(|(_, value)| value.into_owned())
        .collect();
    if states.len() != 1 || states[0] != state {
        return None;
    }
    Some(callback)
}

fn wait_for_callback(
    listener: &TcpListener,
    state: &str,
    cancelled: impl Fn() -> bool,
) -> Result<Zeroizing<String>, String> {
    let deadline = Instant::now() + Duration::from_secs(180);
    loop {
        if cancelled() {
            return Err("OneDrive 登录已取消".into());
        }
        if Instant::now() >= deadline {
            return Err("OneDrive 登录超时，请重试".into());
        }
        match listener.accept() {
            Ok((mut stream, _)) => {
                let _ = stream.set_read_timeout(Some(Duration::from_millis(300)));
                let _ = stream.set_write_timeout(Some(Duration::from_millis(300)));
                let mut line = Zeroizing::new(String::new());
                let callback = BufReader::new((&mut stream).take(8192))
                    .read_line(&mut line)
                    .ok()
                    .and_then(|_| request_target(&line, state));
                let (status, body) = if callback.is_some() {
                    ("200 OK", "Return to PocketSSH to finish signing in.")
                } else {
                    ("400 Bad Request", "Invalid OneDrive callback.")
                };
                let _ = write!(stream, "HTTP/1.1 {status}\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: {}\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n{body}", body.len());
                if let Some(callback) = callback {
                    return Ok(Zeroizing::new(callback));
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                std::thread::sleep(Duration::from_millis(50));
            }
            Err(_) => return Err("无法接收 OneDrive 登录回调".into()),
        }
    }
}

fn open_authorization(url: &str) -> Result<(), String> {
    let address = reqwest::Url::parse(url).map_err(|_| "OneDrive 登录地址无效")?;
    if address.scheme() != "https"
        || address.host_str() != Some("login.microsoftonline.com")
        || address.path() != "/consumers/oauth2/v2.0/authorize"
    {
        return Err("OneDrive 登录地址无效".into());
    }
    #[cfg(target_os = "macos")]
    let mut command = std::process::Command::new("/usr/bin/open");
    #[cfg(target_os = "windows")]
    let mut command = std::process::Command::new("explorer.exe");
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    let mut command = std::process::Command::new("xdg-open");
    let status = command
        .arg(url)
        .status()
        .map_err(|_| "无法打开 OneDrive 登录窗口")?;
    #[cfg(not(target_os = "windows"))]
    if !status.success() {
        return Err("无法打开 OneDrive 登录窗口".into());
    }
    #[cfg(target_os = "windows")]
    let _ = status;
    Ok(())
}

fn complete_login(
    flow: &Value,
    callback: &str,
    transport: impl Fn(Value) -> Result<Value, String>,
) -> Result<Authorization, String> {
    let credentials = transport(json!({
        "op":"onedrive_auth_exchange","platform":"windows","callback":callback,
        "state":field(flow,"state")?,"verifier":field(flow,"verifier")?
    }))?;
    field(&credentials, "refresh_token")?;
    let folder = transport(json!({
        "op":"onedrive_test","workspaceVersion":4,"access_token":field(&credentials,"access_token")?
    }))?;
    authorization(credentials, field(&folder, "target")?.into())
}

#[tauri::command]
pub(crate) fn workspace_onedrive_status(
    window: WebviewWindow,
    state: State<'_, Mutex<Workspace>>,
) -> Result<bool, String> {
    permit(&window)?;
    let workspace = state.lock().map_err(|_| "工作区暂不可用")?;
    let store = workspace.store.as_ref().ok_or("请先解锁工作区")?;
    Ok(saved(store)?.is_some())
}

#[tauri::command]
pub(crate) async fn workspace_onedrive_login(
    app: AppHandle,
    window: WebviewWindow,
) -> Result<(), String> {
    permit(&window)?;
    let operation = OPERATION.try_lock().map_err(|_| OPERATION_BUSY)?;
    let cancelled = std::sync::Arc::new(AtomicBool::new(false));
    *CANCEL.lock().map_err(|_| "登录状态不可用")? = Some(cancelled.clone());
    tauri::async_runtime::spawn_blocking(move || {
        let _operation = operation;
        struct LoginCleanup;
        impl Drop for LoginCleanup {
            fn drop(&mut self) {
                if let Ok(mut cancel) = CANCEL.lock() {
                    cancel.take();
                }
            }
        }
        let _cleanup = LoginCleanup;
        let state = app.state::<Mutex<Workspace>>();
        let image = {
            let workspace = state.lock().map_err(|_| "工作区暂不可用")?;
            workspace
                .store
                .as_ref()
                .ok_or("请先解锁工作区")?
                .image
                .clone()
        };
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 51239))
            .map_err(|_| "OneDrive 登录端口暂不可用，请重试")?;
        listener
            .set_nonblocking(true)
            .map_err(|_| "无法接收 OneDrive 登录回调")?;
        let flow = call(json!({"op":"onedrive_auth_begin","platform":"windows"}))?;
        open_authorization(field(&flow, "url")?)?;
        let is_cancelled =
            || cancelled.load(Ordering::Acquire) || app.get_webview_window("settings").is_none();
        let callback = wait_for_callback(&listener, field(&flow, "state")?, is_cancelled)?;
        drop(listener);
        let credentials = complete_login(&flow, &callback, call)?;
        let mut workspace = state.lock().map_err(|_| "工作区暂不可用")?;
        let store = workspace.store.as_mut().ok_or("请先解锁工作区")?;
        if store.image != image {
            return Err("本机资料在登录期间发生变化，请重试".into());
        }
        if app.get_webview_window("settings").is_none() {
            return Err("OneDrive 登录已取消".into());
        }
        {
            let mut cancel = CANCEL.lock().map_err(|_| "登录状态不可用")?;
            begin_login_commit(&mut cancel)?;
        }
        store.replace_account(AUTH, &credentials)?;
        drop(workspace);
        reload_scheduler(&app);
        Ok(())
    })
    .await
    .map_err(|_| "OneDrive 登录任务中断")?
}

#[tauri::command]
pub(crate) fn workspace_onedrive_cancel(window: WebviewWindow) -> Result<(), String> {
    permit(&window)?;
    let cancel = CANCEL.lock().map_err(|_| "登录状态不可用")?;
    let cancelled = cancel.as_ref().ok_or("OneDrive 登录已结束或正在保存授权")?;
    cancelled.store(true, Ordering::Release);
    Ok(())
}

#[tauri::command]
pub(crate) fn workspace_onedrive_disconnect(
    app: AppHandle,
    window: WebviewWindow,
    state: State<'_, Mutex<Workspace>>,
) -> Result<(), String> {
    permit(&window)?;
    let _operation = OPERATION.try_lock().map_err(|_| OPERATION_BUSY)?;
    let mut workspace = state.lock().map_err(|_| "工作区暂不可用")?;
    let store = workspace.store.as_mut().ok_or("请先解锁工作区")?;
    let mut updates = vec![(AUTH, STANDARD.encode("{}")), (AUTO, STANDARD.encode("{}"))];
    if store
        .archive
        .entries
        .get(PROVIDER)
        .is_some_and(|provider| provider == &STANDARD.encode("onedrive"))
    {
        updates.push((PROVIDER, STANDARD.encode("none")));
    }
    store.replace_entries(updates)?;
    drop(workspace);
    reload_scheduler(&app);
    Ok(())
}

fn reload_scheduler(app: &AppHandle) {
    if let Some(main) = app.get_webview_window("main") {
        let _ = main.eval("window.reloadS3Automatic?.()");
    }
}

fn current_access(app: &AppHandle) -> Result<Authorization, String> {
    let state = app.state::<Mutex<Workspace>>();
    let (credentials, image) = {
        let workspace = state.lock().map_err(|_| "工作区暂不可用")?;
        let store = workspace.store.as_ref().ok_or("请先解锁工作区")?;
        (
            saved(store)?.ok_or("请先登录 OneDrive")?,
            store.image.clone(),
        )
    };
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    if credentials.expires_at >= now.saturating_add(120) {
        return Ok(credentials);
    }
    let refresh =
        call(json!({"op":"onedrive_auth_refresh","refresh_token":credentials.refresh_token}))?;
    let refreshed = authorization(refresh, credentials.target.clone())?;
    let mut workspace = state.lock().map_err(|_| "工作区暂不可用")?;
    let store = workspace.store.as_mut().ok_or("请先解锁工作区")?;
    if store.image != image {
        return Err("本机资料在续期期间发生变化，请重试".into());
    }
    store.replace_account(AUTH, &refreshed)?;
    Ok(refreshed)
}

#[tauri::command]
pub(crate) async fn workspace_onedrive_sync(
    app: AppHandle,
    window: WebviewWindow,
    action: String,
    password: String,
) -> Result<Value, String> {
    permit(&window)?;
    let password = Zeroizing::new(password);
    if !matches!(action.as_str(), "test" | "sync" | "rebuild") {
        return Err("OneDrive 操作无效".into());
    }
    let _sync = if action == "test" {
        None
    } else {
        let sync = MANUAL_SYNC.try_lock().map_err(|_| OPERATION_BUSY)?;
        // Check admission with the lock held so quit can drain an admitted sync.
        permit_manual_sync()?;
        Some(sync)
    };
    let _operation = OPERATION.try_lock().map_err(|_| OPERATION_BUSY)?;
    let access_app = app.clone();
    let access = tauri::async_runtime::spawn_blocking(move || current_access(&access_app))
        .await
        .map_err(|_| "OneDrive 续期任务中断")??;
    if action == "test" {
        let request = json!({"op":"onedrive_test","workspaceVersion":4,"access_token":access.access_token,"target":access.target});
        return tauri::async_runtime::spawn_blocking(move || call(request))
            .await
            .map_err(|_| "OneDrive 连接测试中断")?;
    }
    let result = super::sync::run_provider_sync(
        app.clone(),
        plan(&access, action == "rebuild")?,
        password,
        false,
    )
    .await?;
    if result.get("projects").is_some() {
        reload_scheduler(&app);
    }
    Ok(result)
}

fn plan(access: &Authorization, rebuild: bool) -> Result<super::sync::ProviderSync, String> {
    let mut request =
        json!({"workspaceVersion":4,"access_token":access.access_token,"target":access.target});
    let mut attachment_request = request.clone();
    attachment_request["op"] = json!("onedrive_attachment");
    request["op"] = json!(if rebuild {
        "onedrive_rebuild"
    } else {
        "onedrive_sync"
    });
    request["confirmed"] = json!(rebuild);
    Ok(super::sync::ProviderSync {
        workspace_request: request,
        attachment_request,
        target: vec!["onedrive".into(), access.target.clone()],
        settings: vec![
            (PROVIDER.into(), STANDARD.encode("onedrive")),
            (AUTO.into(), encode_entry(&json!({"target":access.target}))?),
        ],
    })
}

pub(super) fn automatic_configured(store: &UnlockedArchive) -> Result<bool, String> {
    if store.archive.entries.get(PROVIDER) != Some(&STANDARD.encode("onedrive")) {
        return Ok(false);
    }
    let Some(auth) = saved(store)? else {
        return Ok(false);
    };
    let auto: Option<Value> = decode_account(store.archive.entries.get(AUTO))?;
    Ok(auto.as_ref().and_then(|value| value["target"].as_str()) == Some(&auth.target))
}

fn auto_enabled(app: &AppHandle) -> Result<bool, String> {
    let state = app.state::<Mutex<Workspace>>();
    let workspace = state.lock().map_err(|_| "工作区暂不可用")?;
    let Some(store) = workspace.store.as_ref() else {
        return Ok(false);
    };
    automatic_configured(store)
}

#[tauri::command]
pub(crate) async fn workspace_onedrive_automatic(
    app: AppHandle,
    wait_for_active: bool,
) -> Result<Value, String> {
    if !auto_enabled(&app)? {
        return Ok(json!({"skipped":true}));
    }
    let _operation = if wait_for_active {
        OPERATION.lock().await
    } else {
        match OPERATION.try_lock() {
            Ok(operation) => operation,
            Err(_) => return Ok(json!({"busy":true})),
        }
    };
    if !auto_enabled(&app)? {
        return Ok(json!({"skipped":true}));
    }
    let access_app = app.clone();
    let access = tauri::async_runtime::spawn_blocking(move || current_access(&access_app))
        .await
        .map_err(|_| "OneDrive 续期任务中断")??;
    if !auto_enabled(&app)? {
        return Ok(json!({"skipped":true}));
    }
    super::sync::run_provider_sync(
        app,
        plan(&access, false)?,
        Zeroizing::new(String::new()),
        wait_for_active,
    )
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quit_waits_for_manual_sync_before_the_workspace_transaction_starts() {
        use std::{
            future::Future,
            pin::pin,
            task::{Context, Waker},
        };

        let refreshing = MANUAL_SYNC.try_lock().unwrap();
        assert!(permit_manual_sync().is_ok());
        let mut wait = pin!(wait_for_manual_sync(true));
        let mut context = Context::from_waker(Waker::noop());
        assert!(wait.as_mut().poll(&mut context).is_pending());
        drop(refreshing);
        assert!(wait.as_mut().poll(&mut context).is_ready());
        assert!(permit_manual_sync().is_err());
        cancel_workspace_exit();
        assert!(permit_manual_sync().is_ok());
    }

    #[test]
    fn cancellation_closes_at_the_authorization_commit_boundary() {
        let cancelled = std::sync::Arc::new(AtomicBool::new(true));
        let mut pending = Some(cancelled);
        assert!(begin_login_commit(&mut pending).is_err());
        assert!(pending.is_none());

        let mut pending = Some(std::sync::Arc::new(AtomicBool::new(false)));
        assert!(begin_login_commit(&mut pending).is_ok());
        assert!(pending.is_none());
    }

    #[test]
    fn automatic_sync_requires_the_same_linked_folder() {
        let mut store = UnlockedArchive {
            path: PathBuf::new(),
            password: Zeroizing::new(String::new()),
            image: Vec::new(),
            archive: Archive {
                version: 1,
                entries: HashMap::from([
                    (PROVIDER.into(), STANDARD.encode("onedrive")),
                    (
                        AUTO.into(),
                        encode_entry(&json!({"target":"drive/old-folder"})).unwrap(),
                    ),
                    (
                        AUTH.into(),
                        encode_entry(&json!({
                            "access_token":"",
                            "refresh_token":"",
                            "expires_at":0,
                            "target":"drive/new-folder"
                        }))
                        .unwrap(),
                    ),
                ]),
            },
        };

        assert!(!automatic_configured(&store).unwrap());
        store.archive.entries.insert(
            AUTO.into(),
            encode_entry(&json!({"target":"drive/new-folder"})).unwrap(),
        );
        assert!(automatic_configured(&store).unwrap());
        store.archive.entries.remove(AUTH);
        assert!(!automatic_configured(&store).unwrap());
    }

    #[test]
    fn isolates_callback_and_microsoft_response_contract() {
        assert!(request_target("GET /?code=fixture&state=wrong HTTP/1.1", "expected").is_none());
        assert!(request_target("GET /?state=expected&state=wrong HTTP/1.1", "expected").is_none());
        let callback =
            request_target("GET /?code=fixture&state=expected HTTP/1.1", "expected").unwrap();
        let flow = json!({"state":"expected","verifier":"fixture-verifier"});
        let result = complete_login(&flow, &callback, |request| match request["op"].as_str() {
            Some("onedrive_auth_exchange") => {
                assert_eq!(request["callback"], callback);
                Ok(json!({"access_token":"mock-access","refresh_token":"mock-refresh","expires_at":1234}))
            }
            Some("onedrive_test") => {
                assert_eq!(request["access_token"], "mock-access");
                Ok(json!({"target":"mock-drive/mock-folder"}))
            }
            _ => panic!("unexpected operation"),
        }).unwrap();
        assert_eq!(result.target, "mock-drive/mock-folder");
        assert!(complete_login(&flow, &callback, |_| Err("cancelled".into())).is_err());
        assert!(complete_login(&flow, &callback, |_| Ok(
            json!({"access_token":"mock-access"})
        ))
        .is_err());
    }
}
