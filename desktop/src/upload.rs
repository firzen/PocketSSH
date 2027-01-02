use std::{
    collections::HashMap,
    fs::{File, OpenOptions},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};

use serde::Deserialize;
use serde_json::{json, Value};
use tauri::{AppHandle, Manager, WebviewWindow};
use tauri_plugin_dialog::DialogExt;
use uuid::Uuid;

use crate::{call, TerminalState};

#[derive(Default)]
pub(crate) struct Service {
    batches: Mutex<HashMap<u64, Batch>>,
    dropped: Mutex<Option<NativeDrop>>,
}

struct NativeDrop {
    token: Uuid,
    paths: Vec<PathBuf>,
    expires: Instant,
}

struct SelectedFile {
    name: String,
    file: Option<File>,
    checked_target: Option<(String, bool)>,
}

struct Batch {
    token: Uuid,
    files: Vec<SelectedFile>,
    cancelled: Arc<AtomicBool>,
    busy: bool,
    released: bool,
}

impl Service {
    pub(crate) fn discard_session(&self, session: u64) {
        if let Ok(mut state) = self.batches.lock() {
            if let Some(batch) = state.remove(&session) {
                batch.cancelled.store(true, Ordering::Release);
            }
        }
    }
}

pub(crate) fn native_drop(webview: &WebviewWindow, paths: Vec<PathBuf>, x: f64, y: f64) {
    if webview.label() != "main" || paths.is_empty() {
        return;
    }
    // Wry forwards the AppKit drag location in window points.
    #[cfg(target_os = "macos")]
    let scale = 1.0;
    #[cfg(not(target_os = "macos"))]
    let Ok(scale) = webview.scale_factor() else {
        return;
    };
    let service = webview.state::<Service>();
    let token = Uuid::new_v4();
    if let Ok(mut dropped) = service.dropped.lock() {
        *dropped = Some(NativeDrop {
            token,
            paths,
            expires: Instant::now() + Duration::from_secs(5),
        });
        let _ = webview.eval(format!(
            "window.receiveNativeUploadDrop?.({})",
            json!({"token":token,"x":x / scale,"y":y / scale})
        ));
    };
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub(crate) enum Request {
    Directory,
    Select,
    Drop {
        drop_token: Uuid,
    },
    Check {
        token: Uuid,
        index: usize,
        directory: String,
    },
    Send {
        token: Uuid,
        index: usize,
        overwrite: bool,
    },
    Status {
        token: Uuid,
    },
    Cancel {
        token: Uuid,
    },
    Release {
        token: Uuid,
    },
}

fn connected(app: &AppHandle, session: u64) -> Result<(), String> {
    let state = app.state::<Mutex<TerminalState>>();
    let state = state.lock().map_err(|_| "会话状态不可用")?;
    if state.main_hidden || !state.endpoints.contains_key(&session) {
        return Err("会话已关闭".into());
    }
    let frame = call(json!({"op":"frame","id":session,"revision":0}))?;
    if frame["status"] != "已连接" || frame["ended"] == true {
        return Err("SSH 会话尚未连接".into());
    }
    Ok(())
}

fn open_selected(path: &Path) -> Result<SelectedFile, String> {
    let name = path
        .file_name()
        .and_then(|name| name.to_str())
        .ok_or("文件名无效")?;
    if !path.symlink_metadata().is_ok_and(|meta| meta.is_file()) {
        return Err("仅支持普通文件，请勿选择文件夹或符号链接。".into());
    }
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;
        options.custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    }
    let file = options.open(path).map_err(|_| "无法打开所选文件")?;
    if !file.metadata().is_ok_and(|meta| meta.is_file()) {
        return Err("仅支持普通文件".into());
    }
    Ok(SelectedFile {
        name: name.into(),
        file: Some(file),
        checked_target: None,
    })
}

