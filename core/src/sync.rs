use crate::{
    crypto,
    storage::{hash, Objects},
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
#[derive(Deserialize, Serialize, Clone, PartialEq, Eq)]
pub struct Host {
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
    fn identity(&self) -> String {
        json!([self.name, self.address, self.user, self.port, self.group]).to_string()
    }
}
#[derive(Deserialize, Serialize)]
struct Snapshot {
    version: u32,
    parents: Vec<String>,
    hosts: Vec<Host>,
}
pub fn synchronize(
    storage: &impl Objects,
    folder: &str,
    password: &str,
    local: Vec<Host>,
    credentials: bool,
) -> Result<Value, String> {
    if password.chars().count() < 6 {
        return Err("请自行输入至少 6 个字符的加密密码".into());
    }
    let mut snapshots = BTreeMap::new();
    for key in storage.list()? {
        let bytes = storage.get(&key)?;
        let id = hash(&bytes);
        if key != format!("{folder}{id}.enc") {
            return Err("远端版本摘要不匹配".into());
        }
        let clear = crypto::decrypt(&bytes, password)?;
        let snapshot: Snapshot = serde_json::from_slice(&clear).map_err(|_| "远端资料格式无效")?;
        if snapshot.version != 1 {
            return Err("不支持的资料版本".into());
        }
        for host in &snapshot.hosts {
            host.validate()?;
        }
        snapshots.insert(id, snapshot);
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
    let mut merged: BTreeMap<String, Host> = BTreeMap::new();
    for host in heads
        .iter()
        .flat_map(|id| snapshots[id].hosts.iter())
        .cloned()
        .chain(local)
    {
        host.validate()?;
        merged.insert(
            serde_json::to_string(&host).map_err(|_| "序列化失败")?,
            host,
        );
    }
    let with_credentials: BTreeSet<_> = merged
        .values()
        .filter(|h| h.credential.is_some())
        .map(Host::identity)
        .collect();
    let result: Vec<_> = merged
        .into_values()
        .filter(|h| h.credential.is_some() || !with_credentials.contains(&h.identity()))
        .collect();
    let upload: Vec<_> = result
        .iter()
        .cloned()
        .map(|mut h| {
            if !credentials {
                h.credential = None;
            }
            h
        })
        .collect();
    let mut unique = BTreeMap::new();
    for h in upload {
        unique.insert(serde_json::to_string(&h).map_err(|_| "序列化失败")?, h);
    }
    let upload: Vec<_> = unique.into_values().collect();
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
    fn random() -> String {
        STANDARD.encode(rand::random::<[u8; 24]>())
    }
    fn host(name: &str) -> Host {
        Host {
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
        assert!(synchronize(&store, "versions/", &generated[..5], vec![], false).is_err());
        assert!(store.objects.borrow().is_empty());
        assert!(synchronize(&store, "versions/", &generated[..6], vec![], false).is_ok());
    }
    #[test]
    fn concurrent_branches_credentials_and_retry() {
        let password = random();
        let one = Memory::default();
        let two = Memory::default();
        let first = host("one");
        let second = host("two");
        synchronize(&one, "versions/", &password, vec![first.clone()], true).unwrap();
        synchronize(&two, "versions/", &password, vec![second.clone()], true).unwrap();
        one.objects
            .borrow_mut()
            .extend(two.objects.borrow().clone());
        let merged = synchronize(&one, "versions/", &password, vec![], true).unwrap();
        assert_eq!(merged["hosts"].as_array().unwrap().len(), 2);
        let count = one.objects.borrow().len();
        let hosts: Vec<Host> = serde_json::from_value(merged["hosts"].clone()).unwrap();
        assert_eq!(
            synchronize(&one, "versions/", &password, hosts, true).unwrap()["uploaded"],
            false
        );
        assert_eq!(one.objects.borrow().len(), count);
        assert!(synchronize(&one, "versions/", &random(), vec![], true).is_err());
        assert_eq!(one.objects.borrow().len(), count);
        let plain = Memory::default();
        synchronize(&plain, "versions/", &password, vec![first], false).unwrap();
        let bytes = plain.objects.borrow().values().next().unwrap().clone();
        let clear = crypto::decrypt(&bytes, &password).unwrap();
        let snap: Snapshot = serde_json::from_slice(&clear).unwrap();
        assert!(snap.hosts[0].credential.is_none());
    }
    #[test]
    fn conflicting_credentials_and_corruption_are_not_discarded() {
        let password = random();
        let store = Memory::default();
        let first = host("same");
        let second = host("same");
        let result =
            synchronize(&store, "versions/", &password, vec![first, second], true).unwrap();
        assert_eq!(result["hosts"].as_array().unwrap().len(), 2);
        let key = store.objects.borrow().keys().next().unwrap().clone();
        store.objects.borrow_mut().get_mut(&key).unwrap()[30] ^= 1;
        assert!(synchronize(&store, "versions/", &password, vec![], true).is_err());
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
        assert!(synchronize(&store, "versions/", &password, vec![], true).is_err());
        let uncertain = Memory::default();
        *uncertain.broken_read.borrow_mut() = true;
        let local = host("retry");
        assert!(synchronize(
            &uncertain,
            "versions/",
            &password,
            vec![local.clone()],
            true
        )
        .is_err());
        assert_eq!(uncertain.objects.borrow().len(), 1);
        *uncertain.broken_read.borrow_mut() = false;
        assert_eq!(
            synchronize(&uncertain, "versions/", &password, vec![local], true).unwrap()["uploaded"],
            false
        );
        assert_eq!(uncertain.objects.borrow().len(), 1);
    }
}
