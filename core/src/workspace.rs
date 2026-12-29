//! Shared merge, validation, V3 migration and V4 incremental transfers.
pub mod v4;
use crate::{crypto, single::Current, storage::hash, sync::Host};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap as Map, BTreeSet as Set};
use zeroize::Zeroizing;

const FILE: &str = "workspace-v3.enc";
const INVALID: &str = "工作区资料无效，未覆盖原资料";
const UPGRADE: &str = "工作区包含新版格式，请升级 PocketSSH 后再同步";

pub trait BlobStore: Object {
    fn index_tag(&self) -> Result<Option<String>, String>;
    fn publish(&self, etag: Option<&str>, bytes: &[u8]) -> Result<(), String>;
    fn delete_blob(&self, name: &str) -> Result<(), String>;
    fn get_blob(&self, name: &str) -> Result<Option<Current>, String>;
    fn create_blob(&self, name: &str, bytes: &[u8]) -> Result<bool, String>;
}

// Immutable ciphertext, addressed by its digest. Only the encrypted workspace has the keys.
pub fn transfer(store: &impl BlobStore, request: &Value) -> Result<Value, String> {
    use base64::{engine::general_purpose::STANDARD as B64, Engine};
    let id = request["attachment"].as_str().ok_or(INVALID)?;
    if id.len() != 64 || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(INVALID.into());
    }
    let v4 = request["workspaceVersion"] == 4;
    let name = if v4 {
        format!("v4-attachment-{id}.enc")
    } else {
        format!("attachment-{id}.enc")
    };
    if request["remove"] == true {
        if v4 {
            return v4::remove_attachment(store, id, request["password"].as_str().ok_or(INVALID)?);
        }
        // Never trust a stale device's local reference count. Check the latest authenticated
        // workspace, including conflict copies, immediately before removing this immutable blob.
        let current = store.read()?.ok_or(INVALID)?;
        let plain = crypto::decrypt(&current.bytes, request["password"].as_str().ok_or(INVALID)?)?;
        let snapshot: Snapshot = serde_json::from_slice(&plain).map_err(|_| UPGRADE)?;
        snapshot.output()?;
        if snapshot.attachment_ids().contains(id)
            || snapshot.items.iter().any(|i| {
                i.kind == "markdown"
                    && i.data["text"]
                        .as_str()
                        .is_some_and(|s| s.contains(&format!("attachment://{id}")))
            })
        {
            return Ok(json!({"retained":true}));
        }
        match store.delete_blob(&name) {
            Err(e) if e == "S3_OBJECT_NOT_FOUND" => (),
            result => result?,
        }
        return Ok(json!({"removed":true}));
    }
    if let Some(input) = request.get("ciphertext") {
        let bytes = B64
            .decode(input.as_str().ok_or(INVALID)?)
            .map_err(|_| INVALID)?;
        if bytes.len() > crypto::MAX || hash(&bytes) != id {
            return Err(INVALID.into());
        }
        v4::verify_blob(store, &name, &bytes)?;
        return Ok(json!({"verified":true}));
    }
    let stored = store.get_blob(&name)?.ok_or("附件缺失或损坏")?;
    if hash(&stored.bytes) != id {
        return Err("附件缺失或损坏".into());
    }
    Ok(json!({"ciphertext":B64.encode(stored.bytes)}))
}

pub trait Object {
    fn read(&self) -> Result<Option<Current>, String>;
    fn write(&self, etag: Option<&str>, bytes: &[u8]) -> Result<(), String>;
}
macro_rules! object {
    ($ty:ty) => {
        impl BlobStore for $ty {
            fn index_tag(&self) -> Result<Option<String>, String> {
                self.tag_named(v4::INDEX)
            }
            fn publish(&self, etag: Option<&str>, bytes: &[u8]) -> Result<(), String> {
                self.write_named(v4::INDEX, etag, bytes)
            }
            fn delete_blob(&self, name: &str) -> Result<(), String> {
                self.delete_attachment(name)
            }
            fn get_blob(&self, name: &str) -> Result<Option<Current>, String> {
                self.read_named(name)
            }
            fn create_blob(&self, name: &str, bytes: &[u8]) -> Result<bool, String> {
                self.write_checked(name, None, bytes)
            }
        }
        impl Object for $ty {
            fn read(&self) -> Result<Option<Current>, String> {
                self.read_named(FILE)
            }
            fn write(&self, etag: Option<&str>, bytes: &[u8]) -> Result<(), String> {
                self.write_named(FILE, etag, bytes)
            }
        }
    };
}
object!(crate::storage::S3);
object!(crate::onedrive::OneDrive);

