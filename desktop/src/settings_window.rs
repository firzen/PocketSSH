use serde::{Deserialize, Serialize};
use std::{
    fs,
    io::{self, Write},
    path::{Path, PathBuf},
    sync::Mutex,
};
use tauri::{AppHandle, Manager, WebviewUrl, WebviewWindow, WebviewWindowBuilder};

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct UiPreferences {
    font: String,
    language: String,
    terminal_size: u8,
    interface_size: i8,
    confirm_paste: bool,
}

impl Default for UiPreferences {
    fn default() -> Self {
        Self {
            font: "Source Code Pro".into(),
            language: "zh".into(),
            terminal_size: 14,
            interface_size: 0,
            confirm_paste: true,
        }
    }
}

impl UiPreferences {
    fn normalize(&mut self) {
        let defaults = Self::default();
        if !matches!(
            self.font.as_str(),
            "system" | "Menlo" | "Monaco" | "Source Code Pro"
        ) {
            self.font = defaults.font;
        }
        if !matches!(self.language.as_str(), "system" | "zh" | "en") {
            self.language = defaults.language;
        }
        self.terminal_size = self.terminal_size.clamp(8, 28);
        if !matches!(self.interface_size, -1 | 0 | 2) {
            self.interface_size = defaults.interface_size;
        }
    }
}

#[derive(Clone, Debug, Default, Deserialize, PartialEq, Serialize)]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct Appearance {
    light: bool,
    details: bool,
    compact: bool,
    categorized: bool,
}

#[derive(Clone, Debug, Default, Deserialize, PartialEq, Serialize)]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct SavedPreferences {
    #[serde(flatten)]
    appearance: Appearance,
    preferences: UiPreferences,
}

pub(crate) struct PreferenceStore {
    path: Option<PathBuf>,
    current: Mutex<SavedPreferences>,
}

impl PreferenceStore {
    pub(crate) fn load(app: &AppHandle) -> Self {
        let path = app
            .path()
            .app_data_dir()
            .ok()
            .map(|dir| dir.join("ui-preferences.json"));
        let current = path.as_deref().map(read_preferences).unwrap_or_default();
        Self {
            path,
            current: Mutex::new(current),
        }
    }

    #[cfg(any(target_os = "macos", target_os = "windows"))]
    pub(crate) fn restore_native_theme(&self, app: &AppHandle) -> Result<(), String> {
        let current = self.current.lock().map_err(|_| "无法访问界面偏好")?;
        apply_native_theme(app, current.appearance.light);
        Ok(())
    }

    fn update(
        &self,
        app: &AppHandle,
        source: &WebviewWindow,
        change: impl FnOnce(&mut SavedPreferences),
        script: String,
    ) -> Result<(), String> {
        let mut current = self.current.lock().map_err(|_| "无法访问界面偏好")?;
        let previous_light = current.appearance.light;
        let previous_language = current.preferences.language.clone();
        change(&mut current);
        let saved = self
            .path
            .as_deref()
            .is_some_and(|path| write_preferences(path, &current).is_ok());
        if previous_light != current.appearance.light {
            #[cfg(any(target_os = "macos", target_os = "windows"))]
            apply_native_theme(app, current.appearance.light);
            if let Some(about) = app.get_webview_window("about") {
                let theme = if current.appearance.light {
                    "light"
                } else {
                    "dark"
                };
                about
                    .eval(format!(
                        "document.documentElement.dataset.theme = '{theme}'"
                    ))
                    .map_err(|_| "无法更新关于窗口的外观")?;
            }
        }
        let target = if source.label() == "settings" {
            "main"
        } else {
            "settings"
        };
        if let Some(window) = app.get_webview_window(target) {
            window.eval(script).map_err(|_| "无法更新窗口的界面偏好")?;
        }
        if previous_language != current.preferences.language {
            if let Some(about) = app.get_webview_window("about") {
                let language = serde_json::to_string(&current.preferences.language)
                    .map_err(|_| "无法读取界面语言")?;
                about
                    .eval(format!(
                        "window.PocketSSHAboutLanguage = {language}; window.PocketSSHLocalizationPreview?.setLanguage({language})"
                    ))
                    .map_err(|_| "无法更新关于窗口的语言")?;
            }
        }
        if !saved {
            return Err("界面偏好已应用，但无法保存到磁盘".into());
        }
        Ok(())
    }
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
fn apply_native_theme(app: &AppHandle, light: bool) {
    let theme = if light {
        tauri::Theme::Light
    } else {
        tauri::Theme::Dark
    };
    app.set_theme(Some(theme));
    #[cfg(target_os = "windows")]
    for window in app.webview_windows().values() {
        let _ = window.set_theme(Some(theme));
    }
}

fn read_preferences(path: &Path) -> SavedPreferences {
    match fs::read(path) {
        Ok(bytes) => {
            let mut saved: SavedPreferences = serde_json::from_slice(&bytes).unwrap_or_default();
            saved.preferences.normalize();
            saved
        }
        Err(_) => SavedPreferences::default(),
    }
}

fn write_preferences(path: &Path, value: &SavedPreferences) -> io::Result<()> {
    let directory = path.parent().ok_or(io::ErrorKind::InvalidInput)?;
    fs::create_dir_all(directory)?;
    let bytes = serde_json::to_vec(value)?;
    let temporary = directory.join(format!(".ui-preferences-{}.tmp", uuid::Uuid::new_v4()));
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temporary)?;
    let written = file.write_all(&bytes).and_then(|()| file.sync_all());
    drop(file);
    let result = written.and_then(|()| fs::rename(&temporary, path));
    if result.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    result
}

