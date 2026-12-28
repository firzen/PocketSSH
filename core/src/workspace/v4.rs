//! The index is the only mutable object. Stage and verify immutable bodies
//! before conditional publication. Old clients never touch this namespace.
use super::*;
use base64::{engine::general_purpose::STANDARD as B64, Engine};

pub const INDEX: &str = "workspace-v4.enc";
const CONFLICT: &str = "SYNC_CONFLICT";
const VERIFY: &str = "上传后云端资料已变化或读回失败，请重新同步";
const MISSING: &str = "附件缺失或损坏";

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Body {
    id: String,
    key: String,
    digest: String,
}
fn hex(s: &str) -> bool {
    s.len() == 64
        && s.bytes()
            .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase())
}
fn name(id: &str) -> String {
    format!("v4-note-{id}.enc")
}
fn decode(bytes: &[u8], password: &str) -> Result<Snapshot, String> {
    let raw = crypto::open_index(bytes, password)?;
    let mut snapshot: Snapshot = serde_json::from_slice(&raw).map_err(|_| UPGRADE)?;
    if snapshot.format != "PocketSSHWorkspace"
        || snapshot.version != 4
        || snapshot.min_reader_version != 4
        || snapshot.min_writer_version != 4
        || snapshot.types != types(snapshot.items.iter())
    {
        return Err(UPGRADE.into());
    }
    // Normalize to the in-memory format for the shared three-way merge.
    snapshot.version = 3;
    snapshot.min_reader_version = 3;
    snapshot.min_writer_version = 3;
    Ok(snapshot)
}
pub(super) fn verify_blob(store: &impl BlobStore, key: &str, bytes: &[u8]) -> Result<(), String> {
    match store.create_blob(key, bytes) {
        Err(e) if e == CONFLICT => (),
        Ok(true) => return Ok(()),
        Ok(false) => (),
        Err(e) => return Err(e),
    }
    if store.get_blob(key)?.is_none_or(|c| c.bytes != bytes) {
        return Err(VERIFY.into());
    }
    Ok(())
}
fn migrate_images(store: &impl BlobStore, ids: Set<String>) -> Result<(), String> {
    for id in ids {
        if !hex(&id) {
            return Err(INVALID.into());
        }
        let dest = format!("v4-attachment-{id}.enc");
        if let Some(c) = store.get_blob(&dest)? {
            if hash(&c.bytes) != id {
                return Err(MISSING.into());
            }
            continue;
        }
        let old = store
            .get_blob(&format!("attachment-{id}.enc"))?
            .ok_or(MISSING)?;
        if hash(&old.bytes) != id {
            return Err(MISSING.into());
        }
        verify_blob(store, &dest, &old.bytes)?;
    }
    Ok(())
}

pub(super) fn remove_attachment(
    store: &impl BlobStore,
    id: &str,
    password: &str,
) -> Result<Value, String> {
    let current = store.get_blob(INDEX)?.ok_or(INVALID)?;
    let snapshot = decode(&current.bytes, password)?;
    if snapshot.attachment_ids().contains(id) {
        return Ok(json!({"retained":true}));
    }
    match store.delete_blob(&format!("v4-attachment-{id}.enc")) {
        Err(e) if e == "S3_OBJECT_NOT_FOUND" => (),
        other => other?,
    }
    Ok(json!({"removed":true}))
}

