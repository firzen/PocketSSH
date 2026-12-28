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
    #[serde(default, skip_serializing_if = "Option::is_none")]
    postgres: Option<Vec<Value>>,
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
fn decode(bytes: &[u8], password: &str) -> Result<Workspace, String> {
    let clear = crate::sync::decrypt_cached(bytes, password)?;
    let workspace: Workspace = serde_json::from_slice(&clear).map_err(|_| "云端资料格式无效")?;
    if !matches!(
        workspace.format.as_str(),
        "PocketSSHWorkspace:1" | "PocketSSHWorkspace:2"
    ) {
        return Err("不支持的资料版本".into());
    }
    Ok(workspace)
}
fn profile_index(profiles: Vec<Value>) -> Result<BTreeMap<String, Value>, String> {
    let mut result = BTreeMap::new();
    for profile in profiles {
        let required = ["name", "host", "user", "database"];
        if required.iter().any(|key| {
            profile[*key]
                .as_str()
                .is_none_or(|value| value.trim().is_empty())
        }) || !profile["port"]
            .as_u64()
            .is_some_and(|port| (1..=65535).contains(&port))
            || !matches!(profile["tls"].as_str(), Some("verify-full" | "disable"))
            || !profile["group"].is_string()
            || ["password", "ca", "sshHostID"]
                .iter()
                .any(|key| !profile[*key].is_string() && !profile[*key].is_null())
        {
            return Err("数据库连接资料无效".into());
        }
        let id = profile["id"]
            .as_str()
            .filter(|id| !id.is_empty())
            .ok_or("数据库连接资料无效")?
            .to_owned();
        if result.insert(id, profile).is_some() {
            return Err("数据库连接 ID 重复".into());
        }
    }
    Ok(result)
}
fn merge_profiles(
    cloud: Vec<Value>,
    local: Vec<Value>,
    baseline: Option<Vec<Value>>,
) -> Result<Vec<Value>, String> {
    let mut cloud = profile_index(cloud)?;
    let local = profile_index(local)?;
    if let Some(baseline) = baseline {
        let baseline = profile_index(baseline)?;
        for id in baseline.keys().chain(local.keys()).collect::<BTreeSet<_>>() {
            if local.get(id) != baseline.get(id) {
                if let Some(value) = local.get(id) {
                    cloud.insert(id.clone(), value.clone());
                } else {
                    cloud.remove(id);
                }
            }
        }
    } else {
        cloud.extend(local);
    }
    Ok(cloud.into_values().collect())
}
#[cfg(test)]
fn synchronize(
    store: &mut impl Store,
    password: &str,
    local: Vec<Host>,
    baseline: Option<Vec<Host>>,
    rebuild: bool,
) -> Result<Value, String> {
    synchronize_workspace(store, password, local, baseline, rebuild, None, None)
}
pub fn synchronize_workspace(
    store: &mut impl Store,
    password: &str,
    local: Vec<Host>,
    baseline: Option<Vec<Host>>,
    rebuild: bool,
    profiles: Option<Vec<Value>>,
    profile_baseline: Option<Vec<Value>>,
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
        let existing = if !rebuild {
            current
                .as_ref()
                .map(|snapshot| decode(&snapshot.bytes, password))
                .transpose()?
        } else {
            None
        };
        let cloud_profiles = existing
            .as_ref()
            .and_then(|workspace| workspace.postgres.clone());
        if profiles.is_none() && cloud_profiles.is_some() {
            return Err("此同步空间包含 PostgreSQL 连接，请使用支持该功能的客户端".into());
        }
        let merged_profiles = profiles
            .as_ref()
            .map(|local| {
                merge_profiles(
                    cloud_profiles.clone().unwrap_or_default(),
                    local.clone(),
                    profile_baseline.clone(),
                )
            })
            .transpose()?;
        let stored_profiles = merged_profiles
            .clone()
            .filter(|items| !items.is_empty() || cloud_profiles.is_some());
        let cloud = if rebuild {
            vec![]
        } else if let Some(workspace) = existing {
            indexed(workspace.hosts)?.into_values().collect()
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
        if !rebuild && current.is_some() && result == cloud && stored_profiles == cloud_profiles {
            return Ok(json!({"hosts":result,"postgres":merged_profiles,"uploaded":false}));
        }
        let clear = zeroize::Zeroizing::new(
            serde_json::to_vec(&Workspace {
                format: if stored_profiles.is_some() {
                    "PocketSSHWorkspace:2"
                } else {
                    "PocketSSHWorkspace:1"
                }
                .into(),
                hosts: result.clone(),
                postgres: stored_profiles,
            })
            .map_err(|_| "序列化失败")?,
        );
        let bytes = crypto::encrypt(&clear, password)?;
        if bytes.len() > crypto::MAX {
            return Err("加密后资料超过 32 MiB".into());
        }
        match store.write_current(current.as_ref().map(|value| value.etag.as_str()), &bytes) {
            Err(error) if error == "SYNC_CONFLICT" => continue,
            other => other?,
        }
        match store.read_current() {
            Ok(Some(verified)) if hash(&verified.bytes) == hash(&bytes) => {
                return Ok(json!({"hosts":result,"postgres":merged_profiles,"uploaded":true}))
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
    #[test]
    fn encrypted_postgres_profiles_merge_and_preserve_host_references() {
        let mut store = Memory::default();
        let password = "test-workspace-password";
        let mut host = host("ssh");
        let ssh_id = "147139cf-7e4f-4f4a-a233-2ab728bbd48a";
        host.id = Some(ssh_id.into());
        synchronize(&mut store, password, vec![host.clone()], None, false).unwrap();
        let profile = json!({
            "id": "fd74157b-136e-4e31-b35b-dd23ec59ff76",
            "name":"database","group":"","host":"localhost","port":5432,
            "user":"postgres","database":"postgres","tls":"verify-full","sshHostID":ssh_id
        });
        let result = synchronize_workspace(
            &mut store,
            password,
            vec![host.clone()],
            None,
            false,
            Some(vec![profile.clone()]),
            None,
        )
        .unwrap();
        assert_eq!(result["postgres"], json!([profile.clone()]));
        let snapshot = decode(store.data.borrow().as_ref().unwrap(), password).unwrap();
        assert_eq!(snapshot.format, "PocketSSHWorkspace:2");
        assert_eq!(snapshot.hosts[0].id.as_deref(), Some(ssh_id));
        assert!(synchronize(&mut store, password, vec![], None, false).is_err());
        let result = synchronize_workspace(
            &mut store,
            password,
            vec![host],
            None,
            false,
            Some(vec![]),
            Some(vec![profile]),
        )
        .unwrap();
        assert_eq!(result["postgres"], json!([]));
    }

    fn host(name: &str) -> Host {
        Host {
            id: None,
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
                postgres: None,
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
            decode(store.data.borrow().as_ref().unwrap(), "new-password")
                .unwrap()
                .hosts[0]
                .name,
            "new"
        );
    }
}