#[tauri::command]
pub(crate) fn get_ui_preferences(
    store: tauri::State<'_, PreferenceStore>,
) -> Result<SavedPreferences, String> {
    store
        .current
        .lock()
        .map(|value| value.clone())
        .map_err(|_| "无法访问界面偏好".into())
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct SettingsState {
    #[serde(flatten, skip_deserializing)]
    saved: SavedPreferences,
    unlocked: bool,
    section: String,
    #[serde(skip_deserializing)]
    sync_fixture: bool,
    #[serde(skip_deserializing)]
    preview: bool,
}

impl Default for SettingsState {
    fn default() -> Self {
        Self {
            saved: SavedPreferences::default(),
            unlocked: false,
            section: "appearance".into(),
            sync_fixture: false,
            preview: false,
        }
    }
}

#[cfg(debug_assertions)]
impl SettingsState {
    pub(crate) fn preview(section: &str) -> Self {
        Self {
            section: section.into(),
            preview: true,
            sync_fixture: matches!(
                section,
                "sync" | "sync-rebuild" | "quit-sync" | "quit-sync-error"
            ),
            unlocked: matches!(
                section,
                "sync" | "sync-rebuild" | "quit-sync" | "quit-sync-error"
            ),
            ..Self::default()
        }
    }
}

#[tauri::command]
pub(crate) async fn show_settings(
    app: AppHandle,
    window: WebviewWindow,
    state: SettingsState,
) -> Result<(), String> {
    if window.label() != "main" {
        return Err("请从工作区打开设置".into());
    }
    open_settings(&app, state)
}

pub(crate) fn open_settings(app: &AppHandle, mut state: SettingsState) -> Result<(), String> {
    if let Some(settings) = app.get_webview_window("settings") {
        let section = serde_json::to_string(&state.section).map_err(|_| "无法读取设置分类")?;
        settings
            .eval(format!(
                "renderSyncAvailability({}); selectSettingsPanel({section})",
                state.unlocked
            ))
            .map_err(|_| "无法切换设置分类")?;
        settings
            .show()
            .and_then(|()| settings.set_focus())
            .map_err(|_| "无法打开设置")?;
        return Ok(());
    }
    if !state.preview {
        state.saved = get_ui_preferences(app.state())?;
    }
    let initial = serde_json::to_string(&state).map_err(|_| "无法读取设置")?;
    WebviewWindowBuilder::new(app, "settings", WebviewUrl::App("index.html".into()))
        .title("设置")
        .inner_size(682.0, 620.0)
        .resizable(false)
        .browser_accelerator_keys(false)
        .initialization_script(format!(
            "window.__pocketsshSettings = {initial}; window.PocketSSHAboutPreview = {};",
            crate::about::is_preview()
        ))
        .build()
        .map_err(|_| "无法创建设置窗口")?;
    Ok(())
}

#[derive(Clone, Copy, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) enum DisplayOption {
    Light,
    Details,
    Compact,
    Categorized,
}