#[derive(Clone, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Item {
    id: String,
    #[serde(rename = "type")]
    kind: String,
    version: u32,
    group_id: String,
    name: String,
    data: Value,
    revision: String,
}
#[derive(Clone, Deserialize, Serialize, PartialEq)]
#[serde(deny_unknown_fields)]
struct Group {
    id: String,
    name: String,
    order: usize,
}
#[derive(Clone, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Snapshot {
    format: String,
    version: u32,
    min_reader_version: u32,
    min_writer_version: u32,
    types: Map<String, u32>,
    groups: Vec<Group>,
    items: Vec<Item>,
    deleted: Map<String, i64>,
}
#[derive(Clone, Default, Serialize, Deserialize)]
struct Baseline {
    items: Map<String, String>,
    groups: Set<String>,
    #[serde(skip)]
    deletions: Map<String, Set<String>>,
}
fn uuid(seed: &str) -> String {
    let h = hash(seed.as_bytes());
    format!(
        "{}-{}-8{}-a{}-{}",
        &h[..8],
        &h[8..12],
        &h[13..16],
        &h[17..20],
        &h[20..32]
    )
    .to_uppercase()
}
fn valid_id(id: &str) -> bool {
    id.len() == 36
        && id.bytes().enumerate().all(|(i, b)| {
            if matches!(i, 8 | 13 | 18 | 23) {
                b == b'-'
            } else {
                b.is_ascii_hexdigit()
            }
        })
}
fn group_id(name: &str) -> String {
    uuid(&format!("PocketSSH/group/{name}"))
}
fn types<'a>(items: impl Iterator<Item = &'a Item>) -> Map<String, u32> {
    let mut supported: Map<_, _> = ["ssh", "postgres", "markdown"]
        .map(|s| (s.to_owned(), 1))
        .into();
    for item in items {
        // Older clients must not silently open MySQL profiles as PostgreSQL.
        if item.kind == "postgres" && item.data["engine"] == "mysql" {
            supported.insert("mysql".into(), 1);
        }
        if item.kind == "authenticator" {
            supported.insert("authenticator".into(), 1);
        }
        if item.data.get("attachmentKeys").is_some() {
            supported.insert("attachment".into(), 1);
        }
    }
    supported
}
fn revision(kind: &str, name: &str, group: &str, data: &Value) -> String {
    hash(&serde_json::to_vec(&(kind, name, group, data)).expect("serializable workspace item"))
}
const CONFLICT_SUFFIX: &str = " (Conflict)";
impl Item {
    // Editing metadata is not a second version of a note's content. Keep
    // whitespace and attachment keys significant; neither is safe to discard.
    fn same_content(&self, other: &Self) -> bool {
        if self.kind != other.kind
            || self.version != other.version
            || self.name != other.name
            || self.group_id != other.group_id
        {
            return false;
        }
        if self.kind != "markdown" {
            return self.matches_revision(&other.revision);
        }
        self.same_note_data(other)
    }

    fn same_note_data(&self, other: &Self) -> bool {
        let (Some(a), Some(b)) = (self.data.as_object(), other.data.as_object()) else {
            return false;
        };
        let content = |key: &str| !matches!(key, "modified" | "revision");
        a.iter().all(|(k, v)| !content(k) || b.get(k) == Some(v))
            && b.keys().all(|k| !content(k) || a.contains_key(k))
    }

