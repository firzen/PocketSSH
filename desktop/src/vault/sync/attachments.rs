use super::*;
use crate::note_panels::{
    attachment_ids, open_sealed_attachment, read_attachment, read_sealed_attachment,
};
use std::io::ErrorKind;

type Keys = BTreeMap<String, Zeroizing<Vec<u8>>>;

const INVALID: &str = "便签附件资料无效";
const CACHE_ERROR: &str = "无法保存下载的便签附件";

pub(super) struct Attachments {
    directory: PathBuf,
    known: BTreeSet<String>,
    pending: BTreeSet<String>,
    keys: Keys,
    verified: BTreeSet<String>,
    checked: Keys,
    staged: StagedFiles,
}

fn refs(note: &Value) -> Result<BTreeSet<&str>, String> {
    Ok(attachment_ids(note["text"].as_str().ok_or(INVALID)?).collect())
}

impl Attachments {
    pub(super) fn prepare(
        workspace: &Workspace,
        account: &str,
        notes: &mut [Value],
    ) -> Result<Self, String> {
        let store = workspace.store.as_ref().ok_or("请先解锁工作区")?;
        let known = decode_account(store.archive.entries.get(&format!("{account}.attachments")))?
            .unwrap_or_default();
        let pending = decode_account(
            store
                .archive
                .entries
                .get(&format!("{account}.attachments.pending")),
        )?
        .unwrap_or_default();
        let mut keys = Keys::new();
        for note in notes {
            let mut manifest = BTreeMap::new();
            for id in refs(note)? {
                if !keys.contains_key(id) {
                    let (_, key) = workspace.attachment_material(id)?;
                    if key.len() != 32 {
                        return Err(INVALID.into());
                    }
                    keys.insert(id.to_owned(), key);
                }
                manifest.insert(id.to_owned(), STANDARD.encode(&*keys[id]));
            }
            if manifest.is_empty() {
                note.as_object_mut()
                    .ok_or(INVALID)?
                    .remove("attachmentKeys");
            } else {
                note["attachmentKeys"] = json!(manifest);
            }
        }
        Ok(Self {
            directory: workspace.attachment_directory()?,
            known,
            pending,
            keys,
            verified: BTreeSet::new(),
            checked: Keys::new(),
            staged: StagedFiles::default(),
        })
    }

    pub(super) fn upload_new(&mut self, transport: &Value, rebuild: bool) -> Result<(), String> {
        let ids: Vec<_> = self
            .keys
            .keys()
            .filter(|id| rebuild || !self.known.contains(*id))
            .cloned()
            .collect();
        for id in ids {
            self.upload(transport, &id)?;
        }
        Ok(())
    }

    pub(super) fn upload_required(
        &mut self,
        transport: &Value,
        missing: &Value,
    ) -> Result<(), String> {
        let ids = missing.as_array().ok_or(INVALID)?;
        if ids.is_empty() {
            return Err(INVALID.into());
        }
        for id in ids {
            let id = id.as_str().ok_or(INVALID)?;
            if self.verified.contains(id) {
                return Err(INVALID.into());
            }
            self.upload(transport, id)?;
        }
        Ok(())
    }

    fn upload(&mut self, transport: &Value, id: &str) -> Result<(), String> {
        let key = self.keys.get(id).ok_or(INVALID)?;
        let sealed = read_sealed_attachment(&self.directory, id)?;
        // A matching digest alone cannot detect an unusable archive key.
        open_sealed_attachment(Zeroizing::new(sealed.to_vec()), id, key)?;
        let result = {
            let mut request = transport.clone();
            request["attachment"] = json!(id);
            request["ciphertext"] = json!(STANDARD.encode(&*sealed));
            call(request)?
        };
        if result["verified"] != true {
            return Err("云端附件验证失败".into());
        }
        self.verified.insert(id.to_owned());
        self.checked.insert(id.to_owned(), key.clone());
        Ok(())
    }

    pub(super) fn authorize(&self, request: &mut Value) {
        request["verifiedAttachments"] = json!(self.verified);
        request["stagedAttachmentKeys"] = json!(self
            .checked
            .iter()
            .map(|(id, key)| (id, STANDARD.encode(&**key)))
            .collect::<BTreeMap<_, _>>());
    }

    pub(super) fn stage_required(
        &mut self,
        transport: &Value,
        missing: Value,
    ) -> Result<(), String> {
        let ids: BTreeMap<String, String> = serde_json::from_value(missing).map_err(|_| INVALID)?;
        if ids.is_empty() {
            return Err(INVALID.into());
        }
        self.stage_keys(transport, decode_keys(ids)?)
    }

    fn stage_keys(&mut self, transport: &Value, keys: Keys) -> Result<(), String> {
        for (id, key) in keys {
            if let Some(verified) = self.checked.get(&id) {
                if **verified != *key {
                    return Err(INVALID.into());
                }
                continue;
            }
            let target = self.directory.join(format!("{id}.enc"));
            match fs::symlink_metadata(&target) {
                Ok(_) => {
                    read_attachment(&self.directory, &id, &key)?;
                }
                Err(error) if error.kind() == ErrorKind::NotFound => {
                    let mut result = {
                        let mut request = transport.clone();
                        request["attachment"] = json!(id);
                        call(request)?
                    };
                    let Value::String(encoded) = result["ciphertext"].take() else {
                        return Err(INVALID.into());
                    };
                    let encoded = Zeroizing::new(encoded);
                    let sealed =
                        Zeroizing::new(STANDARD.decode(encoded.as_bytes()).map_err(|_| INVALID)?);
                    open_sealed_attachment(Zeroizing::new(sealed.to_vec()), &id, &key)?;
                    self.staged.stage(&self.directory, target, &sealed)?;
                }
                Err(_) => return Err(CACHE_ERROR.into()),
            }
            self.checked.insert(id, key);
        }
        Ok(())
    }

