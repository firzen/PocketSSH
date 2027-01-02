use chrono::Utc;
use hmac::{Hmac, Mac};
use reqwest::{blocking::Client, Method};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{collections::BTreeMap, io::Read, time::Duration};
use url::Url;

#[derive(Deserialize, Serialize, Clone, zeroize::Zeroize, zeroize::ZeroizeOnDrop)]
#[serde(rename_all = "camelCase")]
pub struct S3Config {
    pub endpoint: String,
    pub region: String,
    pub access_key: String,
    pub secret_key: String,
    #[serde(default = "default_prefix")]
    pub prefix: String,
    #[serde(default)]
    pub bucket: String,
}
fn default_prefix() -> String {
    "PocketSSH".into()
}
pub trait Objects {
    fn list(&self) -> Result<Vec<String>, String>;
    fn get(&self, key: &str) -> Result<Vec<u8>, String>;
    #[cfg(test)]
    fn put(&self, key: &str, data: &[u8]) -> Result<(), String>;
    fn get_batch(&self, keys: &[String]) -> Result<Vec<Vec<u8>>, String> {
        keys.iter().map(|key| self.get(key)).collect()
    }
}
// Caller supplies at most four keys, bounding simultaneous requests and buffers.
pub fn parallel_get(
    store: &(impl Objects + Sync),
    keys: &[String],
) -> Result<Vec<Vec<u8>>, String> {
    std::thread::scope(|scope| {
        let jobs: Vec<_> = keys
            .iter()
            .map(|key| scope.spawn(move || store.get(key)))
            .collect();
        jobs.into_iter()
            .map(|job| job.join().map_err(|_| "读取同步快照失败".to_string())?)
            .collect()
    })
}
pub struct S3 {
    config: S3Config,
    base: Url,
    client: Client,
    qiniu: bool,
    pub folder: String,
}
// Reuse connection pools across sync operations; authentication stays per request.
pub fn http_client() -> Result<Client, String> {
    static CLIENT: std::sync::OnceLock<Result<Client, String>> = std::sync::OnceLock::new();
    CLIENT
        .get_or_init(|| {
            Client::builder()
                .connect_timeout(Duration::from_secs(20))
                .timeout(Duration::from_secs(60))
                .redirect(reqwest::redirect::Policy::none())
                .build()
                .map_err(|_| "网络初始化失败".into())
        })
        .clone()
}
pub fn hash(data: &[u8]) -> String {
    format!("{:x}", Sha256::digest(data))
}
fn encode(text: &str) -> String {
    text.as_bytes()
        .iter()
        .map(|b| {
            if b.is_ascii_alphanumeric() || b"-_.~".contains(b) {
                (*b as char).to_string()
            } else {
                format!("%{b:02X}")
            }
        })
        .collect()
}
fn hmac(key: &[u8], text: &str) -> Vec<u8> {
    let mut h = Hmac::<Sha256>::new_from_slice(key).expect("HMAC accepts any key");
    h.update(text.as_bytes());
    h.finalize().into_bytes().to_vec()
}
impl S3 {
    pub fn new(mut config: S3Config) -> Result<Self, String> {
        let mut base = Url::parse(config.endpoint.trim()).map_err(|_| "Endpoint 无效")?;
        let r2 = base
            .host_str()
            .is_some_and(|host| host.ends_with(".r2.cloudflarestorage.com"));
        if r2 {
            if !matches!(config.region.trim(), "" | "auto" | "us-east-1") {
                return Err("Cloudflare R2 的 Region 请填写 auto".into());
            }
            config.region = "auto".into();
        }
        if base.scheme() != "https"
            || base.host_str().is_none()
            || !base.username().is_empty()
            || base.password().is_some()
            || base.query().is_some()
            || base.fragment().is_some()
            || config.region.trim().is_empty()
            || config.access_key.is_empty()
            || config.secret_key.is_empty()
        {
            return Err("请输入完整 HTTPS Endpoint、Region 和访问密钥".into());
        }
        let host = base.host_str().unwrap().to_string();
        let paths: Vec<_> = base
            .path_segments()
            .into_iter()
            .flatten()
            .filter(|s| !s.is_empty())
            .map(str::to_string)
            .collect();
        let bucket = if !config.bucket.is_empty() {
            base.set_path(&format!("/{}", config.bucket));
            config.bucket.clone()
        } else if paths.len() == 1 {
            paths[0].clone()
        } else if paths.is_empty() && host.contains(".s3.") {
            host.split(".s3.").next().unwrap().to_string()
        } else {
            return Err("Endpoint 须包含 Bucket；或在高级设置填写 Bucket".into());
        };
        if bucket.len() < 3
            || bucket.len() > 63
            || !bucket
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b".-".contains(&b))
            || config.prefix.starts_with('/')
            || config.prefix.contains("..")
            || config.prefix.is_empty()
        {
            return Err("Bucket 或目录前缀无效".into());
        }
        let folder = format!("{}/versions/", config.prefix.trim_end_matches('/'));
        let client = http_client()?;
        Ok(Self {
            config,
            base,
            client,
            qiniu: host.ends_with(".qiniucs.com"),
            folder,
        })
    }
    pub fn select_current(&mut self) -> Result<(), String> {
        let key = format!("{}/current.json", self.config.prefix.trim_end_matches('/'));
        match self.get(&key) {
            Ok(bytes) => {
                let value: serde_json::Value = serde_json::from_slice(&bytes)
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
                self.folder = format!(
                    "{}/spaces/{generation}/versions/",
                    self.config.prefix.trim_end_matches('/')
                );
                Ok(())
            }
            Err(e) if e == "S3_OBJECT_NOT_FOUND" => {
                self.folder = format!("{}/versions/", self.config.prefix.trim_end_matches('/'));
                Ok(())
            }
            Err(e) => Err(e),
        }
    }
    #[cfg(test)]
    pub fn rebuild(
        &mut self,
        password: &str,
        hosts: Vec<crate::sync::Host>,
    ) -> Result<serde_json::Value, String> {
        if password.chars().count() < 6 {
            return Err("请输入至少 6 个字符的加密密码".into());
        }
        for host in &hosts {
            host.validate()?;
        }
        let generation = hash(&rand::random::<[u8; 32]>());
        self.folder = format!(
            "{}/spaces/{generation}/versions/",
            self.config.prefix.trim_end_matches('/')
        );
        let result = crate::sync::synchronize(self, &self.folder, password, hosts, None)?;
        let pointer = serde_json::to_vec(&serde_json::json!({"version":1,"generation":generation}))
            .map_err(|_| "同步空间索引生成失败")?;
        let key = format!("{}/current.json", self.config.prefix.trim_end_matches('/'));
        self.put(&key, &pointer)?;
        if self.get(&key)? != pointer {
            return Err("同步空间已被其他设备修改，请重新核对后同步".into());
        }
        Ok(result)
    }
    fn request(
        &self,
        method: Method,
        key: &str,
        query: BTreeMap<&str, String>,
        body: &[u8],
    ) -> Result<Vec<u8>, String> {
        read_response(self.response(method, key, query, body, None)?)
    }
    fn response(
        &self,
        method: Method,
        key: &str,
        query: BTreeMap<&str, String>,
        body: &[u8],
        condition: Option<(&str, &str)>,
    ) -> Result<reqwest::blocking::Response, String> {
        let mut url = self.base.clone();
        let path = format!(
            "{}/{}",
            url.path().trim_end_matches('/'),
            key.split('/').map(encode).collect::<Vec<_>>().join("/")
        );
        // set_path preserves percent-encoded octets. S3 canonical URI is encoded once.
        url.set_path(&path);
        let query = query
            .iter()
            .map(|(k, v)| format!("{}={}", encode(k), encode(v)))
            .collect::<Vec<_>>()
            .join("&");
        url.set_query(if query.is_empty() { None } else { Some(&query) });
        let date = Utc::now().format("%Y%m%dT%H%M%SZ").to_string();
        let short = &date[..8];
        let host = match url.port() {
            Some(port) => format!("{}:{port}", url.host_str().unwrap()),
            None => url.host_str().unwrap().to_string(),
        };
        let digest = hash(body);
        let extra = condition
            .map(|(key, value)| format!("{key}:{value}\n"))
            .unwrap_or_default();
        let headers =
            format!("host:{host}\n{extra}x-amz-content-sha256:{digest}\nx-amz-date:{date}\n");
        let signed = condition
            .map(|(key, _)| format!("host;{key};x-amz-content-sha256;x-amz-date"))
            .unwrap_or_else(|| "host;x-amz-content-sha256;x-amz-date".into());
        let canonical = format!(
            "{}\n{}\n{query}\n{headers}\n{signed}\n{digest}",
            method.as_str(),
            url.path()
        );
        let scope = format!("{short}/{}/s3/aws4_request", self.config.region);
        let signing = hmac(
            &hmac(
                &hmac(
                    &hmac(format!("AWS4{}", self.config.secret_key).as_bytes(), short),
                    &self.config.region,
                ),
                "s3",
            ),
            "aws4_request",
        );
        let signature = hmac(
            &signing,
            &format!(
                "AWS4-HMAC-SHA256\n{date}\n{scope}\n{}",
                hash(canonical.as_bytes())
            ),
        )
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect::<String>();
        let mut request=self.client.request(method,url).header("x-amz-date",date).header("x-amz-content-sha256",digest)
            .header("Authorization",format!("AWS4-HMAC-SHA256 Credential={}/{scope}, SignedHeaders={signed}, Signature={signature}",self.config.access_key)).body(body.to_vec());
        if let Some((key, value)) = condition {
            request = request.header(key, value);
        }
        let response = request
            .send()
            .map_err(|_| "S3 网络请求失败，请检查连接和地址")?;
        let status = response.status();
        if matches!(status.as_u16(), 409 | 412) {
            return Err("SYNC_CONFLICT".into());
        }
        if status == reqwest::StatusCode::NOT_FOUND {
            let bytes = read_response(response)?;
            if bytes
                .windows(b"NoSuchBucket".len())
                .any(|part| part == b"NoSuchBucket")
            {
                return Err("存储桶不存在，请检查 S3 地址".into());
            }
            return Err("S3_OBJECT_NOT_FOUND".into());
        }
        if !status.is_success() {
            return Err(format!(
                "S3 请求失败（HTTP {}），请检查地址、Region 和权限",
                status.as_u16()
            ));
        }
        Ok(response)
    }
}
fn read_response(response: reqwest::blocking::Response) -> Result<Vec<u8>, String> {
    let mut bytes = Vec::new();
    response
        .take((crate::crypto::MAX + 1) as u64)
        .read_to_end(&mut bytes)
        .map_err(|_| "读取 S3 响应失败")?;
    if bytes.len() > crate::crypto::MAX {
        return Err("S3 对象超过 32 MiB".into());
    }
    Ok(bytes)
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Listing {
    #[serde(default)]
    is_truncated: bool,
    next_marker: Option<String>,
    next_continuation_token: Option<String>,
    #[serde(default)]
    contents: Vec<Entry>,
}
#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Entry {
    key: String,
}
impl Objects for S3 {
    fn get_batch(&self, keys: &[String]) -> Result<Vec<Vec<u8>>, String> {
        parallel_get(self, keys)
    }
    fn list(&self) -> Result<Vec<String>, String> {
        let mut keys = Vec::new();
        let mut token = String::new();
        let mut seen = std::collections::HashSet::new();
        loop {
            let mut query =
                BTreeMap::from([("prefix", self.folder.clone()), ("max-keys", "1000".into())]);
            if !self.qiniu {
                query.insert("list-type", "2".into());
            }
            if !token.is_empty() {
                query.insert(
                    if self.qiniu {
                        "marker"
                    } else {
                        "continuation-token"
                    },
                    token,
                );
            }
            let bytes = self.request(Method::GET, "", query, &[])?;
            let text = std::str::from_utf8(&bytes).map_err(|_| "列举格式无效")?;
            let page: Listing = quick_xml::de::from_str(text).map_err(|_| "S3 列举响应无效")?;
            let last = page.contents.last().map(|e| e.key.clone());
            for e in page.contents {
                if !e.key.starts_with(&self.folder) || !e.key.ends_with(".enc") {
                    return Err("同步目录含未知对象".into());
                }
                keys.push(e.key);
            }
            if keys.len() > 10000 {
                return Err("版本超过当前 10000 个限制".into());
            }
            if !page.is_truncated {
                break;
            }
            token = if self.qiniu {
                page.next_marker.or(last)
            } else {
                page.next_continuation_token
            }
            .ok_or("S3 分页缺少游标")?;
            if token.is_empty() || !seen.insert(token.clone()) {
                return Err("S3 分页游标无效".into());
            }
        }
        Ok(keys)
    }
    fn get(&self, key: &str) -> Result<Vec<u8>, String> {
        self.request(Method::GET, key, BTreeMap::new(), &[])
    }
    #[cfg(test)]
    fn put(&self, key: &str, data: &[u8]) -> Result<(), String> {
        self.request(Method::PUT, key, BTreeMap::new(), data)
            .map(|_| ())
    }
}