#[tauri::command]
pub(crate) fn apply_display_option(
    app: AppHandle,
    window: WebviewWindow,
    option: DisplayOption,
    value: bool,
) -> Result<(), String> {
    if window.label() != "settings" && window.label() != "main" {
        return Err("界面偏好不可用".into());
    }
    let key = serde_json::to_string(&option).map_err(|_| "无法读取外观选项")?;
    app.state::<PreferenceStore>().update(
        &app,
        &window,
        |current| match option {
            DisplayOption::Light => current.appearance.light = value,
            DisplayOption::Details => current.appearance.details = value,
            DisplayOption::Compact => current.appearance.compact = value,
            DisplayOption::Categorized => current.appearance.categorized = value,
        },
        format!("renderDisplayOption({key},{value})"),
    )
}

#[tauri::command]
pub(crate) fn apply_ui_preferences(
    app: AppHandle,
    window: WebviewWindow,
    mut preferences: UiPreferences,
) -> Result<(), String> {
    if window.label() != "settings" {
        return Err("请从设置窗口修改偏好".into());
    }
    preferences.normalize();
    let value = serde_json::to_string(&preferences).map_err(|_| "无法读取界面偏好")?;
    app.state::<PreferenceStore>().update(
        &app,
        &window,
        |current| current.preferences = preferences,
        format!("applyUiPreferences({value})"),
    )
}

pub(crate) fn open_about(app: &AppHandle, light: bool) -> Result<(), String> {
    if let Some(window) = app.get_webview_window("about") {
        return window.set_focus().map_err(|_| "无法打开关于窗口".into());
    }
    let preferences = get_ui_preferences(app.state())?;
    let initial = serde_json::json!({
        "language": preferences.preferences.language,
        "preview": crate::about::is_preview(),
        "theme": if light { "light" } else { "dark" },
    });
    WebviewWindowBuilder::new(app, "about", WebviewUrl::App("about.html".into()))
        .title("关于 PocketSSH")
        .on_document_title_changed(|window, title| {
            if matches!(title.as_str(), "关于 PocketSSH" | "About PocketSSH") {
                let _ = window.set_title(&title);
            }
        })
        .inner_size(480.0, 470.0)
        .resizable(false)
        .browser_accelerator_keys(false)
        .initialization_script(format!("window.PocketSSHAbout = {initial};"))
        .build()
        .map_err(|_| "无法创建关于窗口")?;
    Ok(())
}

#[tauri::command]
pub(crate) async fn show_about(
    app: AppHandle,
    window: WebviewWindow,
    light: bool,
) -> Result<(), String> {
    if window.label() != "settings" && window.label() != "main" {
        return Err("关于窗口不可用".into());
    }
    open_about(&app, light)
}

#[tauri::command]
pub(crate) fn close_settings(window: WebviewWindow) -> Result<(), String> {
    if window.label() != "settings" {
        return Err("设置窗口不可用".into());
    }
    window.close().map_err(|_| "无法关闭设置窗口".into())
}

#[tauri::command]
pub(crate) fn startup_surface(app: AppHandle, window: WebviewWindow) -> &'static str {
    if window.label() != "main" {
        return "workspace";
    }
    if std::env::args_os().any(|arg| arg == "--workspace-preview") {
        return "workspace-preview";
    }
    #[cfg(debug_assertions)]
    if std::env::args_os().any(|arg| arg == "--editor-preview") {
        return "editor-preview";
    }
    #[cfg(debug_assertions)]
    if std::env::args_os().any(|arg| arg == "--chooser-preview") {
        return "chooser-preview";
    }
    #[cfg(debug_assertions)]
    if let Some(scenario) = std::env::args_os().find_map(|arg| match arg.to_str() {
        Some("--note-import-preview") => Some("note-import-preview"),
        Some("--note-export-preview") => Some("note-export-preview"),
        Some("--note-attachment-preview") => Some("note-attachment-preview"),
        Some("--mixed-preview") => Some("mixed-preview"),
        Some("--mixed-note-preview") => Some("mixed-note-preview"),
        Some("--mixed-sql-preview") => Some("mixed-sql-preview"),
        Some("--mixed-auth-preview") => Some("mixed-auth-preview"),
        Some("--mixed-auth-edit-preview") => Some("mixed-auth-edit-preview"),
        Some("--upload-conflict-preview") => Some("upload-conflict-preview"),
        Some("--auth-qr-preview") => Some("auth-qr-preview"),
        Some("--upload-preview") => Some("upload-preview"),
        Some("--ssh-key-preview") => Some("ssh-key-preview"),
        Some("--ssh-form-preview") => Some("ssh-form-preview"),
        _ => None,
    }) {
        return scenario;
    }
    #[cfg(debug_assertions)]
    if std::env::args_os().any(|arg| arg == "--startup-preview") {
        return "create-preview";
    }
    crate::vault::startup_surface(&app)
}

