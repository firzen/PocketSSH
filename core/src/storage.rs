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
    fn put(&self, key: &str, data: &[u8]) -> Result<(), String>;
}
pub struct S3 {
    config: S3Config,
    base: Url,
    client: Client,
    qiniu: bool,
    pub folder: String,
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
    pub fn new(config: S3Config) -> Result<Self, String> {
        let mut base = Url::parse(config.endpoint.trim()).map_err(|_| "Endpoint 无效")?;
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
        let client = Client::builder()
            .connect_timeout(Duration::from_secs(20))
            .timeout(Duration::from_secs(60))
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .map_err(|_| "网络初始化失败")?;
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
    pub fn rebuild(
        &mut self,
        password: &str,
        hosts: Vec<crate::sync::Host>,
        credentials: bool,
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
        let result = crate::sync::synchronize(self, &self.folder, password, hosts, credentials)?;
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
        let headers = format!("host:{host}\nx-amz-content-sha256:{digest}\nx-amz-date:{date}\n");
        let signed = "host;x-amz-content-sha256;x-amz-date";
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
        let response=self.client.request(method,url).header("x-amz-date",date).header("x-amz-content-sha256",digest)
   .header("Authorization",format!("AWS4-HMAC-SHA256 Credential={}/{scope}, SignedHeaders={signed}, Signature={signature}",self.config.access_key)).body(body.to_vec()).send().map_err(|_|"S3 网络请求失败，请检查连接和地址")?;
        let status = response.status();
        if status == reqwest::StatusCode::NOT_FOUND {
            return Err("S3_OBJECT_NOT_FOUND".into());
        }
        if !status.is_success() {
            return Err(format!(
                "S3 请求失败（HTTP {}），请检查地址、Region 和权限",
                status.as_u16()
            ));
        }
        let mut bytes = Vec::new();
        response
            .take((crate::crypto::MAX + 1) as u64)
            .read_to_end(&mut bytes)
            .map_err(|_| "读取 S3 响应失败")?;
        if bytes.len() > crate::crypto::MAX {
            return Err("S3 对象超过 8 MiB".into());
        }
        Ok(bytes)
    }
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
    fn put(&self, key: &str, data: &[u8]) -> Result<(), String> {
        self.request(Method::PUT, key, BTreeMap::new(), data)
            .map(|_| ())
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
        store.rebuild(&secret, vec![], false).unwrap();
        let folder = store.folder.clone();
        store.select_current().unwrap();
        assert_eq!(store.folder, folder);
        assert!(folder.contains("/spaces/"));
        fixture.join().unwrap();
    }
}