impl S3 {
    pub(crate) fn tag_named(&self, name: &str) -> Result<Option<String>, String> {
        let key = format!("{}/{name}", self.config.prefix.trim_end_matches('/'));
        match self.response(Method::HEAD, &key, BTreeMap::new(), &[], None) {
            Ok(response) => response
                .headers()
                .get("etag")
                .and_then(|v| v.to_str().ok())
                .filter(|v| !v.is_empty())
                .map(|v| Some(v.to_owned()))
                .ok_or_else(|| "存储未返回 ETag，无法安全同步".into()),
            Err(e) if e == "S3_OBJECT_NOT_FOUND" => Ok(None),
            Err(e) => Err(e),
        }
    }
    pub(crate) fn read_named(&self, name: &str) -> Result<Option<crate::single::Current>, String> {
        let key = format!("{}/{name}", self.config.prefix.trim_end_matches('/'));
        let response = match self.response(Method::GET, &key, BTreeMap::new(), &[], None) {
            Ok(response) => response,
            Err(e) if e == "S3_OBJECT_NOT_FOUND" => return Ok(None),
            Err(e) => return Err(e),
        };
        let etag = response
            .headers()
            .get("etag")
            .and_then(|v| v.to_str().ok())
            .filter(|v| !v.is_empty())
            .ok_or("存储未返回 ETag，无法安全同步")?
            .to_string();
        Ok(Some(crate::single::Current {
            etag,
            bytes: read_response(response)?,
        }))
    }
    pub(crate) fn delete_attachment(&self, name: &str) -> Result<(), String> {
        let key = format!("{}/{name}", self.config.prefix.trim_end_matches('/'));
        self.response(Method::DELETE, &key, BTreeMap::new(), &[], None)
            .map(|_| ())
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
        let key = format!("{}/{name}", self.config.prefix.trim_end_matches('/'));
        let condition = etag
            .map(|value| ("if-match", value))
            .unwrap_or(("if-none-match", "*"));
        use base64::{engine::general_purpose::STANDARD, Engine};
        let response = self.response(Method::PUT, &key, BTreeMap::new(), bytes, Some(condition))?;
        let checksum = response
            .headers()
            .get("x-amz-checksum-sha256")
            .and_then(|v| v.to_str().ok());
        Ok(checksum.is_some_and(|v| v == STANDARD.encode(Sha256::digest(bytes))))
    }
}