// Reuse local text by digest. An unchanged remote revision superseded by a
// local edit/deletion is discarded by merge, so its body is never requested.
fn hydrate(
    store: &impl BlobStore,
    remote: &mut Snapshot,
    local: &Snapshot,
    base: &Baseline,
) -> Result<Map<String, Body>, String> {
    let mut bodies = Map::new();
    let mut texts = Map::new();
    for note in local.items.iter().filter(|i| i.kind == "markdown") {
        let text = note.data["text"].as_str().ok_or(INVALID)?;
        texts.insert(hash(text.as_bytes()), text);
    }
    let mut ids = Set::new();
    for item in &mut remote.items {
        if !ids.insert(item.id.clone()) || remote.deleted.contains_key(&item.id) {
            return Err(INVALID.into());
        }
        if item.kind != "markdown" {
            continue;
        }
        let body: Body = serde_json::from_value(
            item.data
                .as_object_mut()
                .ok_or(INVALID)?
                .remove("text")
                .ok_or(INVALID)?,
        )
        .map_err(|_| INVALID)?;
        if !hex(&body.id) || !hex(&body.digest) {
            return Err(INVALID.into());
        }
        let key = Zeroizing::new(
            <[u8; 32]>::try_from(B64.decode(&body.key).map_err(|_| INVALID)?)
                .map_err(|_| INVALID)?,
        );
        if let Some(text) = texts.get(&body.digest) {
            item.data["text"] = json!(text);
        } else if base.items.get(&item.id) != Some(&item.revision) {
            let bytes = store.get_blob(&name(&body.id))?.ok_or(INVALID)?.bytes;
            if hash(&bytes) != body.id {
                return Err(INVALID.into());
            }
            let clear = crypto::open_note(&bytes, &key)?;
            if hash(&clear) != body.digest {
                return Err(INVALID.into());
            }
            item.data["text"] = json!(std::str::from_utf8(&clear).map_err(|_| INVALID)?);
        }
        bodies.insert(body.digest.clone(), body);
    }
    Ok(bodies)
}

fn encode(
    store: &impl BlobStore,
    next: &Snapshot,
    password: &str,
    bodies: &mut Map<String, Body>,
    staged: &mut Set<String>,
) -> Result<Vec<u8>, String> {
    let mut wire = next.clone();
    wire.version = 4;
    wire.min_reader_version = 4;
    wire.min_writer_version = 4;
    for item in wire.items.iter_mut().filter(|i| i.kind == "markdown") {
        let text = item.data["text"].as_str().ok_or(INVALID)?;
        let digest = hash(text.as_bytes());
        if !bodies.contains_key(&digest) {
            let key = Zeroizing::new(rand::random::<[u8; 32]>());
            let bytes = crypto::seal_note(text.as_bytes(), &key)?;
            let id = hash(&bytes);
            staged.insert(id.clone());
            verify_blob(store, &name(&id), &bytes)?;
            bodies.insert(
                digest.clone(),
                Body {
                    id,
                    key: B64.encode(&*key),
                    digest: digest.clone(),
                },
            );
        }
        item.data["text"] = json!(bodies[&digest]);
    }
    crypto::seal_index(
        &Zeroizing::new(serde_json::to_vec(&wire).map_err(|_| INVALID)?),
        password,
    )
}

