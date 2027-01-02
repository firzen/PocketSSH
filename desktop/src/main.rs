#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod about;
mod database;
mod note_panels;
mod notes;
mod settings_window;
mod upload;
mod vault;
#[cfg(target_os = "macos")]
mod macos_symbols;
#[cfg(target_os = "macos")]
mod macos_termination;
#[cfg(target_os = "macos")]
mod window_state;
mod zmodem;

use serde_json::{json, Value};
use std::collections::HashMap;
use std::ffi::{CStr, CString};
use std::sync::Mutex;
use zeroize::{Zeroize, Zeroizing};

type Endpoint = (String, u16);

#[derive(Default)]
struct TerminalState {
    main_hidden: bool,
    endpoints: HashMap<u64, Endpoint>,
    zmodem_answered: HashMap<u64, u64>,
    archived_fingerprints: HashMap<String, String>,
    session_fingerprints: HashMap<Endpoint, String>,
}

impl TerminalState {
    fn fingerprint(&self, endpoint: &Endpoint) -> Option<&str> {
        self.archived_fingerprints
            .get(&format!("{}:{}", endpoint.0, endpoint.1))
            .or_else(|| self.session_fingerprints.get(endpoint))
            .map(String::as_str)
    }
}

fn call(payload: Value) -> Result<Value, String> {
    let mut reply = call_envelope(payload)?;
    if reply["ok"] == true {
        Ok(reply["data"].take())
    } else {
        Err(reply["error"].as_str().unwrap_or("核心操作失败").into())
    }
}

fn call_envelope(mut payload: Value) -> Result<Value, String> {
    let encoded = payload.to_string();
    for path in [
        "/password",
        "/access_token",
        "/config/accessKey",
        "/config/secretKey",
        "/item/secret",
        "/item/password",
        "/ssh/password",
        "/ssh/pem",
        "/ssh/passphrase",
        "/uri",
        "/bytes",
        "/connection/password",
        "/connection/pem",
        "/connection/passphrase",
    ] {
        if let Some(Value::String(secret)) = payload.pointer_mut(path) {
            secret.zeroize();
        }
    }
    let request = Zeroizing::new(
        CString::new(encoded)
            .map_err(|_| "请求无效")?
            .into_bytes_with_nul(),
    );
    // The shared core owns its response; release it even if decoding fails.
    let response = unsafe { pocketssh_core::pocketssh_call(request.as_ptr().cast()) };
    if response.is_null() {
        return Err("核心未返回响应".into());
    }
    let parsed: Result<Value, _> =
        serde_json::from_slice(unsafe { CStr::from_ptr(response) }.to_bytes());
    unsafe { pocketssh_core::pocketssh_free(response) };
    parsed.map_err(|_| "核心响应无效".into())
}

#[tauri::command]
async fn connect(
    address: String,
    port: u16,
    username: String,
    credential: vault::Credentials,
    state: tauri::State<'_, Mutex<TerminalState>>,
) -> Result<Value, String> {
    start_session(&state, address, port, username, credential)
}

fn start_session(
    state: &Mutex<TerminalState>,
    address: String,
    port: u16,
    username: String,
    credentials: vault::Credentials,
) -> Result<Value, String> {
    let mut state = state.lock().map_err(|_| "会话状态不可用")?;
    if state.main_hidden {
        return Err("主窗口已关闭".into());
    }
    let endpoint = (address, port);
    let trusted = state.fingerprint(&endpoint).unwrap_or("");
    let result = call(json!({"op":"connect","connection":{
        "address":endpoint.0,"port":endpoint.1,"user":username,"password":credentials.password,"pem":credentials.pem,"passphrase":credentials.passphrase,"trusted":trusted
    }}))?;
    let id = result["id"].as_u64().ok_or("无法创建会话")?;
    state.endpoints.insert(id, endpoint);
    Ok(result)
}

