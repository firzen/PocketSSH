use super::{modified_time, new_id, GroupedRecords, Workspace, AUTHENTICATOR_ACCOUNT};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::sync::Mutex;
use tauri::{AppHandle, Manager, State};
use zeroize::{Zeroize, Zeroizing};

#[derive(Deserialize, Serialize)]
pub(crate) struct Draft {
    id: Option<uuid::Uuid>,
    name: String,
    group: String,
    issuer: String,
    account: String,
    secret: String,
    algorithm: String,
    digits: u8,
    period: u64,
}

impl Drop for Draft {
    fn drop(&mut self) {
        self.secret.zeroize();
    }
}

struct Records(GroupedRecords);

impl Drop for Records {
    fn drop(&mut self) {
        for record in &mut self.0 {
            if let Some(Value::String(secret)) = record.get_mut("secret") {
                secret.zeroize();
            }
        }
    }
}

fn records(workspace: &Workspace) -> Result<Records, String> {
    workspace
        .store
        .as_ref()
        .ok_or("请先解锁工作区")?
        .grouped_records(AUTHENTICATOR_ACCOUNT)
        .map(Records)
}

fn metadata(item: &serde_json::Map<String, Value>) -> Option<Value> {
    let id = uuid::Uuid::parse_str(item.get("id")?.as_str()?).ok()?;
    let title = item.get("name")?.as_str()?;
    Some(json!({
        "id": id.to_string().to_uppercase(), "title": title, "kind": "auth", "persistent": true,
        "group": item.get("group").and_then(Value::as_str).unwrap_or("未分组"),
        "issuer": item.get("issuer"), "account": item.get("account"),
        "algorithm": item.get("algorithm"), "digits": item.get("digits"), "period": item.get("period"),
    }))
}

pub(super) fn list(workspace: &Workspace) -> Vec<Value> {
    records(workspace)
        .map(|records| records.0.iter().filter_map(metadata).collect())
        .unwrap_or_default()
}