impl crate::single::Store for S3 {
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
    use base64::{engine::general_purpose::STANDARD, Engine};
    use std::{
        io::{BufRead, BufReader, Write},
        net::TcpListener,
    };
    #[test]
    fn parallel_reads_preserve_order_and_propagate_failure() {
        use std::sync::{
            atomic::{AtomicUsize, Ordering},
            Arc, Barrier,
        };
        struct Concurrent {
            barrier: Arc<Barrier>,
            active: AtomicUsize,
            peak: AtomicUsize,
        }
        impl Objects for Concurrent {
            fn list(&self) -> Result<Vec<String>, String> {
                unreachable!()
            }
            fn put(&self, _: &str, _: &[u8]) -> Result<(), String> {
                unreachable!()
            }
            fn get(&self, key: &str) -> Result<Vec<u8>, String> {
                let active = self.active.fetch_add(1, Ordering::SeqCst) + 1;
                self.peak.fetch_max(active, Ordering::SeqCst);
                self.barrier.wait();
                self.active.fetch_sub(1, Ordering::SeqCst);
                if key == "failure" {
                    Err("simulated failure".into())
                } else {
                    Ok(key.as_bytes().to_vec())
                }
            }
        }
        let store = Concurrent {
            barrier: Arc::new(Barrier::new(4)),
            active: AtomicUsize::new(0),
            peak: AtomicUsize::new(0),
        };
        let keys: Vec<String> = ["d", "c", "b", "a"].into_iter().map(String::from).collect();
        assert_eq!(
            parallel_get(&store, &keys).unwrap(),
            keys.iter()
                .map(|s| s.as_bytes().to_vec())
                .collect::<Vec<_>>()
        );
        assert_eq!(store.peak.load(Ordering::SeqCst), 4);
        let keys = vec!["failure".into(), "a".into(), "b".into(), "c".into()];
        assert!(parallel_get(&store, &keys).is_err());
    }
    fn config(endpoint: &str) -> S3Config {
        S3Config {
            endpoint: endpoint.into(),
            region: "cn-south-1".into(),
            access_key: STANDARD.encode(rand::random::<[u8; 24]>()),
            secret_key: STANDARD.encode(rand::random::<[u8; 24]>()),
            prefix: "PocketSSH".into(),
            bucket: String::new(),
        }
    }
    #[test]
    fn r2_endpoints_and_region() {
        for host in [
            "account.r2.cloudflarestorage.com",
            "account.eu.r2.cloudflarestorage.com",
        ] {
            let mut cfg = config(&format!("https://{host}/pocketssh"));
            cfg.region.clear();
            let store = S3::new(cfg.clone()).unwrap();
            assert_eq!(store.config.region, "auto");
            assert!(!store.qiniu);
            assert_eq!(store.base.path(), "/pocketssh");
            cfg.endpoint = format!("https://{host}");
            cfg.bucket = "pocketssh".into();
            assert_eq!(S3::new(cfg.clone()).unwrap().base.path(), "/pocketssh");
            cfg.region = "cn-south-1".into();
            assert!(S3::new(cfg).is_err());
        }
    }

