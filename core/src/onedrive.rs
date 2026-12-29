//! OneDrive app-folder transport. OAuth secrets cross FFI only in memory.
use crate::storage::Objects;
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use reqwest::{
    blocking::{Client, Response},
    Method,
};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::io::Read;
use url::Url;

pub const CLIENT_ID: &str = "dda220f8-012d-4188-b7bd-4b41a2b22aee";
const SCOPE: &str = "https://graph.microsoft.com/Files.ReadWrite.AppFolder offline_access";
const GRAPH: &str = "https://graph.microsoft.com/v1.0";
const WINDOWS_REDIRECT: &str = "http://localhost:51239/";
const MAC_REDIRECT: &str = "msauth.com.example.pocketssh://auth";
const ANDROID_REDIRECT: &str = "msauth://com.example.pocketssh/lQcMcavC8A36Rnh6zy2uEPcWmCA%3D";
fn client() -> Result<Client, String> {
    crate::storage::http_client()
}
fn redirect(platform: &str) -> Result<&'static str, String> {
    match platform {
        "macos" => Ok(MAC_REDIRECT),
        "windows" => Ok(WINDOWS_REDIRECT),
        "android" => Ok(ANDROID_REDIRECT),
        _ => Err("不支持的登录平台".into()),
    }
}
pub fn begin(platform: &str) -> Result<Value, String> {
    let verifier = URL_SAFE_NO_PAD.encode(rand::random::<[u8; 32]>());
    let state = URL_SAFE_NO_PAD.encode(rand::random::<[u8; 32]>());
    let challenge = URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()));
    let mut url =
        Url::parse("https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize").unwrap();
    url.query_pairs_mut().extend_pairs([
        ("client_id", CLIENT_ID),
        ("response_type", "code"),
        ("redirect_uri", redirect(platform)?),
        ("response_mode", "query"),
        ("scope", SCOPE),
        ("state", &state),
        ("code_challenge", &challenge),
        ("code_challenge_method", "S256"),
        ("prompt", "select_account"),
    ]);
    Ok(json!({"url":url.as_str(),"state":state,"verifier":verifier}))
}
fn token(fields: &[(&str, &str)]) -> Result<Value, String> {
    let response = client()?
        .post("https://login.microsoftonline.com/consumers/oauth2/v2.0/token")
        .form(fields)
        .send()
        .map_err(|_| "OneDrive 登录网络请求失败".to_string())?;
    if !response.status().is_success() {
        return Err("OneDrive 登录已失效或授权失败，请重新登录".into());
    }
    let mut value = read_json(response)?;
    if value["access_token"].as_str().is_none_or(|s| s.is_empty()) {
        return Err("OneDrive 登录响应无效".into());
    }
    let expires = value["expires_in"].as_i64().unwrap_or(3600).clamp(0, 86400);
    value["expires_at"] = json!(chrono::Utc::now().timestamp() + expires);
    // Never return ID tokens or other unneeded identity data to clients.
    Ok(
        json!({"access_token":value["access_token"],"refresh_token":value["refresh_token"],"expires_at":value["expires_at"]}),
    )
}
// Browsers may normalize an authority-only custom URI to a root slash, and
// Microsoft may append an empty fragment. Neither changes the registered target.
fn validated_callback(platform: &str, callback: &str) -> Result<Url, String> {
    let expected = Url::parse(redirect(platform)?).unwrap();
    let actual = Url::parse(callback).map_err(|_| "OneDrive 回调无效")?;
    let path_matches = if platform == "macos" {
        matches!(actual.path(), "" | "/")
    } else {
        actual.path().replace("%3D", "=").replace("%3d", "=") == expected.path().replace("%3D", "=")
    };
    if actual.scheme() != expected.scheme()
        || actual.host_str() != expected.host_str()
        || !path_matches
        || actual.port() != expected.port()
        || !actual.username().is_empty()
        || actual.password().is_some()
        || actual
            .fragment()
            .is_some_and(|fragment| !fragment.is_empty())
    {
        return Err("OneDrive 回调地址不匹配".into());
    }
    Ok(actual)
}
pub fn exchange(
    platform: &str,
    callback: &str,
    state: &str,
    verifier: &str,
) -> Result<Value, String> {
    let actual = validated_callback(platform, callback)?;
    let pairs: Vec<_> = actual.query_pairs().collect();
    let field = |key: &str| -> Result<String, String> {
        let values: Vec<_> = pairs.iter().filter(|(k, _)| k == key).collect();
        if values.len() != 1 {
            return Err("OneDrive 回调参数无效".into());
        }
        Ok(values[0].1.to_string())
    };
    if state.len() != 43 || field("state")? != state || verifier.len() != 43 {
        return Err("OneDrive 登录状态不匹配，请重新登录".into());
    }
    if pairs.iter().any(|(k, _)| k == "error") {
        return Err("OneDrive 登录已取消或未获授权".into());
    }
    let code = field("code")?;
    token(&[
        ("client_id", CLIENT_ID),
        ("grant_type", "authorization_code"),
        ("code", &code),
        ("redirect_uri", redirect(platform)?),
        ("code_verifier", verifier),
        ("scope", SCOPE),
    ])
}
pub fn refresh(refresh_token: &str) -> Result<Value, String> {
    if refresh_token.is_empty() {
        return Err("请先登录 OneDrive".into());
    }
    let mut result = token(&[
        ("client_id", CLIENT_ID),
        ("grant_type", "refresh_token"),
        ("refresh_token", refresh_token),
        ("scope", SCOPE),
    ])?;
    if result["refresh_token"]
        .as_str()
        .is_none_or(|v| v.is_empty())
    {
        result["refresh_token"] = json!(refresh_token);
    }
    Ok(result)
}
fn read_bytes(mut response: Response, limit: u64) -> Result<Vec<u8>, String> {
    let mut bytes = Vec::new();
    response
        .by_ref()
        .take(limit + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| "读取 OneDrive 响应失败")?;
    if bytes.len() as u64 > limit {
        return Err("OneDrive 响应超过大小限制".into());
    }
    Ok(bytes)
}
fn read_json(response: Response) -> Result<Value, String> {
    serde_json::from_slice(&read_bytes(response, 32 * 1024 * 1024)?)
        .map_err(|_| "OneDrive 响应格式无效".into())
}
pub struct OneDrive {
    client: Client,
    api_base: String,
    token: zeroize::Zeroizing<String>,
    root: String,
    pub target: String,
    pub folder: String,
}
impl OneDrive {
    pub fn new(access_token: &str) -> Result<Self, String> {
        if access_token.is_empty() {
            return Err("请先登录 OneDrive".into());
        }
        let mut store = Self {
            client: client()?,
            api_base: GRAPH.into(),
            token: zeroize::Zeroizing::new(access_token.into()),
            root: String::new(),
            target: String::new(),
            folder: "PocketSSH/versions/".into(),
        };
        let root = read_json(store.request(
            Method::GET,
            &format!("{GRAPH}/me/drive/special/approot"),
            &[],
        )?)?;
        store.root = root["id"].as_str().ok_or("OneDrive 应用目录无效")?.into();
        let drive = root["parentReference"]["driveId"]
            .as_str()
            .ok_or("OneDrive 驱动器无效")?;
        store.target = format!("{drive}/{}", store.root);
        Ok(store)
    }
    fn request(&self, method: Method, url: &str, body: &[u8]) -> Result<Response, String> {
        self.request_conditional(method, url, body, None)
    }
    fn request_conditional(
        &self,
        method: Method,
        url: &str,
        body: &[u8],
        condition: Option<(&str, &str)>,
    ) -> Result<Response, String> {
        let parsed = Url::parse(url).map_err(|_| "OneDrive 地址无效")?;
        if parsed.origin() != Url::parse(&self.api_base).unwrap().origin()
            || !parsed.username().is_empty()
            || parsed.password().is_some()
            || !parsed.path().starts_with("/v1.0/")
        {
            return Err("OneDrive 分页地址无效".into());
        }
        let mut request = self
            .client
            .request(method, url)
            .bearer_auth(&*self.token)
            .header("Content-Type", "application/octet-stream")
            .body(body.to_vec());
        if let Some((key, value)) = condition {
            request = request.header(key, value);
        }
        let response = request.send().map_err(|_| "OneDrive 网络请求失败")?;
        match response.status().as_u16() {
            200..=299 | 302 => Ok(response),
            404 => Err("S3_OBJECT_NOT_FOUND".into()),
            409 | 412 => Err("SYNC_CONFLICT".into()),
            401 => Err("OneDrive 登录已失效，请重新登录".into()),
            403 => Err("OneDrive 无访问权限，请检查应用目录授权".into()),
            429 => Err("OneDrive 请求过于频繁，请稍后同步".into()),
            code => Err(format!("OneDrive 请求失败（HTTP {code}）")),
        }
    }
    fn item_url(&self, key: &str) -> Result<String, String> {
        Ok(format!(
            "{}/me/drive/items/{}:/{}:/content",
            self.api_base,
            encoded(&self.root),
            object_name(key)?
        ))
    }
    pub fn select_current(&mut self) -> Result<(), String> {
        self.folder = match self.get("PocketSSH/current.json") {
            Ok(bytes) => {
                let value: Value = serde_json::from_slice(&bytes)
                    .map_err(|_| "同步空间索引损坏，普通同步已停止")?;
                let generation = value["generation"].as_str().ok_or("同步空间索引无效")?;
                if value["version"] != 1
                    || generation.len() != 64
                    || !generation
                        .bytes()
                        .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
                {
                    return Err("同步空间索引无效".into());
                }
                format!("PocketSSH/spaces/{generation}/versions/")
            }
            Err(e) if e == "S3_OBJECT_NOT_FOUND" => "PocketSSH/versions/".into(),
            Err(e) => return Err(e),
        };
        Ok(())
    }
}
fn download_allowed(url: &Url) -> bool {
    #[cfg(test)]
    if url.scheme() == "http" && url.host_str() == Some("127.0.0.1") {
        return true;
    }
    url.scheme() == "https"
        && url.host_str().is_some()
        && url.username().is_empty()
        && url.password().is_none()
        && url.port().is_none()
}
fn encoded(value: &str) -> String {
    url::form_urlencoded::byte_serialize(value.as_bytes()).collect()
}
fn hex_id(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}
fn object_name(key: &str) -> Result<String, String> {
    if let Some(name) = key.strip_prefix("PocketSSH/") {
        if name == crate::workspace::v4::INDEX
            || ["v4-note-", "v4-attachment-"].iter().any(|prefix| {
                name.strip_prefix(prefix)
                    .and_then(|v| v.strip_suffix(".enc"))
                    .is_some_and(hex_id)
            })
        {
            return Ok(name.to_string());
        }
    }
    if let Some(id) = key
        .strip_prefix("PocketSSH/attachment-")
        .and_then(|s| s.strip_suffix(".enc"))
        .filter(|id| hex_id(id))
    {
        return Ok(format!("attachment-{id}.enc"));
    }
    if key == "PocketSSH/workspace-v3.enc" {
        return Ok("workspace-v3.enc".into());
    }
    if key == "PocketSSH/workspace.enc" {
        return Ok("workspace.enc".into());
    }
    if key == "PocketSSH/current.json" {
        return Ok("current.json".into());
    }
    if let Some(id) = key
        .strip_prefix("PocketSSH/versions/")
        .and_then(|v| v.strip_suffix(".enc"))
    {
        if hex_id(id) {
            return Ok(format!("v1-{id}.enc"));
        }
    }
    if let Some(rest) = key.strip_prefix("PocketSSH/spaces/") {
        if let Some((generation, id)) = rest.split_once("/versions/") {
            if let Some(id) = id.strip_suffix(".enc") {
                if hex_id(generation) && hex_id(id) {
                    return Ok(format!("v1-{generation}-{id}.enc"));
                }
            }
        }
    }
    Err("OneDrive 同步对象名称无效".into())
}
fn object_key(name: &str) -> Result<Option<String>, String> {
    if name == "workspace-v3.enc" {
        return Ok(Some("PocketSSH/workspace-v3.enc".into()));
    }
    if name == "workspace.enc" {
        return Ok(Some("PocketSSH/workspace.enc".into()));
    }
    if name == "current.json" {
        return Ok(Some("PocketSSH/current.json".into()));
    }
    let Some(raw) = name.strip_prefix("v1-") else {
        return Ok(None);
    };
    let raw = raw
        .strip_suffix(".enc")
        .ok_or("OneDrive 同步对象名称无效")?;
    if hex_id(raw) {
        return Ok(Some(format!("PocketSSH/versions/{raw}.enc")));
    }
    if let Some((generation, id)) = raw.split_once('-') {
        if hex_id(generation) && hex_id(id) {
            return Ok(Some(format!(
                "PocketSSH/spaces/{generation}/versions/{id}.enc"
            )));
        }
    }
    Err("OneDrive 同步对象名称无效".into())
}
impl Objects for OneDrive {
    fn get_batch(&self, keys: &[String]) -> Result<Vec<Vec<u8>>, String> {
        crate::storage::parallel_get(self, keys)
    }
    fn list(&self) -> Result<Vec<String>, String> {
        let mut url = format!(
            "{}/me/drive/items/{}/children?$select=name,file&$top=200",
            self.api_base,
            encoded(&self.root)
        );
        let mut seen = std::collections::HashSet::new();
        let mut keys = Vec::new();
        let mut total = 0;
        loop {
            if !seen.insert(url.clone()) || seen.len() > 100 {
                return Err("OneDrive 分页过多或重复".into());
            }
            let page = read_json(self.request(Method::GET, &url, &[])?)?;
            for item in page["value"].as_array().ok_or("OneDrive 列举响应无效")? {
                total += 1;
                if total > 20000 {
                    return Err("OneDrive 应用目录对象过多".into());
                }
                let name = item["name"].as_str().ok_or("OneDrive 文件名称无效")?;
                if let Some(key) = object_key(name)? {
                    if key.starts_with(&self.folder) {
                        if !key.ends_with(".enc") || item.get("file").is_none() {
                            return Err("同步目录含未知对象".into());
                        }
                        keys.push(key);
                        if keys.len() > 10000 {
                            return Err("版本超过当前 10000 个限制".into());
                        }
                    }
                }
            }
            match page.get("@odata.nextLink") {
                None => break,
                Some(value) => {
                    url = value
                        .as_str()
                        .filter(|v| !v.is_empty())
                        .ok_or("OneDrive 分页地址无效")?
                        .into();
                }
            }
        }
        Ok(keys)
    }
    fn get(&self, key: &str) -> Result<Vec<u8>, String> {
        let response = self.request(Method::GET, &self.item_url(key)?, &[])?;
        if response.status().as_u16() == 302 {
            let location = response
                .headers()
                .get("location")
                .and_then(|v| v.to_str().ok())
                .ok_or("OneDrive 下载地址缺失")?;
            let url = Url::parse(location).map_err(|_| "OneDrive 下载地址无效")?;
            if !download_allowed(&url) {
                return Err("OneDrive 下载地址无效".into());
            }
            // Preauthenticated download URL: never forward the Graph bearer token.
            let download = self
                .client
                .get(url)
                .send()
                .map_err(|_| "OneDrive 下载失败")?;
            if !download.status().is_success() {
                return Err("OneDrive 下载失败".into());
            }
            read_bytes(download, 32 * 1024 * 1024)
        } else {
            read_bytes(response, 32 * 1024 * 1024)
        }
    }
    #[cfg(test)]
    fn put(&self, key: &str, data: &[u8]) -> Result<(), String> {
        if data.len() > 32 * 1024 * 1024 {
            return Err("同步资料超过 32 MiB".into());
        }
        let response = self.request(Method::PUT, &self.item_url(key)?, data)?;
        if !response.status().is_success() {
            return Err("OneDrive 上传失败".into());
        }
        Ok(())
    }
}
impl OneDrive {
    pub(crate) fn tag_named(&self, name: &str) -> Result<Option<String>, String> {
        let url = self.item_url(&format!("PocketSSH/{name}"))?;
        match self.request(
            Method::GET,
            url.strip_suffix(":/content")
                .ok_or("OneDrive 对象地址无效")?,
            &[],
        ) {
            Ok(response) => read_json(response)?["eTag"]
                .as_str()
                .filter(|v| !v.is_empty())
                .map(|s| Some(s.to_owned()))
                .ok_or_else(|| "OneDrive 未返回 ETag，无法安全同步".into()),
            Err(e) if e == "S3_OBJECT_NOT_FOUND" => Ok(None),
            Err(e) => Err(e),
        }
    }
    pub(crate) fn read_named(&self, name: &str) -> Result<Option<crate::single::Current>, String> {
        let content_url = self.item_url(&format!("PocketSSH/{name}"))?;
        let item_url = content_url
            .strip_suffix(":/content")
            .ok_or("OneDrive 对象地址无效")?;
        let metadata = match self.request(Method::GET, item_url, &[]) {
            Ok(response) => read_json(response)?,
            Err(e) if e == "S3_OBJECT_NOT_FOUND" => return Ok(None),
            Err(e) => return Err(e),
        };
        let etag = metadata["eTag"]
            .as_str()
            .filter(|v| !v.is_empty())
            .ok_or("OneDrive 未返回 ETag，无法安全同步")?
            .to_string();
        let location = metadata["@microsoft.graph.downloadUrl"]
            .as_str()
            .ok_or("OneDrive 下载地址缺失")?;
        let url = Url::parse(location).map_err(|_| "OneDrive 下载地址无效")?;
        if !download_allowed(&url) {
            return Err("OneDrive 下载地址无效".into());
        }
        let response = self
            .client
            .get(url)
            .send()
            .map_err(|_| "OneDrive 下载失败")?;
        if !response.status().is_success() {
            return Err("OneDrive 下载失败".into());
        }
        let bytes = read_bytes(response, 32 * 1024 * 1024)?;
        // Metadata and content must describe the same cloud edit, even if a
        // preauthenticated URL served the newest content during a concurrent write.
        let verified = read_json(self.request(Method::GET, item_url, &[])?)?;
        if verified["eTag"].as_str() != Some(etag.as_str()) {
            return Err("SYNC_CONFLICT".into());
        }
        Ok(Some(crate::single::Current { etag, bytes }))
    }
    pub(crate) fn delete_attachment(&self, name: &str) -> Result<(), String> {
        let content = self.item_url(&format!("PocketSSH/{name}"))?;
        let url = content
            .strip_suffix(":/content")
            .ok_or("OneDrive 对象地址无效")?;
        let response = self.request(Method::DELETE, url, &[])?;
        if !response.status().is_success() {
            return Err("云端附件清理失败".into());
        }
        Ok(())
    }
    pub(crate) fn write_named(
        &self,
        name: &str,
        etag: Option<&str>,
        bytes: &[u8],
    ) -> Result<(), String> {
        self.write_checked(name, etag, bytes).map(|_| ())
    }
    pub(crate) fn write_checked(
        &self,
        name: &str,
        etag: Option<&str>,
        bytes: &[u8],
    ) -> Result<bool, String> {
        let mut url = self.item_url(&format!("PocketSSH/{name}"))?;
        let condition = if let Some(etag) = etag {
            ("if-match", etag)
        } else {
            url.push_str("?@microsoft.graph.conflictBehavior=fail");
            ("if-none-match", "*")
        };
        let response = self.request_conditional(Method::PUT, &url, bytes, Some(condition))?;
        if !response.status().is_success() {
            return Err("OneDrive 上传失败".into());
        }
        if !name.starts_with("v4-") {
            return Ok(false);
        }
        // Graph may omit file hashes. An ETag alone never proves integrity.
        let metadata = read_json(response).unwrap_or(Value::Null);
        Ok(metadata["file"]["hashes"]["sha256Hash"]
            .as_str()
            .is_some_and(|s| s.eq_ignore_ascii_case(&crate::storage::hash(bytes))))
    }
}

