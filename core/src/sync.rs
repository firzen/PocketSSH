use crate::{
    crypto,
    storage::{hash, Objects},
};
use serde::{Deserialize, Serialize};
use serde_json::json;
#[cfg(test)]
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
#[derive(Deserialize, Serialize, Clone, PartialEq, Eq)]
pub struct Host {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    pub name: String,
    pub address: String,
    pub user: String,
    #[serde(default = "port")]
    pub port: u16,
    #[serde(default = "group")]
    pub group: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub credential: Option<Credential>,
}
fn port() -> u16 {
    22
}
fn group() -> String {
    "未分组".into()
}
#[derive(
    Deserialize, Serialize, Clone, PartialEq, Eq, zeroize::Zeroize, zeroize::ZeroizeOnDrop,
)]
pub struct Credential {
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub password: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub pem: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub passphrase: String,
}
impl Host {
    pub fn validate(&self) -> Result<(), String> {
        if self.name.trim().is_empty()
            || self.address.trim().is_empty()
            || self.user.trim().is_empty()
            || self.port == 0
        {
            return Err("主机资料无效".into());
        }
        if let Some(c) = &self.credential {
            if c.pem.len() > 1024 * 1024 {
                return Err("私钥过大".into());
            }
        }
        Ok(())
    }
    pub(crate) fn identity(&self) -> String {
        json!([self.name, self.address, self.user, self.port, self.group]).to_string()
    }
}
#[derive(Deserialize, Serialize)]
struct Snapshot {
    version: u32,
    parents: Vec<String>,
    hosts: Vec<Host>,
}
// Bounded process-only cache. No password, plaintext snapshot or cache key is
// persisted. Evicted plaintext buffers are zeroed, and a random process key
// protects the password-derived cache lookup against offline guessing.
struct DecryptedCache {
    secret: [u8; 32],
    entries: BTreeMap<String, zeroize::Zeroizing<Vec<u8>>>,
    size: usize,
}
impl DecryptedCache {
    fn key(&self, bytes: &[u8], password: &str) -> String {
        use hmac::{Hmac, Mac};
        use sha2::Sha256;
        let mut mac = Hmac::<Sha256>::new_from_slice(&self.secret).unwrap();
        mac.update(password.as_bytes());
        mac.update(&[0]);
        mac.update(hash(bytes).as_bytes());
        format!("{:x}", mac.finalize().into_bytes())
    }
    fn insert(&mut self, key: String, clear: zeroize::Zeroizing<Vec<u8>>) {
        const LIMIT: usize = 32 * 1024 * 1024;
        if clear.len() > LIMIT {
            return;
        }
        while self.size + clear.len() > LIMIT || self.entries.len() >= 256 {
            if let Some((_, old)) = self.entries.pop_first() {
                self.size -= old.len();
            } else {
                break;
            }
        }
        if let Some(old) = self.entries.remove(&key) {
            self.size -= old.len();
        }
        self.size += clear.len();
        self.entries.insert(key, clear);
    }
}
pub(crate) fn decrypt_cached(
    bytes: &[u8],
    password: &str,
) -> Result<zeroize::Zeroizing<Vec<u8>>, String> {
    use std::sync::{Mutex, OnceLock};
    static CACHE: OnceLock<Mutex<DecryptedCache>> = OnceLock::new();
    let cache = CACHE.get_or_init(|| {
        Mutex::new(DecryptedCache {
            secret: rand::random(),
            entries: BTreeMap::new(),
            size: 0,
        })
    });
    let key = {
        let cache = cache.lock().map_err(|_| "解密缓存不可用")?;
        let key = cache.key(bytes, password);
        if let Some(clear) = cache.entries.get(&key) {
            return Ok(clear.clone());
        }
        key
    };
    let clear = crypto::decrypt(bytes, password)?;
    cache
        .lock()
        .map_err(|_| "解密缓存不可用")?
        .insert(key, clear.clone());
    Ok(clear)
}
fn legacy_heads(
    storage: &impl Objects,
    folder: &str,
    password: &str,
) -> Result<(BTreeMap<String, Snapshot>, Vec<String>), String> {
    let mut snapshots = BTreeMap::new();
    let keys = storage.list()?;
    for batch in keys.chunks(4) {
        let objects = storage.get_batch(batch)?;
        if objects.len() != batch.len() {
            return Err("同步快照读取不完整".into());
        }
        for (key, bytes) in batch.iter().zip(objects) {
            let id = hash(&bytes);
            if key != &format!("{folder}{id}.enc") {
                return Err("远端版本摘要不匹配".into());
            }
            let clear = decrypt_cached(&bytes, password)?;
            let snapshot: Snapshot =
                serde_json::from_slice(&clear).map_err(|_| "远端资料格式无效")?;
            if snapshot.version != 1 {
                return Err("不支持的资料版本".into());
            }
            for host in &snapshot.hosts {
                host.validate()?;
            }
            snapshots.insert(id, snapshot);
        }
    }
    let mut parents = BTreeSet::new();
    for data in snapshots.values() {
        for id in &data.parents {
            if !snapshots.contains_key(id) {
                return Err("远端版本链不完整".into());
            }
            parents.insert(id.clone());
        }
    }
    let heads: Vec<_> = snapshots
        .keys()
        .filter(|id| !parents.contains(*id))
        .cloned()
        .collect();
    if !snapshots.is_empty() && heads.is_empty() {
        return Err("远端版本链无有效末端".into());
    }
    Ok((snapshots, heads))
}
pub fn read_legacy_hosts(
    storage: &impl Objects,
    folder: &str,
    password: &str,
) -> Result<Vec<Host>, String> {
    let (snapshots, heads) = legacy_heads(storage, folder, password)?;
    let mut hosts = BTreeMap::new();
    for id in heads {
        for host in &snapshots[&id].hosts {
            hosts.insert(host.identity(), host.clone());
        }
    }
    Ok(hosts.into_values().collect())
}
#[cfg(test)]
pub fn synchronize(
    storage: &impl Objects,
    folder: &str,
    password: &str,
    local: Vec<Host>,
    baseline: Option<Vec<Host>>,
) -> Result<Value, String> {
    if password.chars().count() < 6 {
        return Err("请自行输入至少 6 个字符的加密密码".into());
    }
    let (snapshots, heads) = legacy_heads(storage, folder, password)?;
    // One record per host. Local changes since the last successful sync win;
    // unchanged local records follow the cloud, including deletions.
    let index = |hosts: Vec<Host>| -> Result<BTreeMap<String, Host>, String> {
        let mut unique = BTreeMap::new();
        for host in hosts {
            host.validate()?;
            unique.insert(host.identity(), host);
        }
        Ok(unique)
    };
    let mut merged = index(
        heads
            .iter()
            .flat_map(|id| snapshots[id].hosts.iter().cloned())
            .collect(),
    )?;
    let local = index(local)?;
    if let Some(baseline) = baseline {
        let baseline = index(baseline)?;
        let keys: BTreeSet<_> = baseline.keys().chain(local.keys()).cloned().collect();
        for key in keys {
            if local.get(&key) != baseline.get(&key) {
                if let Some(host) = local.get(&key) {
                    merged.insert(key, host.clone());
                } else {
                    merged.remove(&key);
                }
            }
        }
    } else {
        merged.extend(local);
    }
    let result: Vec<Host> = merged.into_values().collect();
    let upload = result.clone();
    if heads.len() == 1 {
        let old = &snapshots[&heads[0]].hosts;
        let normalize = |hosts: &Vec<Host>| {
            let mut items: Vec<_> = hosts
                .iter()
                .map(|h| serde_json::to_string(h).unwrap_or_default())
                .collect();
            items.sort();
            items
        };
        if normalize(old) == normalize(&upload) {
            return Ok(json!({"hosts":result,"uploaded":false}));
        }
    }
    let clear = zeroize::Zeroizing::new(
        serde_json::to_vec(&Snapshot {
            version: 1,
            parents: heads,
            hosts: upload,
        })
        .map_err(|_| "序列化失败")?,
    );
    let bytes = crypto::encrypt(&clear, password)?;
    if bytes.len() > crypto::MAX {
        return Err("加密后资料超过 8 MiB".into());
    }
    let id = hash(&bytes);
    let key = format!("{folder}{id}.enc");
    storage.put(&key, &bytes)?;
    if hash(&storage.get(&key)?) != id {
        return Err("上传后读回校验失败".into());
    }
    Ok(json!({"hosts":result,"uploaded":true}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{engine::general_purpose::STANDARD, Engine};
    use std::{cell::RefCell, collections::BTreeMap};
    #[derive(Default)]
    struct Memory {
        objects: RefCell<BTreeMap<String, Vec<u8>>>,
        broken_read: RefCell<bool>,
    }
    impl Objects for Memory {
        fn list(&self) -> Result<Vec<String>, String> {
            Ok(self.objects.borrow().keys().cloned().collect())
        }
        fn get(&self, key: &str) -> Result<Vec<u8>, String> {
            if *self.broken_read.borrow() {
                Err("读取失败".into())
            } else {
                self.objects
                    .borrow()
                    .get(key)
                    .cloned()
                    .ok_or("对象不存在".into())
            }
        }
        fn put(&self, key: &str, data: &[u8]) -> Result<(), String> {
            self.objects.borrow_mut().insert(key.into(), data.into());
            Ok(())
        }
    }
    #[test]
    fn decrypted_cache_preserves_password_and_tamper_checks() {
        let password = random();
        let clear = rand::random::<[u8; 32]>();
        let encrypted = crypto::encrypt(&clear, &password).unwrap();
        let start = std::time::Instant::now();
        assert_eq!(&*decrypt_cached(&encrypted, &password).unwrap(), &clear);
        let cold = start.elapsed();
        let start = std::time::Instant::now();
        for _ in 0..10 {
            assert_eq!(&*decrypt_cached(&encrypted, &password).unwrap(), &clear);
        }
        let warm = start.elapsed();
        assert!(decrypt_cached(&encrypted, &random()).is_err());
        let mut corrupt = encrypted;
        let last = corrupt.len() - 1;
        corrupt[last] ^= 1;
        assert!(decrypt_cached(&corrupt, &password).is_err());
        eprintln!(
            "Authenticated decrypt: cold {:?}, 10 cached reads {:?}",
            cold, warm
        );
    }
    fn random() -> String {
        STANDARD.encode(rand::random::<[u8; 24]>())
    }
    fn host(name: &str) -> Host {
        Host {
            id: None,
            name: name.into(),
            address: "192.0.2.1".into(),
            user: "tester".into(),
            port: 22,
            group: "分组".into(),
            credential: Some(Credential {
                password: random(),
                pem: String::new(),
                passphrase: String::new(),
            }),
        }
    }
    #[test]
    fn minimum_password_length_is_six_characters() {
        let generated = random();
        let store = Memory::default();
        assert!(synchronize(&store, "versions/", &generated[..5], vec![], None).is_err());
        assert!(store.objects.borrow().is_empty());
        assert!(synchronize(&store, "versions/", &generated[..6], vec![], None).is_ok());
    }
    #[test]
    fn concurrent_branches_credentials_and_retry() {
        let password = random();
        let one = Memory::default();
        let two = Memory::default();
        let first = host("one");
        let second = host("two");
        synchronize(&one, "versions/", &password, vec![first.clone()], None).unwrap();
        synchronize(&two, "versions/", &password, vec![second.clone()], None).unwrap();
        one.objects
            .borrow_mut()
            .extend(two.objects.borrow().clone());
        let merged = synchronize(&one, "versions/", &password, vec![], None).unwrap();
        assert_eq!(merged["hosts"].as_array().unwrap().len(), 2);
        let count = one.objects.borrow().len();
        let hosts: Vec<Host> = serde_json::from_value(merged["hosts"].clone()).unwrap();
        assert_eq!(
            synchronize(&one, "versions/", &password, hosts, None).unwrap()["uploaded"],
            false
        );
        assert_eq!(one.objects.borrow().len(), count);
        assert!(synchronize(&one, "versions/", &random(), vec![], None).is_err());
        assert_eq!(one.objects.borrow().len(), count);
        let plain = Memory::default();
        synchronize(&plain, "versions/", &password, vec![first], None).unwrap();
        let bytes = plain.objects.borrow().values().next().unwrap().clone();
        let clear = crypto::decrypt(&bytes, &password).unwrap();
        let snap: Snapshot = serde_json::from_slice(&clear).unwrap();
        assert!(snap.hosts[0].credential.is_some());
    }
    #[test]
    fn conflicting_credentials_use_one_record_and_corruption_fails() {
        let password = random();
        let store = Memory::default();
        let first = host("same");
        let second = host("same");
        let result = synchronize(
            &store,
            "versions/",
            &password,
            vec![first, second.clone()],
            None,
        )
        .unwrap();
        assert_eq!(result["hosts"].as_array().unwrap().len(), 1);
        assert!(serde_json::from_value::<Vec<Host>>(result["hosts"].clone()).unwrap()[0] == second);
        let key = store.objects.borrow().keys().next().unwrap().clone();
        store.objects.borrow_mut().get_mut(&key).unwrap()[30] ^= 1;
        assert!(synchronize(&store, "versions/", &password, vec![], None).is_err());
        assert_eq!(store.objects.borrow().len(), 1);
    }
    #[test]
    fn missing_parent_and_failed_readback_fail_closed() {
        let password = random();
        let store = Memory::default();
        let bytes = crypto::encrypt(
            &serde_json::to_vec(&Snapshot {
                version: 1,
                parents: vec!["absent".into()],
                hosts: vec![host("one")],
            })
            .unwrap(),
            &password,
        )
        .unwrap();
        store
            .put(&format!("versions/{}.enc", hash(&bytes)), &bytes)
            .unwrap();
        assert!(synchronize(&store, "versions/", &password, vec![], None).is_err());
        let uncertain = Memory::default();
        *uncertain.broken_read.borrow_mut() = true;
        let local = host("retry");
        assert!(synchronize(
            &uncertain,
            "versions/",
            &password,
            vec![local.clone()],
            None
        )
        .is_err());
        assert_eq!(uncertain.objects.borrow().len(), 1);
        *uncertain.broken_read.borrow_mut() = false;
        assert_eq!(
            synchronize(&uncertain, "versions/", &password, vec![local], None).unwrap()["uploaded"],
            false
        );
        assert_eq!(uncertain.objects.borrow().len(), 1);
    }
    #[test]
    fn edits_deletions_and_credentials_converge() {
        let password = random();
        let store = Memory::default();
        let original = host("same");
        let baseline = vec![original.clone()];
        synchronize(&store, "versions/", &password, baseline.clone(), None).unwrap();
        let changed = host("same");
        let result = synchronize(
            &store,
            "versions/",
            &password,
            vec![changed.clone()],
            Some(baseline.clone()),
        )
        .unwrap();
        let hosts: Vec<Host> = serde_json::from_value(result["hosts"].clone()).unwrap();
        assert!(hosts == vec![changed.clone()]);
        let downloaded = synchronize(
            &store,
            "versions/",
            &password,
            baseline.clone(),
            Some(baseline),
        )
        .unwrap();
        assert!(serde_json::from_value::<Vec<Host>>(downloaded["hosts"].clone()).unwrap() == hosts);
        let deleted =
            synchronize(&store, "versions/", &password, vec![], Some(hosts.clone())).unwrap();
        assert_eq!(deleted["hosts"], json!([]));
        let downloaded =
            synchronize(&store, "versions/", &password, hosts.clone(), Some(hosts)).unwrap();
        assert_eq!(downloaded["hosts"], json!([]));
        assert_eq!(downloaded["uploaded"], false);
    }
}