    #[test]
    fn endpoint_and_transport_variants() {
        assert!(S3::new(config("https://s3.cn-south-1.qiniucs.com")).is_err());
        assert!(S3::new(config("http://s3.example.com/bucket")).is_err());
        assert!(S3::new(config("https://u:p@s3.example.com/bucket")).is_err());
        let virtual_host = S3::new(config("https://bucket.s3.cn-south-1.qiniucs.com")).unwrap();
        assert!(virtual_host.qiniu);
        for qiniu in [false, true] {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let address = listener.local_addr().unwrap();
            let endpoint = if qiniu {
                "https://s3.cn-south-1.qiniucs.com/bucket"
            } else {
                "https://s3.example.com/bucket"
            };
            let mut store = S3::new(config(endpoint)).unwrap();
            // This plain HTTP override exists only inside this test module, never FFI.
            store.base = Url::parse(&format!("http://{address}/bucket")).unwrap();
            store.client = Client::builder().no_proxy().build().unwrap();
            let secret = store.config.secret_key.clone();
            let access = store.config.access_key.clone();
            let payload = rand::random::<[u8; 32]>().to_vec();
            let expected = payload.clone();
            let fixture = std::thread::spawn(move || {
                for index in 0..4 {
                    let (mut socket, _) = listener.accept().unwrap();
                    socket
                        .set_read_timeout(Some(Duration::from_secs(5)))
                        .unwrap();
                    let mut reader = BufReader::new(socket.try_clone().unwrap());
                    let mut first = String::new();
                    reader.read_line(&mut first).unwrap();
                    let parts: Vec<_> = first.split_whitespace().collect();
                    let method = parts[0];
                    let target = parts[1];
                    let mut headers = BTreeMap::new();
                    loop {
                        let mut line = String::new();
                        reader.read_line(&mut line).unwrap();
                        if line == "\r\n" {
                            break;
                        }
                        let (k, v) = line.split_once(':').unwrap();
                        headers.insert(k.to_lowercase(), v.trim().to_string());
                    }
                    let length: usize = headers
                        .get("content-length")
                        .map(|v| v.parse().unwrap())
                        .unwrap_or(0);
                    let mut body = vec![0; length];
                    reader.read_exact(&mut body).unwrap();
                    assert!(!headers.contains_key("expect"));
                    assert_eq!(headers["x-amz-content-sha256"], hash(&body));
                    let (path, query) = target.split_once('?').unwrap_or((target, ""));
                    let date = &headers["x-amz-date"];
                    let short = &date[..8];
                    let scope = format!("{short}/cn-south-1/s3/aws4_request");
                    let canonical=format!("{method}\n{path}\n{query}\nhost:{}\nx-amz-content-sha256:{}\nx-amz-date:{date}\n\nhost;x-amz-content-sha256;x-amz-date\n{}",headers["host"],hash(&body),hash(&body));
                    let key = hmac(
                        &hmac(
                            &hmac(
                                &hmac(format!("AWS4{secret}").as_bytes(), short),
                                "cn-south-1",
                            ),
                            "s3",
                        ),
                        "aws4_request",
                    );
                    let signature = hmac(
                        &key,
                        &format!(
                            "AWS4-HMAC-SHA256\n{date}\n{scope}\n{}",
                            hash(canonical.as_bytes())
                        ),
                    )
                    .iter()
                    .map(|b| format!("{b:02x}"))
                    .collect::<String>();
                    let expected_auth=format!("AWS4-HMAC-SHA256 Credential={access}/{scope}, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature={signature}");
                    // Do not print the credential-bearing authorization string on failure.
                    assert!(headers.get("authorization") == Some(&expected_auth));
                    let response = if index < 2 {
                        let url = Url::parse(&format!("http://localhost{target}")).unwrap();
                        let params: BTreeMap<_, _> = url
                            .query_pairs()
                            .map(|(k, v)| (k.into_owned(), v.into_owned()))
                            .collect();
                        assert_eq!(params.contains_key("list-type"), !qiniu);
                        if index == 1 {
                            assert_eq!(
                                params
                                    .get(if qiniu {
                                        "marker"
                                    } else {
                                        "continuation-token"
                                    })
                                    .unwrap(),
                                "next+token"
                            );
                        }
                        if index == 0 {
                            b"<ListBucketResult><IsTruncated>true</IsTruncated><NextMarker>next+token</NextMarker><NextContinuationToken>next+token</NextContinuationToken><Contents><Key>PocketSSH/versions/one.enc</Key></Contents></ListBucketResult>".to_vec()
                        } else {
                            b"<ListBucketResult><IsTruncated>false</IsTruncated><Contents><Key>PocketSSH/versions/two.enc</Key></Contents></ListBucketResult>".to_vec()
                        }
                    } else if index == 2 {
                        assert!(body == expected);
                        Vec::new()
                    } else {
                        expected.clone()
                    };
                    write!(
                        socket,
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        response.len()
                    )
                    .unwrap();
                    socket.write_all(&response).unwrap();
                }
            });
            assert_eq!(store.list().unwrap().len(), 2);
            store.put("PocketSSH/versions/test.enc", &payload).unwrap();
            assert!(store.get("PocketSSH/versions/test.enc").unwrap() == payload);
            fixture.join().unwrap();
        }
    }
}

