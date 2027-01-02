use std::{fs, path::PathBuf, sync::Mutex};

use serde::Deserialize;
use serde_json::{json, Value};
use tauri::{Manager, WebviewWindow};
use tauri_plugin_dialog::DialogExt;

use crate::{call, TerminalState};

#[derive(Default)]
pub(crate) struct Picker(Mutex<()>);

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Action {
    Choose,
    Cancel,
}

fn state(terminal: &TerminalState, session: u64, serial: u64) -> Result<Value, String> {
    if terminal.main_hidden || !terminal.endpoints.contains_key(&session) {
        return Err("会话已关闭".into());
    }
    let frame = call(json!({"op":"frame","id":session,"revision":0}))?;
    if frame["ended"] == true || frame["status"] != "已连接" || frame["zmodem"]["serial"] != serial
    {
        return Err("ZMODEM 请求已失效".into());
    }
    Ok(frame["zmodem"].clone())
}

fn path_text(path: PathBuf, directory: bool) -> Result<String, String> {
    let valid = fs::symlink_metadata(&path).is_ok_and(|meta| {
        if directory {
            meta.is_dir()
        } else {
            meta.is_file()
        }
    });
    if !valid {
        return Err(if directory {
            "请选择普通目录"
        } else {
            "请选择普通文件"
        }
        .into());
    }
    path.into_os_string()
        .into_string()
        .map_err(|_| "路径不是 UTF-8".into())
}

fn cancel(session: u64, serial: u64) -> Result<(), String> {
    call(json!({"op":"zmodem","id":session,"serial":serial,"action":"cancel"}))?;
    Ok(())
}

fn choose(window: &WebviewWindow, session: u64, serial: u64) -> Result<(), String> {
    let picker = window.state::<Picker>();
    let _guard = picker
        .0
        .try_lock()
        .map_err(|_| "其他 ZMODEM 文件面板正在打开")?;
    let terminal = window.state::<Mutex<TerminalState>>();
    let (sending, title) = {
        let terminal = terminal.lock().map_err(|_| "会话状态不可用")?;
        let snapshot = state(&terminal, session, serial)?;
        if snapshot["phase"] != "choose" || terminal.zmodem_answered.get(&session) == Some(&serial)
        {
            return Err("ZMODEM 请求已失效".into());
        }
        let sending = match snapshot["direction"].as_str() {
            Some("send") => true,
            Some("receive") => false,
            _ => return Err("ZMODEM 方向无效".into()),
        };
        let (host, port) = &terminal.endpoints[&session];
        let action = if sending {
            "ZMODEM 上传：选择文件"
        } else {
            "ZMODEM 下载：选择目录"
        };
        (sending, format!("{action} · {host}:{port} · #{session}"))
    };
    let panel = window
        .dialog()
        .file()
        .set_title(title)
        .set_can_create_directories(!sending);
    #[cfg(not(target_os = "macos"))]
    let panel = panel.set_parent(window);
    let selection = if sending {
        panel.blocking_pick_files().map(|paths| {
            paths
                .into_iter()
                .map(|path| path_text(path.into_path().map_err(|_| "无法访问所选文件")?, false))
                .collect::<Result<Vec<_>, String>>()
                .map(|files| json!({"files":files}))
        })
    } else {
        panel.blocking_pick_folder().map(|path| {
            path_text(path.into_path().map_err(|_| "无法访问所选目录")?, true)
                .map(|directory| json!({"directory":directory}))
        })
    };
    let mut terminal = terminal.lock().map_err(|_| "会话状态不可用")?;
    if state(&terminal, session, serial)?["phase"] != "choose"
        || terminal.zmodem_answered.get(&session) == Some(&serial)
    {
        return Err("ZMODEM 请求已失效".into());
    }
    match selection {
        None => {
            cancel(session, serial)?;
            terminal.zmodem_answered.insert(session, serial);
            Ok(())
        }
        Some(Err(error)) => {
            cancel(session, serial)?;
            terminal.zmodem_answered.insert(session, serial);
            Err(error)
        }
        Some(Ok(mut request)) => {
            request["op"] = json!("zmodem");
            request["id"] = json!(session);
            request["serial"] = json!(serial);
            request["action"] = json!("start");
            call(request)?;
            terminal.zmodem_answered.insert(session, serial);
            Ok(())
        }
    }
}

#[tauri::command]
pub(crate) async fn terminal_zmodem(
    window: WebviewWindow,
    session: u64,
    serial: u64,
    action: Action,
) -> Result<(), String> {
    if window.label() != "main" || serial == 0 {
        return Err("ZMODEM 请求无效".into());
    }
    tauri::async_runtime::spawn_blocking(move || match action {
        Action::Choose => choose(&window, session, serial),
        Action::Cancel => {
            let terminal = window.state::<Mutex<TerminalState>>();
            let mut terminal = terminal.lock().map_err(|_| "会话状态不可用")?;
            let snapshot = state(&terminal, session, serial)?;
            match snapshot["phase"].as_str() {
                Some("choose" | "active") => {
                    cancel(session, serial)?;
                    terminal.zmodem_answered.insert(session, serial);
                    Ok(())
                }
                Some("cancelling") => Ok(()),
                _ => Err("ZMODEM 请求已失效".into()),
            }
        }
    })
    .await
    .map_err(|_| "无法完成 ZMODEM 操作")?
}