fn find(records: &Records, id: uuid::Uuid) -> Result<usize, String> {
    records
        .0
        .iter()
        .position(|record| {
            record
                .get("id")
                .and_then(Value::as_str)
                .and_then(|value| uuid::Uuid::parse_str(value).ok())
                == Some(id)
        })
        .ok_or_else(|| "验证器项目已变化，请重试".into())
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Action {
    Code,
    Edit,
    Qr,
    Copy,
}

#[tauri::command]
pub(crate) fn read_authenticator_sidebar_codes(
    window: tauri::WebviewWindow,
    workspace: State<'_, Mutex<Workspace>>,
    ids: std::collections::HashSet<uuid::Uuid>,
) -> Result<Value, String> {
    if window.label() != "main" || !window.is_focused().unwrap_or(false) {
        return Err("验证器窗口未激活".into());
    }
    let workspace = workspace.lock().map_err(|_| "工作区状态不可用")?;
    let mut codes = serde_json::Map::new();
    for item in &records(&workspace)?.0 {
        let Some(id) = item
            .get("id")
            .and_then(Value::as_str)
            .and_then(|value| uuid::Uuid::parse_str(value).ok())
            .filter(|id| ids.contains(id))
        else {
            continue;
        };
        if let Ok(code) = crate::call(json!({"op":"authenticator_code","item":item})) {
            codes.insert(id.to_string().to_uppercase(), code);
        }
    }
    Ok(Value::Object(codes))
}

#[tauri::command]
pub(crate) fn read_authenticator(
    window: tauri::WebviewWindow,
    workspace: State<'_, Mutex<Workspace>>,
    id: uuid::Uuid,
    action: Action,
) -> Result<Value, String> {
    if window.label() != "main" {
        return Err("请从主窗口打开验证器".into());
    }
    if !matches!(action, Action::Edit) && !window.is_focused().unwrap_or(false) {
        return Err("验证器窗口未激活".into());
    }
    let workspace = workspace.lock().map_err(|_| "工作区状态不可用")?;
    let records = records(&workspace)?;
    let item = &records.0[find(&records, id)?];
    match action {
        Action::Code => crate::call(json!({"op":"authenticator_code","item":item})),
        Action::Edit => Ok(json!({"secret":item.get("secret")})),
        Action::Qr => export_qr(item),
        Action::Copy => {
            let result = crate::call(json!({"op":"authenticator_code","item":item}))?;
            #[cfg(any(target_os = "macos", target_os = "windows"))]
            {
                let mut result = result;
                let Value::String(code) = result["code"].take() else {
                    return Err("无法复制验证码".into());
                };
                let code = Zeroizing::new(code);
                #[cfg(target_os = "macos")]
                super::pasteboard::copy(window.app_handle(), &code, false)?;
                #[cfg(target_os = "windows")]
                super::pasteboard::copy(&window, &code)?;
                Ok(json!({}))
            }
            #[cfg(not(any(target_os = "macos", target_os = "windows")))]
            Ok(result)
        }
    }
}

fn export_qr(item: &serde_json::Map<String, Value>) -> Result<Value, String> {
    let mut exported = crate::call(json!({"op":"authenticator_export","item":item}))?;
    let Value::String(uri) = exported["uri"].take() else {
        return Err("无法生成验证器二维码".into());
    };
    let uri = Zeroizing::new(uri);
    let qr = qrcode::QrCode::new(uri.as_bytes()).map_err(|_| "无法生成验证器二维码")?;
    let modules: Vec<u8> = qr
        .to_colors()
        .into_iter()
        .map(|color| u8::from(color == qrcode::Color::Dark))
        .collect();
    Ok(json!({"width":qr.width(), "modules":modules}))
}

fn decode_qr(width: usize, height: usize, pixels: &[u8]) -> Result<Value, String> {
    let mut decoder = quircs::Quirc::default();
    let mut codes = decoder.identify(width, height, pixels);
    let single = "请选择只包含一个清晰验证器二维码的图片";
    let code = codes.next().ok_or(single)?.map_err(|_| single)?;
    if codes.next().is_some() {
        return Err(single.into());
    }
    let data = code.decode().map_err(|_| single)?;
    let payload = Zeroizing::new(data.payload);
    let uri = std::str::from_utf8(&payload).map_err(|_| single)?;
    crate::call(json!({"op":"authenticator_import","uri":uri}))
}

#[tauri::command]
pub(crate) async fn import_authenticator_image(
    window: tauri::WebviewWindow,
    workspace: State<'_, Mutex<Workspace>>,
    request: tauri::ipc::Request<'_>,
) -> Result<Value, String> {
    if window.label() != "main"
        || workspace
            .lock()
            .map_err(|_| "工作区状态不可用")?
            .store
            .is_none()
    {
        return Err("请先在主窗口解锁工作区".into());
    }
    let tauri::ipc::InvokeBody::Raw(bytes) = request.body() else {
        return Err("验证器图片格式无效".into());
    };
    if bytes.is_empty() || bytes.len() > 16 * 1024 * 1024 {
        return Err("请选择不超过 16 MB 的二维码图片".into());
    }
    let bytes = Zeroizing::new(bytes.clone());
    tauri::async_runtime::spawn_blocking(move || decode_image(&bytes))
        .await
        .map_err(|_| "无法读取验证器图片")?
}

#[tauri::command]
pub(crate) fn import_authenticator_uri(
    window: tauri::WebviewWindow,
    workspace: State<'_, Mutex<Workspace>>,
    uri: String,
) -> Result<Value, String> {
    let uri = Zeroizing::new(uri);
    if window.label() != "main"
        || workspace
            .lock()
            .map_err(|_| "工作区状态不可用")?
            .store
            .is_none()
    {
        return Err("请先在主窗口解锁工作区".into());
    }
    if uri.len() > 8192 {
        return Err("验证器链接过长".into());
    }
    crate::call(json!({"op":"authenticator_import","uri":uri.trim()}))
}

#[tauri::command]
pub(crate) async fn scan_authenticator_screen(
    window: tauri::WebviewWindow,
    workspace: State<'_, Mutex<Workspace>>,
) -> Result<Option<Value>, String> {
    if window.label() != "main"
        || workspace
            .lock()
            .map_err(|_| "工作区状态不可用")?
            .store
            .is_none()
    {
        return Err("请先在主窗口解锁工作区".into());
    }
    #[cfg(target_os = "macos")]
    {
        tauri::async_runtime::spawn_blocking(scan_macos_selection)
            .await
            .map_err(|_| "无法识别屏幕选区")?
    }
    #[cfg(not(target_os = "macos"))]
    Err("当前系统请使用图像文件识别二维码".into())
}

#[cfg(target_os = "macos")]
fn scan_macos_selection() -> Result<Option<Value>, String> {
    use std::{
        fs,
        io::Read,
        os::unix::fs::DirBuilderExt,
        path::PathBuf,
        process::{Command, Stdio},
    };

    static SCAN: Mutex<()> = Mutex::new(());
    let _scan = SCAN.try_lock().map_err(|_| "正在识别屏幕选区")?;

    struct CaptureDirectory(PathBuf);
    impl Drop for CaptureDirectory {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    let directory = std::env::temp_dir().join(format!("pocketssh-screen-{}", new_id()));
    fs::DirBuilder::new()
        .mode(0o700)
        .create(&directory)
        .map_err(|_| "无法创建屏幕选区临时目录")?;
    let directory = CaptureDirectory(directory);
    let image = directory.0.join("selection.png");
    let output = Command::new("/usr/sbin/screencapture")
        .args(["-i", "-s", "-x", "-t", "png"])
        .arg(&image)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .output()
        .map_err(|_| "屏幕选区识别失败，请检查屏幕录制权限或导入图片")?;
    if !output.status.success() && !output.stderr.is_empty() {
        return Err("屏幕选区识别失败，请检查屏幕录制权限或导入图片".into());
    }
    let file = match fs::File::open(image) {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err("无法读取屏幕选区".into()),
    };
    let mut bytes = Zeroizing::new(Vec::new());
    let limit = 16 * 1024 * 1024;
    file.take(limit as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| "无法读取屏幕选区")?;
    if bytes.len() > limit {
        return Err("请选择较小的屏幕选区".into());
    }
    decode_image(&bytes).map(Some)
}

fn decode_image(bytes: &[u8]) -> Result<Value, String> {
    let mut reader = image::ImageReader::new(std::io::Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|_| "验证器图片格式无效")?;
    let mut limits = image::Limits::default();
    limits.max_image_width = Some(4096);
    limits.max_image_height = Some(4096);
    limits.max_alloc = Some(96 * 1024 * 1024);
    reader.limits(limits);
    let image = reader
        .decode()
        .map_err(|_| "无法读取验证器图片")?
        .into_luma8();
    let (width, height) = image.dimensions();
    let pixels = Zeroizing::new(image.into_raw());
    decode_qr(width as usize, height as usize, &pixels)
}

#[tauri::command]
pub(crate) async fn save_authenticator(
    window: tauri::WebviewWindow,
    app: AppHandle,
    draft: Draft,
) -> Result<Value, String> {
    if window.label() != "main" {
        return Err("请从主窗口保存验证器".into());
    }
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<Mutex<Workspace>>();
        let mut workspace = state.lock().map_err(|_| "工作区状态不可用")?;
        save(&mut workspace, &draft)
    })
    .await
    .map_err(|_| "无法保存验证器")?
}