    // Older Android encoders omit empty credential strings. Swift encodes
    // all three. Keep wire revisions intact for integrity checks and V3 bases.
    fn matches_revision(&self, expected: &str) -> bool {
        if self.revision == expected {
            return true;
        }
        if self.kind != "ssh" || !self.data["credential"].is_object() {
            return false;
        }
        let mut data = self.data.clone();
        for expanded in [false, true] {
            let credential = data["credential"].as_object_mut().unwrap();
            for key in ["password", "pem", "passphrase"] {
                if expanded {
                    credential
                        .entry(key)
                        .or_insert_with(|| Value::String(String::new()));
                } else if credential.get(key).and_then(Value::as_str) == Some("") {
                    credential.remove(key);
                }
            }
            if revision(&self.kind, &self.name, &self.group_id, &data) == expected {
                return true;
            }
        }
        false
    }
    fn update(&mut self) {
        self.revision = revision(&self.kind, &self.name, &self.group_id, &self.data);
    }
    fn native(&self, group: &str) -> Result<Value, String> {
        if self.version != 1
            || !matches!(
                self.kind.as_str(),
                "ssh" | "postgres" | "markdown" | "authenticator"
            )
        {
            return Err(UPGRADE.into());
        }
        if !valid_id(&self.id)
            || self.name.trim().is_empty()
            || !self.data.is_object()
            || self.revision != revision(&self.kind, &self.name, &self.group_id, &self.data)
        {
            return Err(INVALID.into());
        }
        let mut v = self.data.clone();
        v["id"] = json!(self.id);
        v["group"] = json!(group);
        v[if self.kind == "markdown" {
            "title"
        } else {
            "name"
        }] = json!(self.name);
        match self.kind.as_str() {
            "ssh" => serde_json::from_value::<Host>(v.clone())
                .map_err(|_| INVALID)?
                .validate()?,
            "authenticator" => crate::authenticator::validate(&v)?,
            "postgres" => {
                if (!v["engine"].is_null()
                    && !matches!(v["engine"].as_str(), Some("mysql" | "postgres")))
                    || ["host", "user", "database"]
                        .iter()
                        .any(|k| v[*k].as_str().is_none_or(|x| x.trim().is_empty()))
                    || !matches!(v["tls"].as_str(), Some("verify-full" | "disable"))
                    || !matches!(v["port"].as_u64(), Some(1..=65535))
                    || (!v["sshHostID"].is_null()
                        && !valid_id(v["sshHostID"].as_str().unwrap_or_default()))
                    || ["ca", "password"]
                        .iter()
                        .any(|k| !v[*k].is_null() && !v[*k].is_string())
                {
                    return Err(INVALID.into());
                }
            }
            _ => {
                if !v["modified"].is_number()
                    || !valid_id(v["revision"].as_str().unwrap_or_default())
                {
                    return Err(INVALID.into());
                }
                if v["text"].as_str().ok_or(INVALID)?.len() > 2 * 1024 * 1024 {
                    return Err("单条便签超过 2 MiB，未同步".into());
                }
            }
        }
        Ok(v)
    }
}
impl Item {
    fn from_native(raw: &Value, kind: &str) -> Result<(Self, String), String> {
        let mut data = raw.as_object().ok_or(INVALID)?.clone();
        let id = raw["id"].as_str().ok_or(INVALID)?.to_uppercase();
        let group = raw["group"]
            .as_str()
            .filter(|x| !x.is_empty())
            .unwrap_or("未分组");

        let key = if kind == "markdown" { "title" } else { "name" };
        let name = raw[key].as_str().ok_or(INVALID)?.to_owned();
        for k in ["id", "group", key] {
            data.remove(k);
        }
        let mut item = Item {
            id,
            kind: kind.into(),
            version: 1,
            group_id: group_id(group),
            name,
            data: Value::Object(data),
            revision: String::new(),
        };
        item.update();
        Ok((item, group.to_owned()))
    }
}

// Use the same normalization as sync, including the default group and SSH fields.
pub fn workspace_deletion(r: &Value) -> Result<Value, String> {
    let mut receipts: Map<String, Set<String>> =
        serde_json::from_value(r["receipts"].clone()).map_err(|_| INVALID)?;
    let kind = r["kind"].as_str().ok_or(INVALID)?;
    if !matches!(kind, "markdown" | "ssh" | "postgres" | "authenticator") {
        return Err(INVALID.into());
    }
    let (item, _) = Item::from_native(&r["item"], kind)?;
    if !valid_id(&item.id) {
        return Err(INVALID.into());
    }
    receipts.entry(item.id).or_default().insert(item.revision);
    Ok(json!({"receipts":receipts}))
}

