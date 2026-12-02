//! One encrypted cloud workspace, merged against the last successful local baseline.
use crate::{crypto, storage::hash, sync::Host};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
pub struct Current {
    pub etag: String,
    pub bytes: Vec<u8>,
}
pub trait Store {
    fn read_current(&self) -> Result<Option<Current>, String>;
    fn write_current(&self, etag: Option<&str>, bytes: &[u8]) -> Result<(), String>;
    fn legacy_hosts(&mut self, password: &str) -> Result<Vec<Host>, String>;
}
#[derive(Serialize, Deserialize)]
struct Workspace {
    format: String,
    hosts: Vec<Host>,
}
fn indexed(hosts: Vec<Host>) -> Result<BTreeMap<String, Host>, String> {
    let mut result = BTreeMap::new();
    for host in hosts {
        host.validate()?;
        result.insert(host.identity(), host);
    }
    Ok(result)
}
fn merge(
    cloud: Vec<Host>,
    local: Vec<Host>,
    baseline: Option<Vec<Host>>,
) -> Result<Vec<Host>, String> {
    let mut cloud = indexed(cloud)?;
    let local = indexed(local)?;
    if let Some(baseline) = baseline {
        let baseline = indexed(baseline)?;
        let keys: BTreeSet<_> = baseline.keys().chain(local.keys()).cloned().collect();
        for key in keys {
            if local.get(&key) != baseline.get(&key) {
                if let Some(host) = local.get(&key) {
                    cloud.insert(key, host.clone());
                } else {
                    cloud.remove(&key);
                }
            }
        }
    } else {
        cloud.extend(local);
    }
    Ok(cloud.into_values().collect())
}
fn decode(bytes: &[u8], password: &str) -> Result<Vec<Host>, String> {
    let clear = crate::sync::decrypt_cached(bytes, password)?;
    let workspace: Workspace = serde_json::from_slice(&clear).map_err(|_| "云端资料格式无效")?;
    if workspace.format != "PocketSSHWorkspace:1" {
        return Err("不支持的资料版本".into());
    }
    Ok(indexed(workspace.hosts)?.into_values().collect())
}
pub fn synchronize(
    store: &mut impl Store,
    password: &str,
    local: Vec<Host>,
    baseline: Option<Vec<Host>>,
    rebuild: bool,
) -> Result<Value, String> {
    if password.chars().count() < 6 {
        return Err("请输入至少 6 个字符的加密密码".into());
    }
    let local: Vec<_> = indexed(local)?.into_values().collect();
    let mut legacy = None;
    for _ in 0..3 {
        let current = match store.read_current() {
            Err(error) if error == "SYNC_CONFLICT" => continue,
            result => result?,
        };
        let cloud = if rebuild {
            vec![]
        } else if let Some(current) = &current {
            decode(&current.bytes, password)?
        } else {
            if legacy.is_none() {
                legacy = Some(store.legacy_hosts(password)?);
            }
            legacy.clone().unwrap()
        };
        let result = if rebuild {
            local.clone()
        } else {
            let base = if current.is_none() && cloud.is_empty() {
                None
            } else {
                baseline.clone()
            };
            merge(cloud.clone(), local.clone(), base)?
        };
        if !rebuild && current.is_some() && result == cloud {
            return Ok(json!({"hosts":result,"uploaded":false}));
        }
        let clear = zeroize::Zeroizing::new(
            serde_json::to_vec(&Workspace {
                format: "PocketSSHWorkspace:1".into(),
                hosts: result.clone(),
            })
            .map_err(|_| "序列化失败")?,
        );
        let bytes = crypto::encrypt(&clear, password)?;
        if bytes.len() > crypto::MAX {
            return Err("加密后资料超过 8 MiB".into());
        }
        match store.write_current(current.as_ref().map(|value| value.etag.as_str()), &bytes) {
            Err(error) if error == "SYNC_CONFLICT" => continue,
            other => other?,
        }
        match store.read_current() {
            Ok(Some(verified)) if hash(&verified.bytes) == hash(&bytes) => {
                return Ok(json!({"hosts":result,"uploaded":true}))
            }
            Ok(Some(_)) | Err(_) => return Err("上传后云端资料已变化或读回失败，请重新同步".into()),
            Ok(None) => return Err("上传后读回校验失败".into()),
        }
    }
    Err("云端资料持续被其他设备修改，请稍后同步".into())
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::{Cell, RefCell};
    #[derive(Default)]
    struct Memory {
        data: RefCell<Option<Vec<u8>>>,
        writes: Cell<usize>,
        reads: Cell<usize>,
        legacy: Vec<Host>,
        race: RefCell<Option<Vec<u8>>>,
        always_conflict: Cell<bool>,
    }
    impl Store for Memory {
        fn read_current(&self) -> Result<Option<Current>, String> {
            self.reads.set(self.reads.get() + 1);
            Ok(self.data.borrow().as_ref().map(|bytes| Current {
                etag: hash(bytes),
                bytes: bytes.clone(),
            }))
        }
        fn write_current(&self, etag: Option<&str>, bytes: &[u8]) -> Result<(), String> {
            if let Some(race) = self.race.borrow_mut().take() {
                *self.data.borrow_mut() = Some(race);
            }
            if self.always_conflict.get()
                || self
                    .data
                    .borrow()
                    .as_ref()
                    .map(|value| hash(value))
                    .as_deref()
                    != etag
            {
                return Err("SYNC_CONFLICT".into());
            }
            *self.data.borrow_mut() = Some(bytes.into());
            self.writes.set(self.writes.get() + 1);
            Ok(())
        }
        fn legacy_hosts(&mut self, _: &str) -> Result<Vec<Host>, String> {
            Ok(self.legacy.clone())
        }
    }
    fn host(name: &str) -> Host {
        Host {
            name: name.into(),
            address: "192.0.2.1".into(),
            user: "user".into(),
            port: 22,
            group: "group".into(),
            credential: None,
        }
    }
    fn encrypted(hosts: Vec<Host>, password: &str) -> Vec<u8> {
        crypto::encrypt(
            &serde_json::to_vec(&Workspace {
                format: "PocketSSHWorkspace:1".into(),
                hosts,
            })
            .unwrap(),
            password,
        )
        .unwrap()
    }
    #[test]
    fn migration_no_change_edit_delete_and_wrong_password() {
        let password = hash(&rand::random::<[u8; 32]>());
        let mut store = Memory {
            legacy: vec![host("legacy")],
            ..Default::default()
        };
        let result = synchronize(&mut store, &password, vec![host("local")], None, false).unwrap();
        let baseline: Vec<Host> = serde_json::from_value(result["hosts"].clone()).unwrap();
        assert_eq!(baseline.len(), 2);
        let writes = store.writes.get();
        store.reads.set(0);
        assert_eq!(
            synchronize(
                &mut store,
                &password,
                baseline.clone(),
                Some(baseline.clone()),
                false
            )
            .unwrap()["uploaded"],
            false
        );
        assert_eq!(store.reads.get(), 1);
        assert_eq!(store.writes.get(), writes);
        let result = synchronize(
            &mut store,
            &password,
            vec![host("local")],
            Some(baseline),
            false,
        )
        .unwrap();
        assert_eq!(result["hosts"].as_array().unwrap().len(), 1);
        let before = store.data.borrow().clone();
        assert!(synchronize(&mut store, "wrong-password", vec![], None, false).is_err());
        assert_eq!(*store.data.borrow(), before);
    }
    #[test]
    fn concurrent_change_remerges_and_exhaustion_preserves_cloud() {
        let password = hash(&rand::random::<[u8; 32]>());
        let baseline = vec![host("base")];
        let mut store = Memory {
            data: RefCell::new(Some(encrypted(baseline.clone(), &password))),
            race: RefCell::new(Some(encrypted(
                vec![host("base"), host("other-device")],
                &password,
            ))),
            ..Default::default()
        };
        let result = synchronize(
            &mut store,
            &password,
            vec![host("base"), host("local")],
            Some(baseline),
            false,
        )
        .unwrap();
        assert_eq!(result["hosts"].as_array().unwrap().len(), 3);
        let before = store.data.borrow().clone();
        store.always_conflict.set(true);
        assert!(synchronize(&mut store, &password, vec![host("later")], None, false).is_err());
        assert_eq!(*store.data.borrow(), before);
    }
    #[test]
    fn confirmed_rebuild_replaces_without_old_password() {
        let password = hash(&rand::random::<[u8; 32]>());
        let mut store = Memory {
            data: RefCell::new(Some(encrypted(vec![host("old")], &password))),
            ..Default::default()
        };
        assert!(synchronize(&mut store, "new-password", vec![host("new")], None, true).is_ok());
        assert_eq!(
            decode(store.data.borrow().as_ref().unwrap(), "new-password").unwrap()[0].name,
            "new"
        );
    }
}