#[tauri::command]
async fn terminal(
    window: tauri::WebviewWindow,
    op: String,
    id: u64,
    fields: Value,
    upload: tauri::State<'_, upload::Service>,
    state: tauri::State<'_, Mutex<TerminalState>>,
) -> Result<Value, String> {
    let request = match op.as_str() {
        "frame" => json!({"op":op,"id":id,"revision":fields["revision"]}),
        "input" => {
            json!({"op":op,"id":id,"text":fields["text"],"key":fields["key"],"paste":fields["paste"]})
        }
        "resize" => json!({"op":op,"id":id,"rows":fields["rows"],"cols":fields["cols"]}),
        "trust" => {
            if window.label() != "main" {
                return Err("只能在主窗口验证 SSH 主机指纹".into());
            }
            let mut state = state.lock().map_err(|_| "会话状态不可用")?;
            let endpoint = state.endpoints.get(&id).cloned().ok_or("会话不存在")?;
            if fields["accept"] != true {
                return call(json!({"op":"trust","id":id,"accept":false}));
            }
            let frame = call(json!({"op":"frame","id":id,"revision":0}))?;
            let fingerprint = frame["fingerprint"].as_str().ok_or("未收到主机指纹")?;
            if frame["needsTrust"] != true || fields["fingerprint"].as_str() != Some(fingerprint) {
                return Err("主机指纹确认已失效".into());
            }
            if state
                .fingerprint(&endpoint)
                .is_some_and(|known| known != fingerprint)
            {
                call(json!({"op":"trust","id":id,"accept":false}))?;
                return Err("主机指纹已变化，连接已阻止".into());
            }
            let reply = call(json!({"op":"trust","id":id,"accept":true}))?;
            state
                .session_fingerprints
                .insert(endpoint, fingerprint.into());
            return Ok(reply);
        }
        "history" => json!({"op":op,"id":id}),
        "scroll" => json!({"op":op,"id":id,"lines":fields["lines"]}),
        "close" => {
            let mut state = state.lock().map_err(|_| "会话状态不可用")?;
            let result = call(json!({"op":"close","id":id}))?;
            state.endpoints.remove(&id);
            state.zmodem_answered.remove(&id);
            upload.discard_session(id);
            return Ok(result);
        }
        _ => return Err("不支持的终端操作".into()),
    };
    call(request)
}

#[tauri::command]
fn hide_main_after_notes(
    window: tauri::WebviewWindow,
    database: tauri::State<'_, database::Service>,
    upload: tauri::State<'_, upload::Service>,
    state: tauri::State<'_, Mutex<TerminalState>>,
) -> Result<(), String> {
    if window.label() != "main" {
        return Err("只能关闭主窗口".into());
    }
    let mut state = state.lock().map_err(|_| "会话状态不可用")?;
    window.hide().map_err(|_| "无法关闭主窗口")?;
    state.main_hidden = true;
    state.zmodem_answered.clear();
    database.suspend();
    for (id, _) in state.endpoints.drain() {
        upload.discard_session(id);
        let _ = call(json!({"op":"close","id":id}));
    }
    Ok(())
}

#[cfg(target_os = "macos")]
fn macos_menu(app: &tauri::AppHandle) -> tauri::Result<tauri::menu::Menu<tauri::Wry>> {
    use tauri::menu::{Menu, MenuItem, MenuItemKind};
    let menu = Menu::default(app)?;
    if let Some(MenuItemKind::Submenu(application)) = menu.items()?.first() {
        application.remove_at(0)?;
        let about =
            MenuItem::with_id(app, "pocketssh-about", "关于 PocketSSH", true, None::<&str>)?;
        let settings = MenuItem::with_id(app, "pocketssh-settings", "设置…", true, Some("Cmd+,"))?;
        application.insert_items(&[&about, &settings], 0)?;
        // Tauri's default macOS app menu ends with AppKit's terminate action.
        let quit_position = application.items()?.len() - 1;
        let quit = MenuItem::with_id(app, "pocketssh-quit", "退出 PocketSSH", true, Some("Cmd+Q"))?;
        application.remove_at(quit_position)?;
        application.insert(&quit, quit_position)?;
    }
    Ok(menu)
}

#[tauri::command]
fn finish_workspace_exit(window: tauri::WebviewWindow, proceed: bool) -> Result<(), String> {
    use tauri::Manager;

    if window.label() != "main" {
        return Err("只能从主窗口退出".into());
    }
    if !proceed {
        vault::onedrive::cancel_workspace_exit();
    }
    #[cfg(target_os = "macos")]
    if macos_termination::complete(proceed) {
        return Ok(());
    }
    if proceed {
        window.app_handle().exit(0);
    }
    Ok(())
}