fn empty_authenticators() -> &'static Vec<Value> {
    static EMPTY: Vec<Value> = Vec::new();
    &EMPTY
}

impl Snapshot {
    fn attachment_ids(&self) -> Set<String> {
        self.items
            .iter()
            .filter_map(|i| i.data["attachmentKeys"].as_object())
            .flat_map(|keys| keys.keys().cloned())
            .collect()
    }
    fn new(groups: Set<String>, items: Map<String, Item>, deleted: Map<String, i64>) -> Self {
        Self {
            format: "PocketSSHWorkspace".into(),
            version: 3,
            min_reader_version: 3,
            min_writer_version: 3,
            types: types(items.values()),
            groups: groups
                .into_iter()
                .enumerate()
                .map(|(order, name)| Group {
                    id: group_id(&name),
                    name,
                    order,
                })
                .collect(),
            items: items.into_values().collect(),
            deleted,
        }
    }
    fn from_request(r: &Value) -> Result<Self, String> {
        let mut groups: Set<String> =
            serde_json::from_value(r["groups"].clone()).map_err(|_| INVALID)?;
        let mut items = Map::new();
        for (field, kind) in [
            ("hosts", "ssh"),
            ("postgres", "postgres"),
            ("notes", "markdown"),
            ("authenticators", "authenticator"),
        ] {
            for raw in r[field]
                .as_array()
                .or_else(|| {
                    if field == "authenticators" && r[field].is_null() {
                        Some(empty_authenticators())
                    } else {
                        None
                    }
                })
                .ok_or(INVALID)?
            {
                let (item, group) = Item::from_native(raw, kind)?;
                groups.insert(group);
                let id = item.id.clone();
                if items.insert(id, item).is_some() {
                    return Err(INVALID.into());
                }
            }
        }
        let snapshot = Self::new(groups, items, Map::new());
        snapshot.output()?;
        Ok(snapshot)
    }
    fn output(&self) -> Result<Value, String> {
        if self.format != "PocketSSHWorkspace"
            || self.version != 3
            || self.min_reader_version > 3
            || self.min_writer_version > 3
            || self.types != types(self.items.iter())
        {
            return Err(UPGRADE.into());
        }
        let groups: Map<_, _> = self.groups.iter().map(|g| (&g.id, &g.name)).collect();
        if groups.len() != self.groups.len()
            || self
                .groups
                .iter()
                .any(|g| g.name.trim().is_empty() || group_id(&g.name) != g.id)
        {
            return Err(INVALID.into());
        }
        let mut base = Baseline {
            groups: self.groups.iter().map(|g| g.name.clone()).collect(),
            ..Default::default()
        };
        let (mut hosts, mut postgres, mut notes, mut authenticators) =
            (vec![], vec![], vec![], vec![]);
        for i in &self.items {
            if base
                .items
                .insert(i.id.clone(), i.revision.clone())
                .is_some()
                || self.deleted.contains_key(&i.id)
            {
                return Err(INVALID.into());
            }
            let native = i.native(groups.get(&i.group_id).ok_or(INVALID)?)?;
            match i.kind.as_str() {
                "ssh" => hosts.push(native),
                "postgres" => postgres.push(native),
                "authenticator" => authenticators.push(native),
                _ => notes.push(native),
            }
        }
        Ok(
            json!({"hosts":hosts,"postgres":postgres,"notes":notes,"authenticators":authenticators,"groups":base.groups,"workspaceBaseline":base}),
        )
    }
    fn merge(&self, remote: &Self, base: &Baseline) -> Result<Self, String> {
        let local: Map<_, _> = self.items.iter().map(|i| (i.id.clone(), i)).collect();
        let mut items: Map<_, _> = remote
            .items
            .iter()
            .map(|i| (i.id.clone(), i.clone()))
            .collect();
        let mut deleted = remote.deleted.clone();
        for (id, revisions) in &base.deletions {
            if items
                .get(id)
                .is_some_and(|i| revisions.iter().any(|rev| i.matches_revision(rev)))
            {
                items.remove(id);
                deleted.insert(id.clone(), chrono::Utc::now().timestamp());
            }
        }
        for (id, old) in &base.items {
            if !local.contains_key(id) && items.get(id).is_some_and(|x| x.matches_revision(old)) {
                items.remove(id);
                deleted.insert(id.clone(), chrono::Utc::now().timestamp());
            }
        }
        for item in &self.items {
            let id = &item.id;
            let old = base.items.get(id);
            if old.is_some_and(|rev| item.matches_revision(rev)) {
                continue;
            }
            if let Some(other) = items.get(id) {
                if other.kind != item.kind {
                    return Err(INVALID.into());
                }
                if item.same_content(other) || other.matches_revision(&item.revision) {
                    continue;
                }
                if !old.is_some_and(|rev| other.matches_revision(rev)) {
                    // The conflict id is deterministic across ETag retries and interrupted commits.
                    let mut copy = other.clone();
                    copy.id = uuid(&format!("conflict/{id}/{}", other.revision));
                    copy.name.push_str(CONFLICT_SUFFIX);
                    copy.update();
                    if !items.contains_key(&copy.id)
                        && !local.contains_key(&copy.id)
                        && (deleted.contains_key(&copy.id)
                            || base.deletions.get(&copy.id).is_some_and(|revisions| {
                                revisions
                                    .iter()
                                    .any(|revision| copy.matches_revision(revision))
                            }))
                    {
                        deleted
                            .entry(copy.id.clone())
                            .or_insert_with(|| chrono::Utc::now().timestamp());
                    } else if !local.contains_key(&copy.id) {
                        items.entry(copy.id.clone()).or_insert(copy);
                    }
                }
            } else if deleted.contains_key(id) && old.is_none() {
                continue;
            }
            deleted.remove(id);
            items.insert(id.clone(), item.clone());
        }
        // A newly linked database must not lose its tunnel during a merge.
        let linked: Set<_> = items
            .values()
            .filter(|i| i.kind == "postgres")
            .filter_map(|i| i.data["sshHostID"].as_str())
            .map(str::to_ascii_uppercase)
            .collect();
        for host in remote.items.iter().chain(&self.items) {
            if host.kind == "ssh" && linked.contains(&host.id) && deleted.remove(&host.id).is_some()
            {
                items.insert(host.id.clone(), host.clone());
            }
        }
        let mut groups: Set<_> = remote.groups.iter().map(|g| g.name.clone()).collect();
        let here: Set<_> = self.groups.iter().map(|g| g.name.clone()).collect();
        for name in base.groups.difference(&here) {
            groups.remove(name);
        }
        groups.extend(here.difference(&base.groups).cloned());
        let refs: Set<_> = items.values().map(|i| &i.group_id).collect();
        for g in self.groups.iter().chain(&remote.groups) {
            if refs.contains(&g.id) {
                groups.insert(g.name.clone());
            }
        }
        Ok(Self::new(groups, items, deleted))
    }
}