#[cfg(test)]
mod rebuild_tests {
    use super::*;
    use std::{
        io::{BufRead, BufReader, Write},
        net::TcpListener,
    };
    #[test]
    fn rebuild_publishes_only_after_verified_encrypted_snapshot() {
        use base64::Engine;
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let secret = base64::engine::general_purpose::STANDARD.encode(rand::random::<[u8; 24]>());
        let mut store = S3::new(S3Config {
            endpoint: "https://s3.example.com/bucket".into(),
            region: "region".into(),
            access_key: secret.clone(),
            secret_key: secret.clone(),
            prefix: "PocketSSH".into(),
            bucket: String::new(),
        })
        .unwrap();
        store.base = Url::parse(&format!("http://{address}/bucket")).unwrap();
        store.client = Client::builder().no_proxy().build().unwrap();
        let fixture = std::thread::spawn(move || {
            let mut objects = BTreeMap::new();
            let mut snapshot_verified = false;
            for _ in 0..6 {
                let (mut socket, _) = listener.accept().unwrap();
                socket
                    .set_read_timeout(Some(Duration::from_secs(5)))
                    .unwrap();
                let mut reader = BufReader::new(socket.try_clone().unwrap());
                let mut first = String::new();
                reader.read_line(&mut first).unwrap();
                let parts: Vec<_> = first.split_whitespace().collect();
                let method = parts[0];
                let path = parts[1];
                let mut length = 0;
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line == "\r\n" {
                        break;
                    }
                    if let Some((key, value)) = line.split_once(':') {
                        if key.eq_ignore_ascii_case("content-length") {
                            length = value.trim().parse::<usize>().unwrap();
                        }
                    }
                }
                let mut body = vec![0; length];
                reader.read_exact(&mut body).unwrap();
                let response = if method == "PUT" {
                    if path.ends_with("current.json") {
                        assert!(snapshot_verified);
                        let pointer: serde_json::Value = serde_json::from_slice(&body).unwrap();
                        assert_eq!(pointer["version"], 1);
                    }
                    objects.insert(path.to_string(), body);
                    Vec::new()
                } else if path.contains('?') {
                    assert!(path.contains("spaces%2F"));
                    b"<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>"
                        .to_vec()
                } else {
                    if path.ends_with(".enc") {
                        snapshot_verified = true;
                    }
                    objects.get(path).unwrap().clone()
                };
                write!(
                    socket,
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    response.len()
                )
                .unwrap();
                socket.write_all(&response).unwrap();
            }
        });
        store.rebuild(&secret, vec![]).unwrap();
        let folder = store.folder.clone();
        store.select_current().unwrap();
        assert_eq!(store.folder, folder);
        assert!(folder.contains("/spaces/"));
        fixture.join().unwrap();
    }
}