    pub(super) fn receive(
        &mut self,
        transport: &Value,
        notes: &mut Value,
    ) -> Result<Received, String> {
        let mut keys = Keys::new();
        for note in notes.as_array_mut().ok_or("同步便签资料无效")? {
            let expected: BTreeSet<_> = refs(note)?.into_iter().map(str::to_owned).collect();
            let manifest: BTreeMap<String, String> = note
                .as_object_mut()
                .ok_or(INVALID)?
                .remove("attachmentKeys")
                .map(serde_json::from_value)
                .transpose()
                .map_err(|_| INVALID)?
                .unwrap_or_default();
            if !expected.iter().eq(manifest.keys()) {
                return Err(INVALID.into());
            }
            for (id, key) in decode_keys(manifest)? {
                if keys.get(&id).is_some_and(|previous| **previous != *key) {
                    return Err(INVALID.into());
                }
                keys.insert(id, key);
            }
        }
        // A pull-only response cannot publish anything and may skip the preflight.
        // Verify and stage its attachments before touching the local archive.
        self.stage_keys(transport, keys.clone())?;
        self.pending.extend(self.known.iter().cloned());
        self.pending.retain(|id| !keys.contains_key(id));
        Ok(Received {
            keys,
            files: std::mem::take(&mut self.staged),
        })
    }

    pub(super) fn has_cleanup(&self) -> bool {
        !self.pending.is_empty()
    }

    pub(super) fn cleanup(&self, transport: &Value, password: &str) -> bool {
        self.pending.iter().all(|id| {
            {
                let mut request = transport.clone();
                request["attachment"] = json!(id);
                request["password"] = json!(password);
                request["remove"] = json!(true);
                call(request)
            }
            .is_ok_and(|result| result["removed"] == true || result["retained"] == true)
        })
    }
}

fn decode_keys(manifest: BTreeMap<String, String>) -> Result<Keys, String> {
    manifest
        .into_iter()
        .map(|(id, encoded)| {
            let valid_id = id.len() == 64
                && id
                    .bytes()
                    .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'));
            let encoded = Zeroizing::new(encoded);
            let key = Zeroizing::new(STANDARD.decode(encoded.as_bytes()).map_err(|_| INVALID)?);
            if !valid_id || key.len() != 32 {
                return Err(INVALID.into());
            }
            Ok((id, key))
        })
        .collect()
}

#[derive(Default)]
struct StagedFiles(Vec<(PathBuf, PathBuf)>);

impl Drop for StagedFiles {
    fn drop(&mut self) {
        for (temporary, _) in &self.0 {
            let _ = fs::remove_file(temporary);
        }
    }
}

impl StagedFiles {
    fn stage(&mut self, directory: &Path, target: PathBuf, bytes: &[u8]) -> Result<(), String> {
        let mut builder = fs::DirBuilder::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            builder.mode(0o700);
        }
        match builder.create(directory) {
            Ok(()) => (),
            Err(error) if error.kind() == ErrorKind::AlreadyExists => (),
            Err(_) => return Err(CACHE_ERROR.into()),
        }
        if !fs::symlink_metadata(directory)
            .map_err(|_| CACHE_ERROR)?
            .is_dir()
        {
            return Err(CACHE_ERROR.into());
        }
        let temporary = directory.join(format!(".sync-{}", uuid::Uuid::new_v4()));
        let mut options = OpenOptions::new();
        options.create_new(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&temporary).map_err(|_| CACHE_ERROR)?;
        self.0.push((temporary, target));
        file.write_all(bytes)
            .and_then(|()| file.sync_all())
            .map_err(|_| CACHE_ERROR.into())
    }
}

pub(super) struct Received {
    keys: Keys,
    files: StagedFiles,
}

impl Received {
    pub(super) fn install(&self, directory: &Path) -> Result<(), String> {
        for (temporary, target) in &self.files.0 {
            let id = target
                .file_stem()
                .and_then(|id| id.to_str())
                .ok_or(INVALID)?;
            let Some(secret) = self.keys.get(id) else {
                continue;
            };
            // Never replace an existing cache entry, including one concurrently installed.
            match fs::hard_link(temporary, target) {
                Ok(()) => (),
                Err(error) if error.kind() == ErrorKind::AlreadyExists => {
                    read_attachment(directory, id, secret)?;
                }
                Err(_) => return Err(CACHE_ERROR.into()),
            }
        }
        Ok(())
    }

    pub(super) fn entries(
        &self,
        account: &str,
        attachments: &Attachments,
    ) -> Result<Vec<(String, String)>, String> {
        let mut entries = vec![
            (
                format!("{account}.attachments"),
                encode_entry(&self.keys.keys().collect::<Vec<_>>())?,
            ),
            (
                format!("{account}.attachments.pending"),
                encode_entry(&attachments.pending)?,
            ),
        ];
        entries.extend(
            self.keys
                .iter()
                .map(|(id, key)| (format!("attachment.{id}"), STANDARD.encode(&**key))),
        );
        Ok(entries)
    }
}