impl crate::single::Store for OneDrive {
    fn read_current(&self) -> Result<Option<crate::single::Current>, String> {
        self.read_named("workspace.enc")
    }
    fn write_current(&self, etag: Option<&str>, bytes: &[u8]) -> Result<(), String> {
        self.write_named("workspace.enc", etag, bytes)
    }
    fn legacy_hosts(&mut self, password: &str) -> Result<Vec<crate::sync::Host>, String> {
        self.select_current()?;
        crate::sync::read_legacy_hosts(self, &self.folder, password)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;
    #[test]
    fn pkce_and_callback_validation() {
        let flow = begin("macos").unwrap();
        let url = Url::parse(flow["url"].as_str().unwrap()).unwrap();
        let pairs: std::collections::HashMap<_, _> = url.query_pairs().collect();
        assert_eq!(
            pairs["code_challenge"],
            URL_SAFE_NO_PAD.encode(Sha256::digest(
                flow["verifier"].as_str().unwrap().as_bytes()
            ))
        );
        assert_eq!(pairs["code_challenge_method"], "S256");
        assert!(exchange("macos", "https://evil.invalid/?code=x&state=y", "y", "x").is_err());
        assert!(exchange(
            "macos",
            &format!("{MAC_REDIRECT}?code=x&state=wrong"),
            flow["state"].as_str().unwrap(),
            flow["verifier"].as_str().unwrap()
        )
        .is_err());
        assert_ne!(flow["state"], begin("macos").unwrap()["state"]);
    }
    #[test]
    fn windows_redirect_is_bound_to_loopback() {
        let flow = begin("windows").unwrap();
        let url = Url::parse(flow["url"].as_str().unwrap()).unwrap();
        assert!(url
            .query_pairs()
            .any(|(k, v)| k == "redirect_uri" && v == WINDOWS_REDIRECT));
        assert!(validated_callback("windows", "http://localhost:51239/?code=x").is_ok());
        for wrong in [
            "http://localhost:51240/",
            "http://localhost:51239/other",
            "http://remote.invalid:51239/",
            "https://localhost:51239/",
        ] {
            assert!(validated_callback("windows", wrong).is_err());
        }
    }
    #[test]
    fn callback_browser_normalization() {
        for suffix in [
            "?code=x&state=y",
            "/?code=x&state=y",
            "?code=x&state=y#",
            "/?code=x&state=y#",
        ] {
            assert!(validated_callback("macos", &format!("{MAC_REDIRECT}{suffix}")).is_ok());
        }
        for callback in [
            "msauth.com.example.pocketssh://evil/?code=x",
            "msauth.com.example.pocketssh://auth/other?code=x",
            "msauth.com.example.pocketssh://auth?code=x#payload",
            "msauth.com.example.pocketssh://user@auth?code=x",
        ] {
            assert!(validated_callback("macos", callback).is_err());
        }
        assert!(validated_callback("android", ANDROID_REDIRECT).is_ok());
        assert!(validated_callback("android", &ANDROID_REDIRECT.replace("%3D", "=")).is_ok());
        assert!(validated_callback("android", "msauth://com.example.pocketssh/other").is_err());
    }
    #[test]
    fn object_names_fit_and_roundtrip() {
        let key = format!(
            "PocketSSH/spaces/{}/versions/{}.enc",
            "a".repeat(64),
            "b".repeat(64)
        );
        let name = object_name(&key).unwrap();
        assert!(name.len() <= 255);
        assert_eq!(object_key(&name).unwrap().unwrap(), key);
        assert!(object_name("../outside").is_err());
    }
    #[test]
    fn unified_object_is_separate_from_legacy_workspace() {
        for key in [
            "workspace-v4.enc".to_string(),
            format!("v4-note-{}.enc", "a".repeat(64)),
            format!("v4-attachment-{}.enc", "b".repeat(64)),
        ] {
            assert_eq!(object_name(&format!("PocketSSH/{key}")).unwrap(), key);
        }
        assert!(object_name("PocketSSH/v4-note-../invalid.enc").is_err());
        let name = object_name("PocketSSH/workspace-v3.enc").unwrap();
        assert_eq!(name, "workspace-v3.enc");
        assert_eq!(
            object_key(&name).unwrap().as_deref(),
            Some("PocketSSH/workspace-v3.enc")
        );
        assert_ne!(name, object_name("PocketSSH/workspace.enc").unwrap());
    }
    #[test]
    fn current_workspace_metadata_and_conditional_writes() {
        use crate::single::Store;
        use std::{
            io::{BufRead, BufReader, Write},
            net::TcpListener,
        };
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let payload = rand::random::<[u8; 32]>().to_vec();
        let expected = payload.clone();
        let fixture = std::thread::spawn(move || {
            for index in 0..8 {
                let (mut socket, _) = listener.accept().unwrap();
                let mut reader = BufReader::new(socket.try_clone().unwrap());
                let mut first = String::new();
                reader.read_line(&mut first).unwrap();
                let mut headers = std::collections::BTreeMap::new();
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line == "\r\n" {
                        break;
                    }
                    let (k, v) = line.split_once(':').unwrap();
                    headers.insert(k.to_lowercase(), v.trim().to_string());
                }
                let mut body = vec![
                    0;
                    headers
                        .get("content-length")
                        .map(|v| v.parse().unwrap())
                        .unwrap_or(0)
                ];
                reader.read_exact(&mut body).unwrap();
                if index == 1 {
                    assert!(first.contains("conflictBehavior=fail"));
                    assert_eq!(headers["if-none-match"], "*");
                    assert_eq!(body, expected);
                }
                if index == 3 {
                    assert!(!headers.contains_key("authorization"));
                }
                if index == 5 || index == 6 {
                    assert_eq!(
                        headers["if-match"],
                        if index == 5 { "stale" } else { "current" }
                    );
                }
                let(status,body)=match index {
                0=>("404 Not Found",vec![]),
                2|4|7=>("200 OK",serde_json::to_vec(&json!({"eTag":"current","@microsoft.graph.downloadUrl":format!("http://{address}/download")})).unwrap()),
                3=>("200 OK",expected.clone()),
                5=>("412 Precondition Failed",vec![]),
                _=>("200 OK",b"{}".to_vec()),
            };
                write!(
                    socket,
                    "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                )
                .unwrap();
                socket.write_all(&body).unwrap();
            }
        });
        let store = OneDrive {
            client: Client::builder()
                .no_proxy()
                .redirect(reqwest::redirect::Policy::none())
                .build()
                .unwrap(),
            api_base: format!("http://{address}/v1.0"),
            token: zeroize::Zeroizing::new(URL_SAFE_NO_PAD.encode(rand::random::<[u8; 32]>())),
            root: "root".into(),
            target: "drive/root".into(),
            folder: "PocketSSH/versions/".into(),
        };
        assert!(store.read_current().unwrap().is_none());
        store.write_current(None, &payload).unwrap();
        let current = store.read_current().unwrap().unwrap();
        assert_eq!(current.bytes, payload);
        assert_eq!(
            store.write_current(Some("stale"), &payload).unwrap_err(),
            "SYNC_CONFLICT"
        );
        store.write_current(Some(&current.etag), &payload).unwrap();
        assert_eq!(
            store.tag_named("workspace-v4.enc").unwrap().as_deref(),
            Some("current")
        );
        fixture.join().unwrap();
    }
    #[test]
    fn graph_paging_upload_download_and_pointer() {
        use std::{
            io::{BufRead, BufReader, Write},
            net::TcpListener,
        };
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let api = format!("http://{address}/v1.0");
        let key = format!("PocketSSH/versions/{}.enc", "a".repeat(64));
        let name = object_name(&key).unwrap();
        let expected_key = key.clone();
        let secret = URL_SAFE_NO_PAD.encode(rand::random::<[u8; 32]>());
        let expected_secret = secret.clone();
        let payload = rand::random::<[u8; 32]>().to_vec();
        let expected = payload.clone();
        let server_api = api.clone();
        let fixture = std::thread::spawn(move || {
            for index in 0..7 {
                let (mut socket, _) = listener.accept().unwrap();
                socket
                    .set_read_timeout(Some(Duration::from_secs(5)))
                    .unwrap();
                let mut reader = BufReader::new(socket.try_clone().unwrap());
                let mut first = String::new();
                reader.read_line(&mut first).unwrap();
                let mut headers = std::collections::BTreeMap::new();
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line == "\r\n" {
                        break;
                    }
                    let (key, value) = line.split_once(':').unwrap();
                    headers.insert(key.to_lowercase(), value.trim().to_string());
                }
                let mut body = vec![
                    0;
                    headers
                        .get("content-length")
                        .map(|v| v.parse().unwrap())
                        .unwrap_or(0)
                ];
                reader.read_exact(&mut body).unwrap();
                if index == 3 {
                    assert!(!headers.contains_key("authorization"));
                } else {
                    assert_eq!(
                        headers["authorization"],
                        format!("Bearer {expected_secret}")
                    );
                }
                let (status,extra,body)=match index {
                    0 => ("404 Not Found",String::new(),Vec::new()),
                    1 => {assert!(first.starts_with("PUT "));assert_eq!(body,expected);("201 Created",String::new(),b"{}".to_vec())},
                    2 => ("302 Found",format!("Location: http://{address}/download\r\n"),Vec::new()),
                    3 => ("200 OK",String::new(),expected.clone()),
                    4 => ("200 OK",String::new(),serde_json::to_vec(&json!({"value":[{"name":"unrelated.txt","file":{}}],"@odata.nextLink":format!("{server_api}/page2")})).unwrap()),
                    5 => {assert!(first.contains("/page2"));("200 OK",String::new(),serde_json::to_vec(&json!({"value":[{"name":name,"file":{}}]})).unwrap())},
                    _ => ("200 OK",String::new(),serde_json::to_vec(&json!({"version":1,"generation":"b".repeat(64)})).unwrap()),
                };
                write!(
                    socket,
                    "HTTP/1.1 {status}\r\n{extra}Content-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                )
                .unwrap();
                socket.write_all(&body).unwrap();
            }
        });
        let mut store = OneDrive {
            client: Client::builder()
                .no_proxy()
                .redirect(reqwest::redirect::Policy::none())
                .build()
                .unwrap(),
            api_base: api,
            token: zeroize::Zeroizing::new(secret),
            root: "root".into(),
            target: "drive/root".into(),
            folder: "PocketSSH/versions/".into(),
        };
        assert_eq!(
            store.get("PocketSSH/current.json").unwrap_err(),
            "S3_OBJECT_NOT_FOUND"
        );
        store.put(&key, &payload).unwrap();
        assert_eq!(store.get(&key).unwrap(), payload);
        assert_eq!(store.list().unwrap(), vec![expected_key]);
        store.select_current().unwrap();
        assert_eq!(
            store.folder,
            format!("PocketSSH/spaces/{}/versions/", "b".repeat(64))
        );
        assert!(store
            .request(Method::GET, "https://evil.invalid/v1.0/page", &[])
            .is_err());
        fixture.join().unwrap();
    }
}