fn save(workspace: &mut Workspace, draft: &Draft) -> Result<Value, String> {
    let name = draft.name.trim();
    if name.is_empty() {
        return Err("请输入验证器名称".into());
    }
    let mut records = records(workspace)?;
    let index = draft.id.map(|id| find(&records, id)).transpose()?;
    let mut fields = json!({
        "id": draft.id.map(|id| id.to_string().to_uppercase()).unwrap_or_else(new_id),
        "name": name, "group": if draft.group.trim().is_empty() { "未分组" } else { draft.group.trim() },
        "issuer": draft.issuer.trim(), "account": draft.account.trim(), "secret": draft.secret.trim(),
        "algorithm": draft.algorithm, "digits": draft.digits, "period": draft.period,
        "modified": modified_time()?,
    });
    let validated = crate::call(json!({"op":"authenticator_validate","item":fields}));
    if validated.is_err() {
        if let Value::String(secret) = &mut fields["secret"] {
            secret.zeroize();
        }
        validated?;
    }
    let patch = fields.as_object_mut().ok_or("验证器资料无效")?;
    let target = if let Some(index) = index {
        &mut records.0[index]
    } else {
        records.0.push(Default::default());
        records.0.last_mut().ok_or("验证器资料无效")?
    };
    if let Some(Value::String(secret)) = target.get_mut("secret") {
        secret.zeroize();
    }
    target.extend(std::mem::take(patch));
    let result = metadata(target).ok_or("验证器资料无效")?;
    workspace.replace_account(AUTHENTICATOR_ACCOUNT, &records.0)?;
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vault::{create_archive, open};
    use std::fs;

    #[test]
    fn swift_account_round_trip_and_dynamic_codes() {
        let directory = std::env::temp_dir().join(format!("pocketssh-auth-{}", new_id()));
        let path = directory.join("workspace.tauri.enc");
        let password = zeroize::Zeroizing::new(new_id());
        create_archive(&path, &password).unwrap();
        let (mut workspace, _) = open(&path, &password).unwrap();
        let id = uuid::Uuid::new_v4();
        // Encode the public RFC 6238 SHA-1 reference fixture.
        let secret = [&b"GEZDGNBV"[..], b"GY3TQOJQ", b"GEZDGNBV", b"GY3TQOJQ"].concat();
        let secret = zeroize::Zeroizing::new(String::from_utf8(secret).unwrap());
        let fixture = Records(vec![json!({
            "id": id, "name": "Fixture", "group": "Test", "issuer": "PocketSSH",
            "account": "example.test", "secret": secret.as_str(), "algorithm": "SHA1",
            "digits": 8, "period": 30, "modified": 0.0
        })
        .as_object()
        .unwrap()
        .clone()]);
        workspace
            .replace_account(AUTHENTICATOR_ACCOUNT, &fixture.0)
            .unwrap();
        drop(workspace);

        let (mut workspace, _) = open(&path, &password).unwrap();
        let public = list(&workspace);
        assert_eq!(public[0]["title"], "Fixture");
        assert!(public[0].get("secret").is_none());
        let stored = records(&workspace).unwrap();
        let item = &stored.0[find(&stored, id).unwrap()];
        for (timestamp, expected) in [(59, "94287082"), (1_111_111_109, "07081804")] {
            let result =
                crate::call(json!({"op":"authenticator_code","item":item,"timestamp":timestamp}))
                    .unwrap();
            assert_eq!(result["code"], expected);
        }
        let mut qr = export_qr(item).unwrap();
        let width = qr["width"].as_u64().unwrap() as u32;
        let modules = qr["modules"].take();
        let modules = modules.as_array().unwrap();
        let scale = 4;
        let side = (width + 8) * scale;
        let image = image::GrayImage::from_fn(side, side, |x, y| {
            let x = x / scale;
            let y = y / scale;
            let dark = (4..width + 4).contains(&x)
                && (4..width + 4).contains(&y)
                && modules[((y - 4) * width + x - 4) as usize].as_u64() == Some(1);
            image::Luma([if dark { 0 } else { 255 }])
        });
        let mut png = std::io::Cursor::new(Vec::new());
        image.write_to(&mut png, image::ImageFormat::Png).unwrap();
        let mut imported = decode_image(png.get_ref()).unwrap();
        let Value::String(imported_secret) = imported["item"]["secret"].take() else {
            panic!("missing imported key");
        };
        let imported_secret = Zeroizing::new(imported_secret);
        assert!(imported_secret.as_str() == secret.as_str());
        assert_eq!(imported["item"]["account"], "example.test");
        assert_eq!(imported["item"]["digits"], 8);
        assert!(decode_image(b"invalid image").is_err());
        save(
            &mut workspace,
            &Draft {
                id: Some(id),
                name: "Renamed".into(),
                group: "Other".into(),
                issuer: "PocketSSH".into(),
                account: "example.test".into(),
                secret: secret.to_string(),
                algorithm: "SHA1".into(),
                digits: 8,
                period: 30,
            },
        )
        .unwrap();
        drop(workspace);

        let (workspace, _) = open(&path, &password).unwrap();
        let public = list(&workspace);
        assert_eq!(public.len(), 1);
        assert_eq!(public[0]["title"], "Renamed");
        assert_eq!(public[0]["group"], "Other");
        let stored = records(&workspace).unwrap();
        let item = &stored.0[find(&stored, id).unwrap()];
        let result =
            crate::call(json!({"op":"authenticator_code","item":item,"timestamp":59})).unwrap();
        assert_eq!(result["code"], "94287082");
        fs::remove_dir_all(directory).unwrap();
    }
}
