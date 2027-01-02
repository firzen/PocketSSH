use serde::{Deserialize, Serialize};
use std::time::Duration;
use tauri::{AppHandle, WebviewWindow};

const LATEST_API: &str = "https://api.github.com/repos/firzen/PocketSSH/releases/latest";
const RELEASE_PAGE: &str = "https://github.com/firzen/PocketSSH/releases/latest";

#[derive(Serialize)]
pub(crate) struct AboutVersion {
    version: String,
    build: Option<String>,
}

#[derive(Debug, PartialEq, Serialize)]
#[serde(tag = "status", content = "tag", rename_all = "snake_case")]
pub(crate) enum UpdateResult {
    Current,
    Available(String),
    Unpublished,
    Incomparable,
    Timeout,
    Failed,
}

#[derive(Deserialize)]
struct Release {
    tag_name: String,
    draft: bool,
    prerelease: bool,
}

pub(crate) fn is_preview() -> bool {
    cfg!(debug_assertions)
        && std::env::args_os()
            .any(|arg| arg == "--about-preview" || arg == "--settings-about-preview")
}

fn allow(window: &WebviewWindow) -> Result<(), String> {
    if matches!(window.label(), "main" | "settings" | "about") {
        return Ok(());
    }
    Err("关于窗口不可用".into())
}

fn valid_build(value: &str) -> Option<String> {
    let value = value.trim();
    numeric_version(value).filter(|_| !value.starts_with('v'))?;
    Some(value.to_owned())
}

fn build_number() -> Option<String> {
    #[cfg(target_os = "macos")]
    if let Some(build) = std::env::current_exe().ok().and_then(|exe| {
        let contents = exe.parent()?.parent()?;
        if contents.file_name()? != "Contents" || contents.parent()?.extension()? != "app" {
            return None;
        }
        let info = plist::Value::from_file(contents.join("Info.plist")).ok()?;
        valid_build(info.as_dictionary()?.get("CFBundleVersion")?.as_string()?)
    }) {
        return Some(build);
    }
    option_env!("POCKETSSH_BUILD_NUMBER").and_then(valid_build)
}

#[tauri::command]
pub(crate) fn about_version(app: AppHandle, window: WebviewWindow) -> Result<AboutVersion, String> {
    allow(&window)?;
    Ok(AboutVersion {
        version: app.package_info().version.to_string(),
        build: build_number(),
    })
}

fn numeric_version(value: &str) -> Option<Vec<u64>> {
    let mut parts = value
        .strip_prefix('v')
        .unwrap_or(value)
        .split('.')
        .map(|part| {
            if part.is_empty() || !part.bytes().all(|byte| byte.is_ascii_digit()) {
                return None;
            }
            part.parse::<u64>().ok()
        })
        .collect::<Option<Vec<_>>>()?;
    while parts.last() == Some(&0) {
        parts.pop();
    }
    Some(parts)
}

fn interpret(status: u16, body: impl std::io::Read, current: &str) -> UpdateResult {
    match status {
        404 => return UpdateResult::Unpublished,
        200 => {}
        _ => return UpdateResult::Failed,
    }
    let Ok(release) = serde_json::from_reader::<_, Release>(body) else {
        return UpdateResult::Failed;
    };
    if release.draft || release.prerelease {
        return UpdateResult::Incomparable;
    }
    match (numeric_version(&release.tag_name), numeric_version(current)) {
        (Some(latest), Some(current)) if latest > current => {
            UpdateResult::Available(release.tag_name)
        }
        (Some(_), Some(_)) => UpdateResult::Current,
        _ => UpdateResult::Incomparable,
    }
}

fn check(current: &str) -> Result<UpdateResult, reqwest::Error> {
    let response = reqwest::blocking::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(20))
        .build()?
        .get(LATEST_API)
        .header("Accept", "application/vnd.github+json")
        .header("User-Agent", "PocketSSH")
        .send()?;
    let status = response.status().as_u16();
    if status != 200 {
        return Ok(interpret(status, std::io::empty(), current));
    }
    let body = response.bytes()?;
    Ok(interpret(status, body.as_ref(), current))
}

#[tauri::command]
pub(crate) async fn check_about_update(
    app: AppHandle,
    window: WebviewWindow,
) -> Result<UpdateResult, String> {
    allow(&window)?;
    if is_preview() {
        return Ok(UpdateResult::Unpublished);
    }
    let current = app.package_info().version.to_string();
    Ok(
        tauri::async_runtime::spawn_blocking(move || match check(&current) {
            Ok(result) => result,
            Err(error) if error.is_timeout() => UpdateResult::Timeout,
            Err(_) => UpdateResult::Failed,
        })
        .await
        .unwrap_or(UpdateResult::Failed),
    )
}

#[tauri::command]
pub(crate) fn open_about_release(window: WebviewWindow) -> Result<(), String> {
    allow(&window)?;
    if is_preview() {
        return Ok(());
    }
    #[cfg(target_os = "macos")]
    let mut command = std::process::Command::new("/usr/bin/open");
    #[cfg(target_os = "windows")]
    let mut command = std::process::Command::new("explorer.exe");
    #[cfg(all(not(target_os = "macos"), not(target_os = "windows")))]
    let mut command = std::process::Command::new("xdg-open");
    command
        .arg(RELEASE_PAGE)
        .spawn()
        .map_err(|_| "无法打开发布页面。")?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn interprets_mock_github_responses() {
        let release = |tag: &str, draft, prerelease| {
            let body =
                serde_json::json!({"tag_name": tag, "draft": draft, "prerelease": prerelease});
            interpret(200, body.to_string().as_bytes(), "0.9.3")
        };
        assert_eq!(
            release("v0.10.0", false, false),
            UpdateResult::Available("v0.10.0".into())
        );
        assert_eq!(release("v0.9.3.0", false, false), UpdateResult::Current);
        assert_eq!(release("v0.9.2", false, false), UpdateResult::Current);
        assert_eq!(release("v1.0.0", true, false), UpdateResult::Incomparable);
        assert_eq!(release("v1.0.0", false, true), UpdateResult::Incomparable);
        assert_eq!(
            release("v1.0.0-beta", false, false),
            UpdateResult::Incomparable
        );
        assert_eq!(
            interpret(404, std::io::empty(), "0.9.3"),
            UpdateResult::Unpublished
        );
        assert_eq!(
            interpret(200, std::io::empty(), "0.9.3"),
            UpdateResult::Failed
        );
        assert_eq!(
            interpret(302, std::io::empty(), "0.9.3"),
            UpdateResult::Failed
        );
    }
}
