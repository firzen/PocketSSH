//! PocketSSH shared core. JSON is an in-memory FFI transport, never a log or config.
mod crypto;
mod ssh;
mod storage;
mod sync;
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
    match op {
        "connect" => ssh::start(
            serde_json::from_value(value["connection"].clone()).map_err(|_| "连接参数无效")?,
        ),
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
        "scroll" => ssh::scroll(id, value["lines"].as_i64().unwrap_or(0)),
        "close" => Ok(ssh::close(id)),
        "s3_test" | "sync" | "sync_rebuild" => {
            let config: storage::S3Config =
                serde_json::from_value(value["config"].clone()).map_err(|_| "S3 配置无效")?;
            let mut s3 = storage::S3::new(config)?;
            if op != "sync_rebuild" {
                s3.select_current()?;
            }
            if op == "s3_test" {
                use storage::Objects;
                let count = s3.list()?.len();
                Ok(json!({"count":count,"message":"列举成功；上传权限将在同步时验证"}))
            } else {
                let hosts =
                    serde_json::from_value(value["hosts"].clone()).map_err(|_| "主机资料无效")?;
                if op == "sync_rebuild" {
                    if value["confirmed"].as_bool() != Some(true) {
                        return Err("重建同步空间需要明确确认".into());
                    }
                    return s3.rebuild(
                        text("password"),
                        hosts,
                        value["credentials"].as_bool().unwrap_or(false),
                    );
                }
                let folder = s3.folder.clone();
                let result = sync::synchronize(
                    &s3,
                    &folder,
                    text("password"),
                    hosts,
                    value["credentials"].as_bool().unwrap_or(false),
                )?;
                s3.select_current()?;
                if s3.folder != folder {
                    return Err("同步期间云端入口已被重建，请使用新密码重新同步".into());
                }
                Ok(result)
            }
        }
        _ => Err("未知操作".into()),
    }
}
fn rebuild_suggested(error: &str) -> bool {
    matches!(
        error,
        "加密密码错误或资料已损坏"
            | "加密格式无效"
            | "不支持的加密格式"
            | "盐无效"
            | "密文无效"
            | "远端版本摘要不匹配"
            | "远端资料格式无效"
            | "不支持的资料版本"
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
    fn only_incompatible_remote_data_suggests_rebuild() {
        for error in [
            "加密密码错误或资料已损坏",
            "不支持的资料版本",
            "远端版本摘要不匹配",
        ] {
            assert!(super::rebuild_suggested(error));
        }
        for error in [
            "S3 网络请求失败，请检查连接和地址",
            "S3 请求失败（HTTP 403），请检查地址、Region 和权限",
            "请自行输入至少 6 个字符的加密密码",
            "上传后读回校验失败",
        ] {
            assert!(!super::rebuild_suggested(error));
        }
    }
}