#[tauri::command]
pub(crate) fn quit_startup(app: AppHandle, window: WebviewWindow) {
    if window.label() == "main" {
        app.exit(0);
    }
}

#[tauri::command]
pub(crate) fn interface_preview_ready(window: WebviewWindow, surface: String) {
    #[cfg(debug_assertions)]
    if window.label() == "main"
        && matches!(
            surface.as_str(),
            "editor"
                | "chooser"
                | "startup"
                | "mixed"
                | "mixed-note"
                | "note-import"
                | "note-export"
                | "note-attachment"
                | "mixed-sql"
                | "mixed-auth"
                | "mixed-auth-edit"
                | "ssh-form"
                | "ssh-key"
                | "upload"
                | "upload-conflict"
                | "auth-qr"
                | "workspace"
        )
        && std::env::args_os().any(|arg| arg == format!("--{surface}-preview").as_str())
    {
        eprintln!("Interface preview ready: {surface}");
    }
    #[cfg(not(debug_assertions))]
    let _ = (window, surface);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preference_file_survives_process_restart() {
        const TEST: &str = "settings_window::tests::preference_file_survives_process_restart";
        const FILE_ENV: &str = "POCKETSSH_TEST_PREFERENCE_FILE";
        let mut expected = SavedPreferences::default();
        expected.appearance.light = true;
        expected.appearance.details = true;
        expected.appearance.compact = true;
        expected.appearance.categorized = true;
        expected.preferences.language = "en".into();
        expected.preferences.font = "Menlo".into();
        expected.preferences.terminal_size = 22;
        expected.preferences.interface_size = 2;
        expected.preferences.confirm_paste = false;

        if let Some(path) = std::env::var_os(FILE_ENV) {
            assert_eq!(read_preferences(Path::new(&path)), expected);
            return;
        }

        let directory =
            std::env::temp_dir().join(format!("pocketssh-test-{}", uuid::Uuid::new_v4()));
        let path = directory.join("ui-preferences.json");
        assert_eq!(read_preferences(&path), SavedPreferences::default());
        fs::create_dir(&directory).unwrap();
        fs::write(&path, r#"{"details":true,"preferences":{"language":"en"}}"#).unwrap();
        let legacy = read_preferences(&path);
        assert!(legacy.appearance.details);
        assert_eq!(legacy.preferences.language, "en");
        assert_eq!(legacy.preferences.terminal_size, 14);
        assert!(legacy.preferences.confirm_paste);

        let mut reopened: SettingsState =
            serde_json::from_str(r#"{"unlocked":true,"section":"terminal"}"#).unwrap();
        reopened.saved = expected.clone();
        let initial = serde_json::to_value(&reopened).unwrap();
        assert_eq!(initial["preferences"]["language"], "en");
        assert_eq!(initial["categorized"], true);
        assert_eq!(initial["section"], "terminal");

        write_preferences(&path, &expected).unwrap();
        let child = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", TEST])
            .env(FILE_ENV, &path)
            .output()
            .unwrap();
        fs::write(&path, "{").unwrap();
        assert_eq!(read_preferences(&path), SavedPreferences::default());
        fs::remove_dir_all(directory).unwrap();
        assert!(
            child.status.success(),
            "{}",
            String::from_utf8_lossy(&child.stdout)
        );
        assert!(String::from_utf8_lossy(&child.stdout).contains("1 passed"));
    }
}