#[tauri::command]
async fn confirm_native_sync_exit(
    window: tauri::WebviewWindow,
    reason: String,
    english: bool,
) -> Result<bool, String> {
    if window.label() != "main" {
        return Err("只能从主窗口退出".into());
    }
    #[cfg(target_os = "macos")]
    return tauri::async_runtime::spawn_blocking(move || {
        macos_termination::confirm_sync_exit(reason, english)
    })
    .await
    .map_err(|_| "退出确认中断".to_owned())?;
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (reason, english);
        Err("当前平台无法显示 macOS 退出确认".into())
    }
}

fn main() {
    let builder = tauri::Builder::default().plugin(tauri_plugin_dialog::init());
    #[cfg(target_os = "macos")]
    let builder = builder.menu(macos_menu).on_menu_event(|app, event| {
        use tauri::Manager;
        let operation = match event.id().as_ref() {
            "pocketssh-settings" => "openSettings()",
            "pocketssh-quit" => "window.flushNotesBeforeExit?.()",
            "pocketssh-about" => "document.getElementById('open-about-window').click()",
            _ => return,
        };
        if let Some(main) = app.get_webview_window("main") {
            let _ = main.eval(operation);
        }
    });
    let app = builder
        .on_window_event(|window, event| {
            if window.label() == "main" {
                if let tauri::WindowEvent::DragDrop(tauri::DragDropEvent::Drop {
                    paths,
                    position,
                }) = event
                {
                    use tauri::Manager;
                    if let Some(main) = window.app_handle().get_webview_window("main") {
                        upload::native_drop(&main, paths.clone(), position.x, position.y);
                    }
                }
                if matches!(event, tauri::WindowEvent::Destroyed) {
                    use tauri::Manager;
                    window.state::<database::Service>().suspend();
                }
                if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                    use tauri::Manager;
                    #[cfg(target_os = "macos")]
                    window_state::remember(window.app_handle());
                    if let Some(main) = window.app_handle().get_webview_window("main") {
                        let callback = if cfg!(target_os = "macos") {
                            "window.flushNotesBeforeExit?.(true)"
                        } else {
                            "window.flushNotesBeforeExit?.()"
                        };
                        if main.eval(callback).is_ok() {
                            api.prevent_close();
                        }
                    }
                }
            }
        })
        .setup(|app| {
            use tauri::Manager;
            let preferences = settings_window::PreferenceStore::load(app.handle());
            #[cfg(any(target_os = "macos", target_os = "windows"))]
            preferences.restore_native_theme(app.handle())?;
            app.manage(preferences);
            #[cfg(target_os = "macos")]
            if let Some(main) = app.get_webview_window("main") {
                window_state::install(&main);
                macos_termination::install(&main)?;
            }
            #[cfg(all(debug_assertions, target_os = "macos"))]
            if std::env::var_os("POCKETSSH_NOTE_FIXTURES").is_some()
                && std::env::args_os()
                    .any(|arg| arg == "--note-export-preview" || arg == "--note-attachment-preview")
            {
                app.set_theme(Some(tauri::Theme::Dark));
            }

            #[cfg(debug_assertions)]
            if let Some(section) = std::env::args_os().find_map(|arg| match arg.to_str() {
                Some("--settings-preview") => Some("appearance"),
                Some("--settings-about-preview") => Some("about"),
                Some("--settings-sync-preview") => Some("sync"),
                Some("--settings-sync-rebuild-preview") => Some("sync-rebuild"),
                Some("--settings-quit-sync-preview") => Some("quit-sync"),
                Some("--settings-quit-sync-error-preview") => Some("quit-sync-error"),
                _ => None,
            }) {
                let app = app.handle().clone();
                tauri::async_runtime::spawn(async move {
                    if settings_window::open_settings(
                        &app,
                        settings_window::SettingsState::preview(section),
                    )
                    .is_err()
                    {
                        eprintln!("Could not open settings preview");
                    }
                });
            }
            #[cfg(debug_assertions)]
            if std::env::args_os().any(|arg| arg == "--about-preview") {
                use tauri::Manager;
                if let Some(main) = app.get_webview_window("main") {
                    let _ = main.hide();
                }
                let app = app.handle().clone();
                tauri::async_runtime::spawn(async move {
                    if settings_window::open_about(&app, false).is_err() {
                        eprintln!("Could not open About preview");
                    }
                });
            }
            #[cfg(not(debug_assertions))]
            let _ = app;
            Ok(())
        })
        .manage(database::Service::default())
        .manage(upload::Service::default())
        .manage(zmodem::Picker::default())
        .manage(Mutex::new(TerminalState::default()))
        .manage(Mutex::new(vault::Workspace::default()))
        .invoke_handler(tauri::generate_handler![
            connect,
            terminal,
            upload::sftp_upload,
            zmodem::terminal_zmodem,
            database::database,
            database::database_export_csv,
            vault::database_profiles::database_profiles,
            vault::sync::workspace_s3,
            vault::sync::workspace_s3_automatic,
            vault::sync::wait_for_workspace_sync,
            vault::sync::workspace_s3_auto_state,
            vault::sync::workspace_s3_saved_key,
            vault::sync::workspace_s3_copy_key,
            vault::onedrive::workspace_onedrive_status,
            vault::onedrive::workspace_onedrive_login,
            vault::onedrive::workspace_onedrive_cancel,
            vault::onedrive::workspace_onedrive_disconnect,
            vault::onedrive::workspace_onedrive_sync,
            vault::onedrive::workspace_onedrive_automatic,
            vault::sync::workspace_s3_settings,
            vault::sync::workspace_s3_remember_password,
            vault::sync::synced_projects,
            vault::sync::finish_sync_note_phase,
            notes::preserve_sync_draft,
            vault::vault_create,
            vault::vault_import,
            #[cfg(target_os = "macos")]
            vault::vault_auto_unlock,
            vault::vault_unlock,
            vault::authenticator::read_authenticator,
            vault::authenticator::read_authenticator_sidebar_codes,
            vault::authenticator::save_authenticator,
            vault::authenticator::import_authenticator_image,
            vault::authenticator::scan_authenticator_screen,
            vault::authenticator::import_authenticator_uri,
            vault::connect_saved,
            vault::save_host,
            vault::delete_host,
            vault::change_group,
            notes::read_note,
            note_panels::preview_note_panel,
            note_panels::read_note_image,
            note_panels::paste_note_image,
            notes::save_note,
            notes::duplicate_note,
            notes::change_note,
            settings_window::show_settings,
            settings_window::get_ui_preferences,
            settings_window::show_about,
            about::about_version,
            about::check_about_update,
            about::open_about_release,
            settings_window::apply_display_option,
            settings_window::apply_ui_preferences,
            #[cfg(target_os = "macos")]
            macos_symbols::workspace_macos_symbols,
            settings_window::close_settings,
            settings_window::startup_surface,
            settings_window::interface_preview_ready,
            hide_main_after_notes,
            settings_window::quit_startup,
            finish_workspace_exit,
            confirm_native_sync_exit
        ])
        .build(tauri::generate_context!())
        .expect("PocketSSH desktop initialization failed");
    app.run(|app, event| {
        if matches!(event, tauri::RunEvent::Exit) {
            use tauri::Manager;
            #[cfg(target_os = "macos")]
            window_state::remember(app);
            #[cfg(target_os = "windows")]
            vault::clear_clipboard_before_exit();
            app.state::<database::Service>().suspend();
        }
        #[cfg(target_os = "macos")]
        if let tauri::RunEvent::Reopen {
            has_visible_windows: false,
            ..
        } = event
        {
            use tauri::Manager;
            if let Some(main) = app.get_webview_window("main") {
                if main.show().is_ok() {
                    if let Ok(mut state) = app.state::<Mutex<TerminalState>>().lock() {
                        state.main_hidden = false;
                    }
                    app.state::<database::Service>().resume();
                    let _ = main.eval("window.resumeWorkspaceWindow?.()");
                    let _ = main.set_focus();
                }
            }
        }
        if let tauri::RunEvent::ExitRequested {
            code: None, api, ..
        } = event
        {
            use tauri::Manager;
            if let Some(main) = app.get_webview_window("main") {
                if main.eval("window.flushNotesBeforeExit?.()").is_ok() {
                    api.prevent_exit();
                }
            }
        }
    });
}
