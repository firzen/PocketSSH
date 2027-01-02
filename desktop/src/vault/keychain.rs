use super::{decode_account, Archive, Host};
use base64::{engine::general_purpose::STANDARD, Engine};
use std::{collections::HashMap, ffi::c_void, ptr, slice};
use zeroize::Zeroizing;

#[link(name = "Security", kind = "framework")]
extern "C" {
    fn SecKeychainFindGenericPassword(
        keychain: *const c_void,
        service_length: u32,
        service: *const u8,
        account_length: u32,
        account: *const u8,
        length: *mut u32,
        data: *mut *mut c_void,
        item: *mut *mut c_void,
    ) -> i32;
    fn SecKeychainItemFreeContent(attributes: *mut c_void, data: *mut c_void) -> i32;
}

#[cfg(debug_assertions)]
#[link(name = "Security", kind = "framework")]
extern "C" {
    fn SecKeychainOpen(path: *const libc::c_char, keychain: *mut *const c_void) -> i32;
}
#[cfg(debug_assertions)]
#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFRelease(value: *const c_void);
}

struct SearchKeychain(*const c_void);

impl Drop for SearchKeychain {
    fn drop(&mut self) {
        #[cfg(debug_assertions)]
        if !self.0.is_null() {
            // The debug fixture owns the reference returned by SecKeychainOpen.
            unsafe { CFRelease(self.0) }
        }
    }
}

fn search_keychain() -> Result<SearchKeychain, String> {
    #[cfg(debug_assertions)]
    if let Some(path) = std::env::var_os("POCKETSSH_STARTUP_TEST_KEYCHAIN") {
        use std::os::unix::ffi::OsStrExt;
        let path = std::ffi::CString::new(path.as_bytes()).map_err(|_| "测试钥匙串路径无效")?;
        let mut keychain = ptr::null();
        if unsafe { SecKeychainOpen(path.as_ptr(), &mut keychain) } != 0 || keychain.is_null() {
            return Err("无法打开测试钥匙串".into());
        }
        return Ok(SearchKeychain(keychain));
    }
    Ok(SearchKeychain(ptr::null()))
}

fn read(
    keychain: &SearchKeychain,
    service: &str,
    account: &str,
) -> Result<Option<Zeroizing<Vec<u8>>>, String> {
    let mut length = 0;
    let mut data = ptr::null_mut();
    // Security returns an owned buffer on success. No keychain items are updated.
    let status = unsafe {
        SecKeychainFindGenericPassword(
            keychain.0,
            service.len() as u32,
            service.as_ptr(),
            account.len() as u32,
            account.as_ptr(),
            &mut length,
            &mut data,
            ptr::null_mut(),
        )
    };
    match status {
        -25300 => Ok(None), // errSecItemNotFound
        0 if !data.is_null() => {
            let bytes = unsafe { slice::from_raw_parts(data.cast::<u8>(), length as usize) };
            let result = Zeroizing::new(bytes.to_vec());
            unsafe { SecKeychainItemFreeContent(ptr::null_mut(), data) };
            Ok(Some(result))
        }
        _ => Err("旧钥匙串资料读取失败，未迁移或覆盖原资料".into()),
    }
}

pub(super) fn archive() -> Result<Archive, String> {
    let native = "com.example.pocketssh.native";
    let flutter = "flutter_secure_storage_service";
    // A debug fixture supplies both names together. Never fall back to production services.
    #[cfg(debug_assertions)]
    let fixture = std::env::var("POCKETSSH_STARTUP_TEST_SERVICE").ok();
    #[cfg(debug_assertions)]
    let flutter_fixture = fixture.as_ref().map(|name| format!("{name}.flutter"));
    #[cfg(debug_assertions)]
    let (native, flutter) = fixture
        .as_deref()
        .zip(flutter_fixture.as_deref())
        .unwrap_or((native, flutter));

    let mut archive = Archive {
        version: 1,
        entries: HashMap::new(),
    };
    let keychain = search_keychain()?;
    let hosts = match read(&keychain, native, "hosts.v1")? {
        Some(hosts) => Some(hosts),
        None => read(&keychain, flutter, "workspace.v1")?,
    };
    if let Some(hosts) = hosts {
        archive
            .entries
            .insert("hosts.v1".into(), STANDARD.encode(&*hosts));
    }
    for account in ["trust.v1", "s3.v1"] {
        if let Some(bytes) = read(&keychain, native, account)? {
            archive
                .entries
                .insert(account.into(), STANDARD.encode(&*bytes));
        }
    }
    let _: Option<Vec<Host>> = decode_account(archive.entries.get("hosts.v1"))?;
    let _: Option<HashMap<String, String>> = decode_account(archive.entries.get("trust.v1"))?;
    let _: Option<super::sync::Config> = decode_account(archive.entries.get("s3.v1"))
        .map_err(|_| "旧钥匙串 S3 设置缺少必需字段或格式无效")?;
    Ok(archive)
}
