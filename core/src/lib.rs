//! PocketSSH shared core. JSON is an in-memory FFI transport, never a log or config.
mod authenticator;
mod changes;
mod crypto;
#[cfg(feature = "database")]
mod database;
#[cfg(all(feature = "database", any(unix, windows)))]
mod database_tunnel;
mod onedrive;
mod single;
mod ssh;
pub use ssh::upload_open_file;
mod storage;
mod sync;
mod workspace;
mod zmodem;
use serde_json::{json, Value};
use std::ffi::{c_char, CStr, CString};
use zeroize::Zeroizing;

struct SensitiveJson(Value);
impl std::ops::Deref for SensitiveJson {
    type Target = Value;
    fn deref(&self) -> &Value {
        &self.0
    }
}
impl Drop for SensitiveJson {
    fn drop(&mut self) {
        fn clear(v: &mut Value) {
            match v {
                Value::String(s) => zeroize::Zeroize::zeroize(s),
                Value::Array(a) => a.iter_mut().for_each(clear),
                Value::Object(o) => o.values_mut().for_each(clear),
                _ => {}
            }
        }
        clear(&mut self.0);
    }
}
fn dispatch(request: &str) -> Result<Value, String> {
    let value = SensitiveJson(serde_json::from_str(request).map_err(|_| "请求格式无效")?);
    let op = value["op"].as_str().ok_or("缺少操作")?;
    let id = value["id"].as_u64().unwrap_or(0);
    let text = |key: &str| value[key].as_str().unwrap_or("");
    if value
        .get("workspaceVersion")
        .is_some_and(|v| v != 3 && v != 4)
    {
        return Err("工作区包含新版格式，请升级 PocketSSH 后再同步".into());
    }
    match op {
        "authenticator_export" => authenticator::export(&value["item"]),
        "authenticator_import" => authenticator::import(text("uri")),
        "authenticator_validate" => {
            authenticator::validate(&value["item"])?;
            Ok(json!({"valid":true}))
        }
        "authenticator_code" => authenticator::code(
            &value["item"],
            value["timestamp"]
                .as_u64()
                .unwrap_or_else(|| chrono::Utc::now().timestamp().max(0) as u64),
        ),
        #[cfg(feature = "database")]
        "pg_review" | "pg_prepare" | "pg_stage" | "pg_abort" | "pg_open" | "pg_query"
        | "pg_objects" | "pg_preview" | "pg_close" | "pg_cancel" => database::dispatch(op, &value),
        "workspace_deletion" => workspace::workspace_deletion(&value),
        "vault_encrypt" | "vault_decrypt" => {
            use base64::{engine::general_purpose::STANDARD, Engine};
            if text("password").chars().count() < 6 {
                return Err("请输入至少 6 个字符的统一加密密码".into());
            }
            let data = Zeroizing::new(
                STANDARD
                    .decode(text("bytes"))
                    .map_err(|_| "本机资料编码无效")?,
            );
            let bytes = if op == "vault_encrypt" {
                let encrypted = Zeroizing::new(crypto::encrypt(&data, text("password"))?);
                if encrypted.len() > crypto::MAX {
                    return Err("本机加密资料超过 32 MiB，未保存".into());
                }
                encrypted
            } else {
                crypto::decrypt(&data, text("password"))?
            };
            Ok(json!({"bytes": STANDARD.encode(&*bytes)}))
        }
        "connect" => ssh::start(
            serde_json::from_value(value["connection"].clone()).map_err(|_| "连接参数无效")?,
        ),
        "wait_changes" => {
            let after = value["after"].as_u64().unwrap_or(0);
            let generation = changes::wait(after, value["timeout_ms"].as_u64().unwrap_or(250));
            Ok(json!({"generation":generation,"changed":generation != after}))
        }
        "current_directory" => ssh::current_directory(id),
        "zmodem" => ssh::zmodem(id, &value),
        "sftp_list" => ssh::sftp_list(id, text("directory")),
        "download_file" => ssh::download_file(
            id,
            text("remote"),
            text("local"),
            value["overwrite"].as_bool().unwrap_or(false),
        ),
        "upload_check" => ssh::upload_check(id, text("directory"), text("name")),
        "upload_file" => ssh::upload_file(
            id,
            text("local"),
            text("directory"),
            value["overwrite"].as_bool().unwrap_or(false),
        ),
        "transfer_status" => ssh::transfer_status(id, value["cancel"].as_bool().unwrap_or(false)),
        "frame" => ssh::frame(id, value["revision"].as_u64().unwrap_or(0)),
        "trust" => ssh::trust(id, value["accept"].as_bool().unwrap_or(false)),
        "input" => ssh::send(
            id,
            text("text"),
            value["key"].as_bool().unwrap_or(false),
            value["paste"].as_bool().unwrap_or(false),
        ),
        "resize" => ssh::resize(
            id,
            value["rows"].as_u64().unwrap_or(24).clamp(2, 120) as u16,
            value["cols"].as_u64().unwrap_or(80).clamp(10, 300) as u16,
        ),
        "history" => ssh::history(id),
        "scroll" => ssh::scroll(id, value["lines"].as_i64().unwrap_or(0)),
        "close" => Ok(ssh::close(id)),
        "onedrive_auth_begin" => onedrive::begin(text("platform")),
        "onedrive_auth_exchange" => onedrive::exchange(
            text("platform"),
            text("callback"),
            text("state"),
            text("verifier"),
        ),
        "onedrive_auth_refresh" => onedrive::refresh(text("refresh_token")),
        "onedrive_attachment" | "onedrive_test" | "onedrive_sync" | "onedrive_rebuild" => {
            let mut store = onedrive::OneDrive::new(text("access_token"))?;
            let target = store.target.clone();
            if !text("target").is_empty() && text("target") != target {
                return Err("OneDrive 账号已变化，请重新登录并手动同步".into());
            }
            if op == "onedrive_attachment" {
                return workspace::transfer(&store, &value);
            }
            if value["workspaceVersion"] == 4 {
                let mut result = workspace::v4::dispatch(&store, &value)?;
                result["target"] = json!(target);
                return Ok(result);
            }
            if value["workspaceVersion"] == 3 {
                if op == "onedrive_test" {
                    return Ok(
                        json!({"target":target,"count":usize::from(workspace::Object::read(&store)?.is_some())}),
                    );
                }
                let mut result = workspace::sync(&store, &value)?;
                result["target"] = json!(target);
                return Ok(result);
            }
            if op == "onedrive_test" {
                use single::Store;
                return Ok(
                    json!({"target":target,"count":usize::from(store.read_current()?.is_some())}),
                );
            }
            let rebuild = op == "onedrive_rebuild";
            if rebuild && value["confirmed"].as_bool() != Some(true) {
                return Err("重建同步空间需要明确确认".into());
            }
            let hosts =
                serde_json::from_value(value["hosts"].clone()).map_err(|_| "主机资料无效")?;
            let mut result = single::synchronize_workspace(
                &mut store,
                text("password"),
                hosts,
                value
                    .get("baseline")
                    .filter(|v| !v.is_null())
                    .map(|v| serde_json::from_value(v.clone()))
                    .transpose()
                    .map_err(|_| "同步基准无效")?,
                rebuild,
                profile_list(&value, "postgres")?,
                profile_list(&value, "postgres_baseline")?,
            )?;
            result["target"] = json!(target);
            Ok(result)
        }
        "s3_attachment" | "s3_test" | "sync" | "sync_rebuild" => {
            let config: storage::S3Config =
                serde_json::from_value(value["config"].clone()).map_err(|_| "S3 配置无效")?;
            let mut s3 = storage::S3::new(config)?;
            if op == "s3_attachment" {
                return workspace::transfer(&s3, &value);
            }
            if value["workspaceVersion"] == 4 {
                let result = workspace::v4::dispatch(&s3, &value)?;

                return Ok(result);
            }
            if value["workspaceVersion"] == 3 {
                if op == "s3_test" {
                    return Ok(
                        json!({"count":usize::from(workspace::Object::read(&s3)?.is_some())}),
                    );
                }
                return workspace::sync(&s3, &value);
            }
            if op == "s3_test" {
                use single::Store;
                let count = usize::from(s3.read_current()?.is_some());
                Ok(json!({"count":count,"message":"连接成功；上传权限将在同步时验证"}))
            } else {
                let rebuild = op == "sync_rebuild";
                if rebuild && value["confirmed"].as_bool() != Some(true) {
                    return Err("重建同步空间需要明确确认".into());
                }
                let hosts =
                    serde_json::from_value(value["hosts"].clone()).map_err(|_| "主机资料无效")?;
                single::synchronize_workspace(
                    &mut s3,
                    text("password"),
                    hosts,
                    value
                        .get("baseline")
                        .filter(|v| !v.is_null())
                        .map(|v| serde_json::from_value(v.clone()))
                        .transpose()
                        .map_err(|_| "同步基准无效")?,
                    rebuild,
                    profile_list(&value, "postgres")?,
                    profile_list(&value, "postgres_baseline")?,
                )
            }
        }

        _ => Err("未知操作".into()),
    }
}
fn profile_list(request: &Value, key: &str) -> Result<Option<Vec<Value>>, String> {
    request
        .get(key)
        .map(|value| {
            value
                .as_array()
                .cloned()
                .ok_or_else(|| "数据库连接资料无效".into())
        })
        .transpose()
}
fn rebuild_suggested(error: &str) -> bool {
    matches!(
        error,
        "加密密码错误或资料已损坏"
            | "加密格式无效"
            | "盐无效"
            | "密文无效"
            | "远端版本摘要不匹配"
            | "远端资料格式无效"
            | "云端资料格式无效"
            | "远端版本链不完整"
            | "远端版本链无有效末端"
            | "同步空间索引损坏，普通同步已停止"
            | "同步空间索引无效"
    )
}
fn call(request: &str) -> String {
    let result = std::panic::catch_unwind(|| dispatch(request));
    match result {
        Ok(Ok(value)) => json!({"ok":true,"data":value}).to_string(),
        Ok(Err(error)) => {
            json!({"ok":false,"error":error,"rebuildSuggested":rebuild_suggested(&error)})
                .to_string()
        }
        Err(_) => json!({"ok":false,"error":"核心操作失败"}).to_string(),
    }
}
#[no_mangle]
pub extern "C" fn pocketssh_core_version() -> u32 {
    2
}
/// Caller owns returned CString and must pass it exactly once to pocketssh_free.
/// # Safety
/// input must point to a valid NUL terminated UTF-8 string for this call.
#[no_mangle]
pub unsafe extern "C" fn pocketssh_call(input: *const c_char) -> *mut c_char {
    if input.is_null() {
        return std::ptr::null_mut();
    }
    let raw = unsafe { CStr::from_ptr(input) };
    if raw.to_bytes().len() > 16 * 1024 * 1024 {
        return CString::new("{\"ok\":false,\"error\":\"请求过大\"}")
            .unwrap()
            .into_raw();
    }
    let request = Zeroizing::new(raw.to_string_lossy().into_owned());
    CString::new(call(&request)).unwrap_or_default().into_raw()
}
/// # Safety
/// pointer must be null or a live result of pocketssh_call, not already freed.
#[no_mangle]
pub unsafe extern "C" fn pocketssh_free(pointer: *mut c_char) {
    if !pointer.is_null() {
        let mut owned = unsafe { CString::from_raw(pointer) }.into_bytes_with_nul();
        zeroize::Zeroize::zeroize(&mut owned);
    }
}
#[no_mangle]
pub extern "system" fn Java_com_example_pocketssh_MainActivity_coreCall(
    mut env: jni::JNIEnv,
    _object: jni::objects::JObject,
    input: jni::objects::JString,
) -> jni::sys::jstring {
    let request: Zeroizing<String> = match env.get_string(&input) {
        Ok(s) => Zeroizing::new(s.into()),
        Err(_) => return std::ptr::null_mut(),
    };
    env.new_string(&*Zeroizing::new(call(&request)))
        .map(|s| s.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

#[cfg(test)]
mod error_tests {
    #[test]
    fn local_vault_rejects_envelopes_it_cannot_read_back() {
        use base64::{engine::general_purpose::STANDARD, Engine};
        let password = STANDARD.encode(rand::random::<[u8; 24]>());
        let request = serde_json::json!({"op":"vault_encrypt", "password":password,
            "bytes":STANDARD.encode(vec![0u8; 24 * 1024 * 1024])});
        assert!(super::dispatch(&request.to_string()).is_err());
    }
    #[test]
    fn only_incompatible_remote_data_suggests_rebuild() {
        for error in ["加密密码错误或资料已损坏", "远端版本摘要不匹配"] {
            assert!(super::rebuild_suggested(error));
        }
        for error in [
            "不支持的资料版本",
            "不支持的加密格式",
            "工作区包含新版格式，请升级 PocketSSH 后再同步",
            "S3 网络请求失败，请检查连接和地址",
            "S3 请求失败（HTTP 403），请检查地址、Region 和权限",
            "请自行输入至少 6 个字符的加密密码",
            "上传后读回校验失败",
        ] {
            assert!(!super::rebuild_suggested(error));
        }
    }
}