fn current(store: &impl BlobStore, cache: &Value) -> Result<Option<Current>, String> {
    if let (Some(tag), Some(encoded)) = (cache["etag"].as_str(), cache["index"].as_str()) {
        if !tag.is_empty() && store.index_tag()?.as_deref() == Some(tag) {
            if let Ok(bytes) = B64.decode(encoded) {
                return Ok(Some(Current {
                    etag: tag.to_owned(),
                    bytes,
                }));
            }
        }
    }
    store.get_blob(INDEX)
}
fn output(next: &Snapshot, current: &Current) -> Result<Value, String> {
    let mut result = next.output()?;
    result["workspaceBaseline"]["v4"] =
        json!({"etag":current.etag,"index":B64.encode(&current.bytes)});
    Ok(result)
}
// Repair only exact, generated SSH duplicates. A user-created suffix, a
// changed credential, an edited copy or a tunnel reference must survive.
fn repair_ssh_copies(snapshot: &mut Snapshot) {
    let linked: Set<_> = snapshot
        .items
        .iter()
        .filter(|i| i.kind == "postgres")
        .filter_map(|i| i.data["sshHostID"].as_str())
        .map(str::to_ascii_uppercase)
        .collect();
    let mut redundant = Set::new();
    for copy in &snapshot.items {
        if copy.kind != "ssh" || linked.contains(&copy.id) {
            continue;
        }
        let Some(name) = copy.name.strip_suffix(CONFLICT_SUFFIX) else {
            continue;
        };
        let source_revision = revision("ssh", name, &copy.group_id, &copy.data);
        if snapshot.items.iter().any(|original| {
            original.kind == "ssh"
                && original.name == name
                && original.group_id == copy.group_id
                && original.version == copy.version
                && uuid(&format!("conflict/{}/{}", original.id, source_revision)) == copy.id
                && original.matches_revision(&source_revision)
        }) {
            redundant.insert(copy.id.clone());
        }
    }
    snapshot.items.retain(|i| !redundant.contains(&i.id));
    for id in redundant {
        snapshot.deleted.insert(id, chrono::Utc::now().timestamp());
    }
}
fn attempt(
    store: &impl BlobStore,
    r: &Value,
    local: &Snapshot,
    base: &Baseline,
    password: &str,
    rebuild: bool,
) -> Result<Value, String> {
    let cache = &r["workspaceBaseline"]["v4"];
    let cur = current(store, cache)?;
    let mut bodies = Map::new();
    let mut previous = Set::new();
    let mut legacy_tag = None;
    let next = if rebuild {
        local.clone()
    } else if let Some(c) = &cur {
        let mut remote = decode(&c.bytes, password)?;
        // The authenticated index supplies the revisions and group list.
        // Skip rebuilding the remote body set for an unchanged workspace.
        if !remote
            .items
            .iter()
            .any(|i| i.kind == "ssh" && i.name.ends_with(CONFLICT_SUFFIX))
            && remote.groups == local.groups
            && remote.items.len() == local.items.len()
            && remote.items.iter().zip(&local.items).all(|(a, b)| {
                a.id == b.id
                    && a.revision == b.revision
                    && a.kind == b.kind
                    && a.version == b.version
                    && !remote.deleted.contains_key(&a.id)
            })
        {
            return output(local, c);
        }
        previous = remote.attachment_ids();
        bodies = hydrate(store, &mut remote, local, base)?;
        let mut next = local.merge(&remote, base)?;
        repair_ssh_copies(&mut next);
        if next == remote {
            return output(&next, c);
        }
        next
    } else if !cache.is_null() {
        // Never silently revert a missing V4 destination to its stale V3 fork.
        return Err("云端工作区缺失，请检查同步目标或确认重建".into());
    } else if let Some(old) = store.read()? {
        let clear = crypto::decrypt(&old.bytes, password)?;
        let legacy: Snapshot = serde_json::from_slice(&clear).map_err(|_| UPGRADE)?;
        legacy.output()?;
        let mut merged = local.merge(&legacy, base)?;
        repair_ssh_copies(&mut merged);
        previous = legacy.attachment_ids();
        migrate_images(
            store,
            previous
                .intersection(&merged.attachment_ids())
                .cloned()
                .collect(),
        )?;
        legacy_tag = Some(old.etag);
        merged
    } else {
        local.clone()
    };
    next.output()?;
    // A disconnected device can restore an image whose last remote reference
    // disappeared. Require a verified upload BEFORE publishing that reference.
    let verified: Set<String> = r
        .get("verifiedAttachments")
        .map(|v| serde_json::from_value(v.clone()))
        .transpose()
        .map_err(|_| INVALID)?
        .unwrap_or_default();
    let added = next.attachment_ids();
    let required: Vec<_> = added
        .difference(&previous)
        .filter(|id| !verified.contains(*id))
        .collect();
    if !required.is_empty() {
        return Ok(json!({"requiredUploads":required}));
    }
    let old_ids: Set<_> = bodies.values().map(|b| b.id.clone()).collect();
    let mut staged = Set::new();
    let discard = |ids: &Set<String>| {
        for id in ids {
            let _ = store.delete_blob(&name(id));
        }
    };
    let bytes = match encode(store, &next, password, &mut bodies, &mut staged) {
        Ok(bytes) => bytes,
        Err(e) => {
            discard(&staged);
            return Err(e);
        }
    };
    if let Some(tag) = legacy_tag {
        if store.read()?.is_none_or(|old| old.etag != tag) {
            discard(&staged);
            return Err(CONFLICT.into());
        }
    }
    if let Err(e) = store.publish(cur.as_ref().map(|c| c.etag.as_str()), &bytes) {
        // A timeout can hide a committed write. Only a definite conflict
        // permits deleting the freshly generated, unpublished random IDs.
        if e == CONFLICT {
            discard(&staged)
        }
        return Err(e);
    }
    let verified = store.get_blob(INDEX)?.ok_or(VERIFY)?;
    if verified.bytes != bytes {
        return Err(VERIFY.into());
    }
    let mut result = output(&next, &verified)?;
    result["uploaded"] = json!(true);
    // Each new body has a fresh random key. Writers can only reuse IDs in
    // their current parent index. Removed IDs cannot reappear in descendants.
    let live: Set<_> = next
        .items
        .iter()
        .filter(|i| i.kind == "markdown")
        .filter_map(|i| i.data["text"].as_str())
        .map(|t| bodies[&hash(t.as_bytes())].id.clone())
        .collect();
    discard(&old_ids.difference(&live).cloned().collect());
    Ok(result)
}
pub fn dispatch(store: &impl BlobStore, r: &Value) -> Result<Value, String> {
    if matches!(r["op"].as_str(), Some("s3_test" | "onedrive_test")) {
        return Ok(json!({"count":usize::from(store.index_tag()?.is_some())}));
    }
    let password = r["password"].as_str().ok_or(INVALID)?;
    if password.chars().count() < 6 {
        return Err("请输入至少 6 个字符的加密密码".into());
    }
    let rebuild = matches!(r["op"].as_str(), Some("sync_rebuild" | "onedrive_rebuild"));
    if rebuild && r["confirmed"] != true {
        return Err("重建同步空间需要明确确认".into());
    }
    let local = Snapshot::from_request(r)?;
    let base: Baseline = r
        .get("workspaceBaseline")
        .map(|v| serde_json::from_value(v.clone()))
        .transpose()
        .map_err(|_| INVALID)?
        .unwrap_or_default();
    for _ in 0..3 {
        match attempt(store, r, &local, &base, password, rebuild) {
            Err(e) if e == CONFLICT && !rebuild => continue,
            result => return result,
        }
    }
    Err("云端资料持续被其他设备修改，请稍后同步".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::{Cell, RefCell};
    #[derive(Default)]
    struct Cloud {
        files: RefCell<Map<String, Vec<u8>>>,
        reads: RefCell<Vec<String>>,
        writes: RefCell<Vec<String>>,
        tags: Cell<usize>,
        conflict: Cell<bool>,
        lose: Cell<bool>,
    }
    impl Object for Cloud {
        fn read(&self) -> Result<Option<Current>, String> {
            self.get_blob(FILE)
        }
        fn write(&self, _: Option<&str>, _: &[u8]) -> Result<(), String> {
            panic!("must never write V3")
        }
    }
    impl BlobStore for Cloud {
        fn index_tag(&self) -> Result<Option<String>, String> {
            self.tags.set(self.tags.get() + 1);
            Ok(self.files.borrow().get(INDEX).map(|v| hash(v)))
        }
        fn publish(&self, etag: Option<&str>, bytes: &[u8]) -> Result<(), String> {
            if self.conflict.replace(false) || self.index_tag()?.as_deref() != etag {
                return Err(CONFLICT.into());
            }
            self.writes.borrow_mut().push(INDEX.into());
            if !self.lose.get() {
                self.files.borrow_mut().insert(INDEX.into(), bytes.to_vec());
            }
            Ok(())
        }
        fn delete_blob(&self, n: &str) -> Result<(), String> {
            assert!(n.starts_with("v4-"));
            self.files.borrow_mut().remove(n);
            Ok(())
        }
        fn get_blob(&self, n: &str) -> Result<Option<Current>, String> {
            self.reads.borrow_mut().push(n.into());
            Ok(self.files.borrow().get(n).map(|v| Current {
                bytes: v.clone(),
                etag: hash(v),
            }))
        }
        fn create_blob(&self, n: &str, v: &[u8]) -> Result<bool, String> {
            self.writes.borrow_mut().push(n.into());
            self.files.borrow_mut().insert(n.into(), v.to_vec());
            Ok(false)
        }
    }
    fn request() -> Value {
        json!({"op":"sync","password":hash(&rand::random::<[u8;32]>()),"hosts":[],"postgres":[],"groups":["dev"],"notes":(0..3).map(|i|json!({"id":uuid(&i.to_string()),"modified":123.456,"title":format!("n{i}"),"group":"dev","revision":uuid("r"),"text":format!("hello {i}")})).collect::<Vec<_>>()})
    }
    fn run(s: &Cloud, r: &Value) -> Value {
        let mut v = dispatch(s, r).unwrap();
        v["password"] = r["password"].clone();
        v
    }
    fn ssh_pair() -> (Value, Value) {
        let mut android = request();
        let credential = hash(&rand::random::<[u8; 32]>());
        android["hosts"] = json!([{"id":uuid("host"),"name":"host","group":"dev","address":"example.invalid","user":"demo","port":22,"credential":{"password":credential}}]);
        let mut mac = android.clone();
        mac["hosts"][0]["credential"]["pem"] = json!("");
        mac["hosts"][0]["credential"]["passphrase"] = json!("");
        (android, mac)
    }
    #[test]
    fn legacy_ssh_serialization_is_not_an_edit() {
        let s = Cloud::default();
        let (android, mac) = ssh_pair();
        let mut a = run(&s, &android);
        let mut b = run(&s, &mac);
        assert!(b["uploaded"].is_null() && b["hosts"].as_array().unwrap().len() == 1);
        b["hosts"] = mac["hosts"].clone();
        a["hosts"][0]["name"] = json!("edited");
        run(&s, &a);
        let next = run(&s, &b);
        assert_eq!(next["hosts"][0]["name"], "edited");
        assert_eq!(next["hosts"].as_array().unwrap().len(), 1);
        let mut actual = mac;
        actual["hosts"][0]["credential"]["password"] = json!(uuid("different"));
        assert_eq!(run(&s, &actual)["hosts"].as_array().unwrap().len(), 2);
    }
    #[test]
    fn repair_only_proven_ssh_duplicates() {
        let s = Cloud::default();
        let (mut android, mac) = ssh_pair();
        let source = Snapshot::from_request(&mac)
            .unwrap()
            .items
            .into_iter()
            .find(|i| i.kind == "ssh")
            .unwrap();
        let mut copy = mac["hosts"][0].clone();
        copy["name"] = json!("host (Conflict)");
        let id = uuid(&format!("conflict/{}/{}", source.id, source.revision));
        copy["id"] = json!(id);
        android["hosts"].as_array_mut().unwrap().push(copy.clone());
        let stale = run(&s, &android);
        let fixed = run(&s, &stale);
        assert_eq!(fixed["hosts"].as_array().unwrap().len(), 1);
        assert!(run(&s, &stale)["uploaded"].is_null());
        assert_eq!(run(&s, &android)["hosts"].as_array().unwrap().len(), 1);
        for case in 0..3 {
            let mut r = android.clone();
            match case {
                0 => r["hosts"][1]["id"] = json!(uuid("manual")),
                1 => r["hosts"][0]["credential"]["password"] = json!(uuid("other")),
                _ => {
                    r["postgres"] = json!([{"id":uuid("pg"),"name":"db","group":"dev","host":"example.invalid","user":"demo","port":5432,"database":"db","tls":"verify-full","sshHostID":id}])
                }
            }
            let mut x = Snapshot::from_request(&r).unwrap();
            repair_ssh_copies(&mut x);
            assert_eq!(x.items.iter().filter(|i| i.kind == "ssh").count(), 2);
        }
    }
    #[test]
    fn incremental() {
        let s = Cloud::default();
        let r = request();
        let mut a = run(&s, &r);
        let peer = a.clone();
        assert_eq!(s.files.borrow().len(), 4);
        s.reads.borrow_mut().clear();
        s.writes.borrow_mut().clear();
        s.tags.set(0);
        run(&s, &a);
        assert_eq!(s.tags.get(), 1);
        assert!(s.reads.borrow().is_empty() && s.writes.borrow().is_empty());
        a["notes"][0]["text"] = json!("changed");
        let mut b = run(&s, &a);
        assert_eq!(s.writes.borrow().len(), 2);
        assert_eq!(s.reads.borrow().len(), 2);
        assert_eq!(s.files.borrow().len(), 4);
        s.reads.borrow_mut().clear();
        assert_eq!(run(&s, &peer)["notes"], b["notes"]);
        assert_eq!(s.reads.borrow().len(), 2);
        b["notes"].as_array_mut().unwrap().remove(0);
        run(&s, &b);
        assert_eq!(s.files.borrow().len(), 3);
        assert_eq!(run(&s, &peer)["notes"].as_array().unwrap().len(), 2);
    }
    #[test]
    fn attachment_must_precede_publication() {
        let store = Cloud::default();
        let mut r = request();
        let data = rand::random::<[u8; 32]>();
        let id = hash(&data);
        r["notes"][0]["attachmentKeys"] = json!({id.clone():B64.encode(rand::random::<[u8;32]>())});
        r["notes"][0]["text"] = json!(format!("attachment://{id}"));
        assert_eq!(
            dispatch(&store, &r).unwrap()["requiredUploads"],
            json!([id])
        );
        assert!(store.files.borrow().is_empty());
        let op = json!({"workspaceVersion":4,"attachment":id,"ciphertext":B64.encode(data)});
        assert_eq!(transfer(&store, &op).unwrap()["verified"], true);
        r["verifiedAttachments"] = json!([id]);
        let mut a = run(&store, &r);
        let delete =
            json!({"workspaceVersion":4,"attachment":id,"remove":true,"password":r["password"]});
        assert_eq!(transfer(&store, &delete).unwrap()["retained"], true);
        let mut offline = a.clone();
        a["notes"] = json!([]);
        run(&store, &a);
        assert_eq!(transfer(&store, &delete).unwrap()["removed"], true);
        offline["notes"]
            .as_array_mut()
            .unwrap()
            .iter_mut()
            .for_each(|n| n["title"] = json!("offline"));
        assert_eq!(
            dispatch(&store, &offline).unwrap()["requiredUploads"],
            json!([id])
        );
    }
    #[test]
    fn migration_and_corruption() {
        let s = Cloud::default();
        let mut r = request();
        let bytes = rand::random::<[u8; 32]>();
        let id = hash(&bytes);
        r["notes"][0]["attachmentKeys"] = json!({id.clone():B64.encode(rand::random::<[u8;32]>())});
        r["notes"][0]["text"] = json!(format!("attachment://{id}"));
        let old = crypto::encrypt(
            &serde_json::to_vec(&Snapshot::from_request(&r).unwrap()).unwrap(),
            r["password"].as_str().unwrap(),
        )
        .unwrap();
        s.files.borrow_mut().insert(FILE.into(), old.clone());
        s.files
            .borrow_mut()
            .insert(format!("attachment-{id}.enc"), bytes.to_vec());
        r["notes"] = json!([]);
        let a = run(&s, &r);
        assert_eq!(a["notes"].as_array().unwrap().len(), 3);
        assert_eq!(s.files.borrow()[FILE], old);
        assert_eq!(s.files.borrow()[&format!("v4-attachment-{id}.enc")], bytes);
        let mut bad = a.clone();
        bad["password"] = json!(uuid("wrong"));
        assert!(dispatch(&s, &bad).is_err());
        s.files
            .borrow_mut()
            .iter_mut()
            .find(|(k, _)| k.starts_with("v4-note-"))
            .unwrap()
            .1[0] ^= 1;
        assert!(dispatch(&s, &r).is_err());
        s.files.borrow_mut().remove(INDEX);
        assert!(dispatch(&s, &a).is_err());
    }
    #[test]
    fn conflict_and_failed_publication() {
        let s = Cloud::default();
        s.conflict.set(true);
        let mut a = run(&s, &request());
        assert_eq!(s.files.borrow().len(), 4);
        let mut b = a.clone();
        a["notes"][0]["text"] = json!("left");
        b["notes"][0]["text"] = json!("right");
        run(&s, &a);
        let mut next = run(&s, &b);
        assert_eq!(next["notes"].as_array().unwrap().len(), 4);
        assert_eq!(run(&s, &next)["notes"], next["notes"]);
        s.lose.set(true);
        next["notes"] = json!([]);
        assert!(dispatch(&s, &next).is_err());
        assert_eq!(run(&s, &b)["notes"].as_array().unwrap().len(), 4);
    }
    #[test]
    fn thousand_notes_one_byte() {
        use rand::{RngCore, SeedableRng};
        let store = Cloud::default();
        let mut r = request();
        let mut rng = rand::rngs::StdRng::seed_from_u64(419);
        let mut notes = Vec::new();
        for i in 0..1000 {
            let mut n = r["notes"][0].clone();
            let mut bytes = [0u8; 7680];
            rng.fill_bytes(&mut bytes);
            n["id"] = json!(uuid(&format!("id{i}")));
            n["revision"] = json!(uuid(&format!("r{i}")));
            n["title"] = json!(format!("Note {i}"));
            n["text"] = json!(B64.encode(bytes));
            notes.push(n)
        }
        r["notes"] = json!(notes);
        let legacy_size = |data: &Value| {
            crypto::encrypt(
                &serde_json::to_vec(&Snapshot::from_request(data).unwrap()).unwrap(),
                data["password"].as_str().unwrap(),
            )
            .unwrap()
            .len()
        };
        let old = legacy_size(&r);
        let mut a = run(&store, &r);
        store.reads.borrow_mut().clear();
        store.writes.borrow_mut().clear();
        let mut text = a["notes"][0]["text"].as_str().unwrap().to_string();
        text.replace_range(0..1, "!");
        a["notes"][0]["text"] = json!(text);
        a["notes"][0]["revision"] = json!(uuid("edited"));
        run(&store, &a);
        let bytes: usize = store
            .reads
            .borrow()
            .iter()
            .chain(store.writes.borrow().iter())
            .map(|n| store.files.borrow()[n].len())
            .sum();
        println!(
            "1000 x 10 KiB high entropy sample: {bytes} bytes transferred, {} index bytes",
            store.files.borrow()[INDEX].len()
        );
        println!(
            "V3 modeled traffic {} bytes; V4 stored {} bytes",
            old + 2 * legacy_size(&a),
            store.files.borrow().values().map(Vec::len).sum::<usize>()
        );
        assert_eq!(store.writes.borrow().len(), 2);
        assert_eq!(store.reads.borrow().len(), 2);
        assert!(bytes < 1024 * 1024);
    }
    #[test]
    fn ten_mib_one_byte() {
        let s = Cloud::default();
        let mut r = request();
        let mut notes = vec![];
        for i in 0..10 {
            let mut n = r["notes"][0].clone();
            n["id"] = json!(uuid(&format!("id{i}")));
            n["text"] = json!(format!("{i}{}", "a".repeat(1048575)));
            notes.push(n)
        }
        r["notes"] = json!(notes);
        let mut a = run(&s, &r);
        s.reads.borrow_mut().clear();
        s.writes.borrow_mut().clear();
        a["notes"][0]["text"] = json!(format!(
            "z{}",
            &a["notes"][0]["text"].as_str().unwrap()[1..]
        ));
        run(&s, &a);
        let bytes: usize = s
            .reads
            .borrow()
            .iter()
            .chain(s.writes.borrow().iter())
            .map(|n| s.files.borrow()[n].len())
            .sum();
        println!("10 MiB repetitive sample: {bytes} bytes transferred");
        assert!(bytes < 32768);
        assert_eq!(s.writes.borrow().len(), 2);
    }
}