fn execute(window: WebviewWindow, session: u64, request: Request) -> Result<Value, String> {
    let app = window.app_handle();
    let service = app.state::<Service>();
    let lock = || service.batches.lock().map_err(|_| "上传状态不可用");
    let token = match request {
        Request::Directory => {
            connected(app, session)?;
            return call(json!({"op":"current_directory","id":session}));
        }
        Request::Select | Request::Drop { .. } => {
            connected(app, session)?;
            let paths = if let Request::Drop { drop_token } = request {
                let mut dropped = service.dropped.lock().map_err(|_| "上传状态不可用")?;
                if !dropped
                    .as_ref()
                    .is_some_and(|drop| drop.token == drop_token && drop.expires > Instant::now())
                {
                    return Err("拖入的文件已失效".into());
                }
                dropped.take().ok_or("拖入的文件已失效")?.paths
            } else {
                let panel = window.dialog().file().set_can_create_directories(false);
                #[cfg(not(target_os = "macos"))]
                let panel = panel.set_parent(&window);
                let Some(paths) = panel.blocking_pick_files() else {
                    return Ok(Value::Null);
                };
                paths
                    .into_iter()
                    .map(|path| path.into_path().map_err(|_| "无法访问所选文件"))
                    .collect::<Result<Vec<_>, _>>()?
            };
            let files = paths
                .iter()
                .map(|path| open_selected(path))
                .collect::<Result<Vec<_>, _>>()?;
            // A close or disconnect while the native picker was open invalidates the result.
            let terminal = app.state::<Mutex<TerminalState>>();
            let terminal = terminal.lock().map_err(|_| "会话状态不可用")?;
            if terminal.main_hidden || !terminal.endpoints.contains_key(&session) {
                return Err("会话已关闭".into());
            }
            let mut state = lock()?;
            if state.get(&session).is_some_and(|batch| batch.busy) {
                return Err("已有文件正在上传".into());
            }
            let token = Uuid::new_v4();
            let result = json!({"token":token,"names":files.iter().map(|file| &file.name).collect::<Vec<_>>()});
            state.insert(
                session,
                Batch {
                    token,
                    files,
                    cancelled: Default::default(),
                    busy: false,
                    released: false,
                },
            );
            return Ok(result);
        }
        Request::Check { token, .. }
        | Request::Send { token, .. }
        | Request::Status { token }
        | Request::Cancel { token }
        | Request::Release { token } => token,
    };
    if matches!(request, Request::Check { .. } | Request::Send { .. }) {
        connected(app, session)?;
    }
    let mut state = lock()?;
    let batch = state
        .get_mut(&session)
        .filter(|batch| batch.token == token)
        .ok_or("所选文件已失效")?;
    match request {
        Request::Release { .. } if !batch.busy => {
            state.remove(&session);
            Ok(Value::Null)
        }
        Request::Release { .. } => {
            batch.released = true;
            batch.cancelled.store(true, Ordering::Release);
            Ok(Value::Null)
        }
        Request::Cancel { .. } => {
            batch.cancelled.store(true, Ordering::Release);
            Ok(Value::Null)
        }
        Request::Status { .. } => call(json!({"op":"transfer_status","id":session})),
        Request::Check {
            index, directory, ..
        } => {
            if batch.cancelled.load(Ordering::Acquire) || batch.busy {
                return Err("上传不可用".into());
            }
            let selection = batch
                .files
                .get_mut(index)
                .filter(|file| file.file.is_some())
                .ok_or("所选文件已失效")?;
            selection.checked_target = None;
            let name = selection.name.clone();
            drop(state);
            let check =
                call(json!({"op":"upload_check","id":session,"directory":directory,"name":name}))?;
            let directory = check["directory"].as_str().ok_or("无法确定远程目录")?;
            let exists = check["exists"].as_bool().ok_or("无法检查远程文件")?;
            let mut state = lock()?;
            let selection = state
                .get_mut(&session)
                .filter(|batch| {
                    batch.token == token && !batch.busy && !batch.cancelled.load(Ordering::Acquire)
                })
                .and_then(|batch| batch.files.get_mut(index))
                .filter(|file| file.file.is_some())
                .ok_or("所选文件已失效")?;
            selection.checked_target = Some((directory.into(), exists));
            Ok(check)
        }
        Request::Send {
            index, overwrite, ..
        } => {
            if batch.cancelled.load(Ordering::Acquire) || batch.busy {
                return Err("上传不可用".into());
            }
            let selection = batch.files.get_mut(index).ok_or("所选文件已失效")?;
            let (directory, exists) = selection.checked_target.take().ok_or("请先检查远程目录")?;
            if exists != overwrite {
                return Err("请先确认同名文件处理方式".into());
            }
            let file = selection.file.take().ok_or("所选文件已失效")?;
            let name = selection.name.clone();
            let cancelled = Arc::clone(&batch.cancelled);
            batch.busy = true;
            drop(state);
            let result = pocketssh_core::upload_open_file(
                session, file, &name, &directory, overwrite, &cancelled,
            );
            let mut state = lock()?;
            if let Some(batch) = state.get_mut(&session).filter(|batch| batch.token == token) {
                if batch.released {
                    state.remove(&session);
                } else {
                    batch.busy = false;
                }
            }
            result
        }
        _ => unreachable!("selection and directory are handled above"),
    }
}

#[tauri::command]
pub(crate) async fn sftp_upload(
    window: WebviewWindow,
    session: u64,
    request: Request,
) -> Result<Value, String> {
    if window.label() != "main" {
        return Err("上传仅在工作区可用".into());
    }
    tauri::async_runtime::spawn_blocking(move || execute(window, session, request))
        .await
        .map_err(|_| "无法完成上传操作")?
}