#[cfg(test)]
mod single_transport_tests {
    use super::*;
    use std::{
        io::{BufRead, BufReader, Write},
        net::TcpListener,
    };
    #[test]
    fn conditional_workspace_reads_and_writes() {
        check_object("workspace.enc");
    }
    #[test]
    fn conditional_v3_reads_and_writes() {
        check_object("workspace-v3.enc");
    }
    #[test]
    fn conditional_v4_reads_and_writes() {
        check_object("workspace-v4.enc");
    }
    fn check_object(name: &'static str) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let mut store = S3::new(S3Config {
            endpoint: "https://s3.example.com/bucket".into(),
            region: "region".into(),
            access_key: hash(&rand::random::<[u8; 32]>()),
            secret_key: hash(&rand::random::<[u8; 32]>()),
            prefix: "PocketSSH".into(),
            bucket: String::new(),
        })
        .unwrap();
        store.base = Url::parse(&format!("http://{address}/bucket")).unwrap();
        store.client = Client::builder().no_proxy().build().unwrap();
        let payload = rand::random::<[u8; 32]>().to_vec();
        let expected = payload.clone();
        let fixture = std::thread::spawn(move || {
            for index in 0..6 {
                let (mut socket, _) = listener.accept().unwrap();
                let mut reader = BufReader::new(socket.try_clone().unwrap());
                let mut first = String::new();
                reader.read_line(&mut first).unwrap();
                assert!(first.contains(&format!("/PocketSSH/{name}")));
                if index == 5 {
                    assert!(first.starts_with("HEAD "));
                }
                let mut headers = BTreeMap::new();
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
                    assert_eq!(headers["if-none-match"], "*");
                    assert!(headers["authorization"].contains("host;if-none-match;"));
                    assert_eq!(body, expected);
                }
                if index == 3 || index == 4 {
                    assert_eq!(
                        headers["if-match"],
                        if index == 3 {
                            "\"stale\""
                        } else {
                            "\"current\""
                        }
                    );
                    assert!(headers["authorization"].contains("host;if-match;"));
                }
                let status = if index == 0 {
                    "404 Not Found"
                } else if index == 3 {
                    "412 Precondition Failed"
                } else {
                    "200 OK"
                };
                let body = if index == 2 { expected.clone() } else { vec![] };
                write!(socket,"HTTP/1.1 {status}\r\nETag: \"current\"\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",body.len()).unwrap();
                socket.write_all(&body).unwrap();
            }
        });
        assert!(store.read_named(name).unwrap().is_none());
        store.write_named(name, None, &payload).unwrap();
        let current = store.read_named(name).unwrap().unwrap();
        assert_eq!(current.bytes, payload);
        assert_eq!(
            store
                .write_named(name, Some("\"stale\""), &payload)
                .unwrap_err(),
            "SYNC_CONFLICT"
        );
        store
            .write_named(name, Some(&current.etag), &payload)
            .unwrap();
        assert_eq!(
            store.tag_named(name).unwrap().as_deref(),
            Some("\"current\"")
        );
        fixture.join().unwrap();
    }
}