pub fn sync(store: &impl Object, r: &Value) -> Result<Value, String> {
    let password = r["password"].as_str().ok_or(INVALID)?;
    if password.chars().count() < 6 {
        return Err("请输入至少 6 个字符的加密密码".into());
    }
    let rebuild = matches!(r["op"].as_str(), Some("sync_rebuild" | "onedrive_rebuild"));
    if rebuild && r["confirmed"] != true {
        return Err("重建同步空间需要明确确认".into());
    }
    let local = Snapshot::from_request(r)?;
    let base: Baseline = match r.get("workspaceBaseline") {
        Some(v) => serde_json::from_value(v.clone()).map_err(|_| INVALID)?,
        None => Baseline::default(),
    };
    for _ in 0..3 {
        let current = match store.read() {
            Err(e) if e == "SYNC_CONFLICT" => continue,
            result => result?,
        };
        let mut previous = Set::new();
        let next = if let Some(c) = current.as_ref().filter(|_| !rebuild) {
            let plain = crypto::decrypt(&c.bytes, password)?;
            let remote: Snapshot = serde_json::from_slice(&plain).map_err(|_| UPGRADE)?;
            remote.output()?;
            previous = remote.attachment_ids();
            let merged = local.merge(&remote, &base)?;
            if merged == remote {
                return merged.output();
            }
            merged
        } else {
            local.clone()
        };
        let mut result = next.output()?;
        let plain = Zeroizing::new(serde_json::to_vec(&next).map_err(|_| INVALID)?);
        let bytes = crypto::encrypt(&plain, password)?;
        if bytes.len() > crypto::MAX {
            return Err("加密后资料超过 32 MiB".into());
        }
        match store.write(current.as_ref().map(|c| c.etag.as_str()), &bytes) {
            Err(e) if e == "SYNC_CONFLICT" && !rebuild => continue,
            other => other?,
        }
        if store.read()?.is_none_or(|c| c.bytes != bytes) {
            return Err("上传后云端资料已变化或读回失败，请重新同步".into());
        }
        // A device may have edited an old copy offline after the last remote reference disappeared.
        result["addedAttachments"] = json!(next
            .attachment_ids()
            .difference(&previous)
            .collect::<Vec<_>>());
        result["uploaded"] = json!(true);
        return Ok(result);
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
        conflict: Cell<bool>,
        lose_write: Cell<bool>,
    }
    impl Object for Memory {
        fn read(&self) -> Result<Option<Current>, String> {
            Ok(self.data.borrow().as_ref().map(|bytes| Current {
                etag: hash(bytes),
                bytes: bytes.clone(),
            }))
        }
        fn write(&self, etag: Option<&str>, bytes: &[u8]) -> Result<(), String> {
            if self.conflict.replace(false)
                || self.read()?.as_ref().map(|c| c.etag.as_str()) != etag
            {
                return Err("SYNC_CONFLICT".into());
            }
            if !self.lose_write.get() {
                self.data.replace(Some(bytes.to_vec()));
            }
            Ok(())
        }
    }
    impl BlobStore for Memory {
        fn index_tag(&self) -> Result<Option<String>, String> {
            unreachable!()
        }
        fn publish(&self, _: Option<&str>, _: &[u8]) -> Result<(), String> {
            unreachable!()
        }
        fn delete_blob(&self, _: &str) -> Result<(), String> {
            self.data.replace(None);
            Ok(())
        }
        fn get_blob(&self, name: &str) -> Result<Option<Current>, String> {
            assert!(name.starts_with("attachment-") && name.ends_with(".enc"));
            self.read()
        }
        fn create_blob(&self, _name: &str, bytes: &[u8]) -> Result<bool, String> {
            self.write(None, bytes).map(|_| false)
        }
    }
    #[test]
    fn cloud_cleanup_checks_latest_workspace() {
        let store = Memory::default();
        let mut r = request();
        let id = hash(&rand::random::<[u8; 32]>());
        r["notes"][0]["text"] = json!(format!("![test](attachment://{id})"));
        r["notes"][0]["attachmentKeys"] = json!({id.clone():true});
        let mut result = sync(&store, &r).unwrap();
        let delete = json!({"remove":true,"attachment":id,"password":r["password"]});
        assert_eq!(transfer(&store, &delete).unwrap()["retained"], true);
        assert!(store.read().unwrap().is_some());
        result["notes"] = json!([]);
        result["password"] = r["password"].clone();
        sync(&store, &result).unwrap();
        assert_eq!(transfer(&store, &delete).unwrap()["removed"], true);
    }
    #[test]
    fn encrypted_attachment_roundtrip() {
        use base64::{engine::general_purpose::STANDARD as B64, Engine};
        let store = Memory::default();
        let data = rand::random::<[u8; 32]>();
        let mut r = json!({"attachment":hash(&data),"ciphertext":B64.encode(data)});
        for _ in 0..2 {
            assert_eq!(transfer(&store, &r).unwrap()["verified"], true);
        }
        assert!(store.read().unwrap().unwrap().bytes == data);
        r.as_object_mut().unwrap().remove("ciphertext");
        assert!(transfer(&store, &r).unwrap()["ciphertext"] == B64.encode(data));
        store.data.replace(Some(vec![0]));
        assert!(transfer(&store, &r).is_err());
        r["attachment"] = json!("../workspace-v3");
        assert!(transfer(&store, &r).is_err());
        let mut mixed = request();
        mixed["notes"][0]["attachmentKeys"] = json!({});
        let snapshot = Snapshot::from_request(&mixed).unwrap();
        assert_eq!(snapshot.types["attachment"], 1);
    }
    fn request() -> Value {
        json!({"password":hash(&rand::random::<[u8;32]>()),"groups":["empty"],
            "hosts":[{"id":uuid("a"),"group":"dev","name":"SSH","address":"example.invalid","user":"demo"}],
            "postgres":[{"id":uuid("b"),"name":"PG","group":"dev","host":"example.invalid","port":5432,"user":"demo","database":"demo","tls":"verify-full","sshHostID":uuid("a")}],
            "notes":[{"id":uuid("c"),"group":"dev","title":"note","modified":123.456,"revision":uuid("v"),"text":"# test"}]})
    }
    #[test]
    fn new_remote_tunnel_keeps_its_deleted_host() {
        let r = request();
        let remote = Snapshot::from_request(&r).unwrap();
        let mut local = r.clone();
        local["hosts"] = json!([]);
        local["postgres"] = json!([]);
        let deletions = serde_json::from_value(
            workspace_deletion(&json!({"kind":"ssh","item":r["hosts"][0],"receipts":{}})).unwrap()
                ["receipts"]
                .take(),
        )
        .unwrap();
        let base = Baseline {
            deletions,
            ..Baseline::default()
        };
        let next = Snapshot::from_request(&local)
            .unwrap()
            .merge(&remote, &base)
            .unwrap();
        let output = next.output().unwrap();
        assert_eq!(output["hosts"][0]["id"], r["hosts"][0]["id"]);
        assert_eq!(output["postgres"][0]["sshHostID"], output["hosts"][0]["id"]);
    }

    #[test]
    fn unified_roundtrip_and_deletions() {
        let store = Memory::default();
        store.conflict.set(true);
        let mut r = request();
        r["hosts"][0]["modified"] = json!(777777777.234567);
        r["postgres"][0]["modified"] = json!(777777778.345678);
        let mut a = sync(&store, &r).unwrap();
        assert_eq!(a["groups"], json!(["dev", "empty"]));
        for key in ["hosts", "postgres", "notes"] {
            assert!(a[key] == r[key]);
        }
        a["password"] = r["password"].clone();
        assert!(sync(&store, &a).unwrap()["uploaded"].is_null());
        let stale = a.clone();
        a["notes"] = json!([]);
        a["groups"] = json!(["dev"]);
        sync(&store, &a).unwrap();
        let next = sync(&store, &stale).unwrap();
        assert_eq!(next["groups"], json!(["dev"]));
        assert_eq!(next["notes"], json!([]));
        assert_eq!(sync(&store, &r).unwrap()["notes"], json!([]));
    }
    #[test]
    fn concurrent_edits_and_retry() {
        let r = request();
        let original = Snapshot::from_request(&r).unwrap();
        let base = serde_json::from_value(original.output().unwrap()["workspaceBaseline"].clone())
            .unwrap();
        let mut a = r.clone();
        a["notes"][0]["text"] = json!("first");
        let mut b = r;
        b["notes"][0]["text"] = json!("second");
        let local = Snapshot::from_request(&a).unwrap();
        let remote = Snapshot::from_request(&b).unwrap();
        let merged = local.merge(&remote, &base).unwrap();
        assert_eq!(
            merged.output().unwrap()["notes"].as_array().unwrap().len(),
            2
        );
        assert!(local.merge(&merged, &base).unwrap() == merged);
        b["notes"] = json!([]);
        assert!(
            Snapshot::from_request(&b)
                .unwrap()
                .merge(&local, &base)
                .unwrap()
                == local
        );
    }
    #[test]
    fn failed_verification_and_unsupported_format() {
        let store = Memory::default();
        let mut r = request();
        store.lose_write.set(true);
        assert!(sync(&store, &r).unwrap_err().contains("读回"));
        store.lose_write.set(false);
        let mut newer = Snapshot::from_request(&r).unwrap();
        newer.min_writer_version = 4;
        let bytes = crypto::encrypt(
            &serde_json::to_vec(&newer).unwrap(),
            r["password"].as_str().unwrap(),
        )
        .unwrap();
        store.data.replace(Some(bytes.clone()));
        assert_eq!(sync(&store, &r).unwrap_err(), UPGRADE);
        r["password"] = json!(hash(&rand::random::<[u8; 32]>()));
        assert!(sync(&store, &r).is_err());
        assert!(store.read().unwrap().unwrap().bytes == bytes);
    }
}