#[cfg(test)]
mod isolated_s3_workspace_test {
    use super::*;
    use crate::workspace::v4;
    use serde_json::json;

    #[test]
    #[ignore = "requires a loopback TLS S3 service and a pre-created isolated bucket"]
    fn first_push_peer_pull_and_conflicts() {
        let env = |name| std::env::var(name).unwrap();
        let endpoint = env("POCKETSSH_S3_TEST_ENDPOINT");
        let url = Url::parse(&endpoint).unwrap();
        assert!(url
            .host_str()
            .is_some_and(|host| matches!(host, "localhost" | "127.0.0.1")));
        let mut store = S3::new(S3Config {
            endpoint,
            region: "us-east-1".into(),
            access_key: env("POCKETSSH_S3_TEST_ACCESS_KEY"),
            secret_key: env("POCKETSSH_S3_TEST_SECRET_KEY"),
            prefix: format!("isolated-{}", hash(&rand::random::<[u8; 16]>())),
            bucket: env("POCKETSSH_S3_TEST_BUCKET"),
        })
        .unwrap();
        let certificate = std::fs::read(env("POCKETSSH_S3_TEST_CA")).unwrap();
        store.client = Client::builder()
            .no_proxy()
            .add_root_certificate(reqwest::Certificate::from_pem(&certificate).unwrap())
            .build()
            .unwrap();

        let test = json!({"op":"s3_test"});
        assert_eq!(v4::dispatch(&store, &test).unwrap()["count"], 0);
        let password = zeroize::Zeroizing::new(hash(&rand::random::<[u8; 32]>()));
        let mut first = json!({
            "op":"sync","password":password.as_str(),"hosts":[],"postgres":[],
            "authenticators":[],"groups":["Sync"],"notes":[{
                "id":"186CBF82-4443-4465-90FB-28DD3F72976F","title":"Note","group":"Sync",
                "modified":1.0,"revision":"B9ED4AE6-A0F7-4116-A55D-D7EDE309CD55","text":"original"
            }]
        });
        let pushed = v4::dispatch(&store, &first).unwrap();
        assert_eq!(pushed["uploaded"], true);
        assert_eq!(v4::dispatch(&store, &test).unwrap()["count"], 1);
        let mut peer = first.clone();
        peer["notes"] = json!([]);
        peer["groups"] = json!([]);
        let pulled = v4::dispatch(&store, &peer).unwrap();
        assert_eq!(pulled["notes"][0]["text"], "original");
        assert_ne!(pulled["uploaded"], true);

        let original = store.read_named("workspace-v4.enc").unwrap().unwrap();
        let mut rebuild = first.clone();
        rebuild["op"] = json!("sync_rebuild");
        rebuild["confirmed"] = json!(false);
        assert!(v4::dispatch(&store, &rebuild).is_err());
        assert_eq!(
            store.tag_named("workspace-v4.enc").unwrap().unwrap(),
            original.etag
        );

        first["workspaceBaseline"] = pushed["workspaceBaseline"].clone();
        first["notes"][0]["text"] = json!("first edit");
        first["notes"][0]["modified"] = json!(2.0);
        assert_eq!(v4::dispatch(&store, &first).unwrap()["uploaded"], true);
        assert_eq!(
            store
                .write_named("workspace-v4.enc", Some(&original.etag), &original.bytes)
                .unwrap_err(),
            "SYNC_CONFLICT"
        );
        peer["notes"] = pulled["notes"].clone();
        peer["groups"] = pulled["groups"].clone();
        peer["workspaceBaseline"] = pulled["workspaceBaseline"].clone();
        peer["notes"][0]["text"] = json!("second edit");
        peer["notes"][0]["modified"] = json!(3.0);
        let merged = v4::dispatch(&store, &peer).unwrap();
        let texts: std::collections::BTreeSet<_> = merged["notes"]
            .as_array()
            .unwrap()
            .iter()
            .map(|value| value["text"].as_str().unwrap())
            .collect();
        assert_eq!(texts, ["first edit", "second edit"].into_iter().collect());
    }
}
