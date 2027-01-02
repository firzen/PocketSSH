use base64::{engine::general_purpose::STANDARD, Engine};
use ring::{
    aead, digest,
    rand::{SecureRandom, SystemRandom},
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::Mutex,
};
use tauri::State;
use uuid::Uuid;
use zeroize::{Zeroize, Zeroizing};

use crate::vault::Workspace;

const MAX_BODY: u64 = 2 * 1024 * 1024 + 28;

#[derive(Clone, Deserialize, Serialize)]
struct Note {
    id: Uuid,
    title: String,
    group: String,
    text: String,
    #[serde(flatten)]
    extra: HashMap<String, Value>,
}

impl Drop for Note {
    fn drop(&mut self) {
        self.text.zeroize();
    }
}

#[derive(Clone, Deserialize, Serialize)]
struct Body {
    file: Uuid,
    key: String,
    digest: String,
}

impl Drop for Body {
    fn drop(&mut self) {
        self.key.zeroize();
    }
}

#[derive(Deserialize)]
#[serde(untagged)]
enum DiskArchive {
    Bodies {
        version: u8,
        headers: Vec<Note>,
        bodies: HashMap<Uuid, Body>,
        #[serde(default)]
        groups: Vec<String>,
    },
    Inline {
        version: u8,
        items: Vec<Note>,
        #[serde(default)]
        groups: Vec<String>,
    },
}

#[derive(Clone, Default)]
pub(crate) struct NoteArchive {
    directory: PathBuf,
    notes: Vec<Note>,
    bodies: HashMap<Uuid, Body>,
    groups: Vec<String>,
}

impl NoteArchive {
    pub(crate) fn decode(encoded: Option<&String>, directory: &Path) -> Result<Self, String> {
        let Some(encoded) = encoded else {
            return Ok(Self {
                directory: directory.join("notes-v4"),
                ..Self::default()
            });
        };
        let bytes = Zeroizing::new(STANDARD.decode(encoded).map_err(|_| "便签资料格式无效")?);
        let archive = serde_json::from_slice(&bytes).map_err(|_| "便签资料格式无效")?;
        let (notes, bodies, groups) = match archive {
            DiskArchive::Bodies {
                version: 4,
                headers,
                bodies,
                groups,
            } if headers.len() == bodies.len()
                && headers.iter().all(|note| bodies.contains_key(&note.id)) =>
            {
                (headers, bodies, groups)
            }
            DiskArchive::Inline {
                version: 1,
                items,
                groups,
            } => (items, HashMap::new(), groups),
            _ => return Err("不支持的便签资料版本".into()),
        };
        let ids: HashSet<_> = notes.iter().map(|note| note.id).collect();
        if ids.len() != notes.len()
            || notes
                .iter()
                .any(|note| note.title.trim().is_empty() || note.group.is_empty())
        {
            return Err("便签资料格式无效".into());
        }
        Ok(Self {
            directory: directory.join("notes-v4"),
            notes,
            bodies,
            groups,
        })
    }

    pub(crate) fn groups(&self) -> &[String] {
        &self.groups
    }

    pub(crate) fn has_group(&self, group: &str) -> bool {
        self.groups.iter().any(|name| name == group)
            || self.notes.iter().any(|note| note.group == group)
    }

    pub(crate) fn regroup(
        &mut self,
        source: &str,
        destination: &str,
        note: Option<(Uuid, Option<String>)>,
    ) -> Result<(), String> {
        if let Some((id, revision)) = &note {
            let current = self
                .notes
                .iter()
                .find(|item| item.id == *id)
                .ok_or("便签不存在")?;
            if current.group != source
                || revision.as_deref() != current.extra.get("revision").and_then(Value::as_str)
            {
                return Err("便签已被修改，请重新打开".into());
            }
        } else {
            self.groups.retain(|group| group != source);
            self.groups.push(destination.into());
        }
        for item in &mut self.notes {
            if item.group == source && note.as_ref().is_none_or(|(id, _)| item.id == *id) {
                item.group = destination.into();
                item.extra.insert(
                    "revision".into(),
                    json!(Uuid::new_v4().to_string().to_uppercase()),
                );
                if note.is_some() {
                    item.extra
                        .insert("modified".into(), json!(crate::vault::modified_time()?));
                }
            }
        }
        Ok(())
    }

    pub(crate) fn encode_groups(&self) -> Result<String, String> {
        #[derive(Serialize)]
        struct InlineArchive<'a> {
            version: u8,
            items: &'a [Note],
            groups: &'a [String],
        }

        if self.notes.len() != self.bodies.len() {
            crate::vault::encode_entry(&InlineArchive {
                version: 1,
                items: &self.notes,
                groups: &self.groups,
            })
        } else {
            crate::vault::encode_entry(&self.archive())
        }
    }

    pub(crate) fn list(&self) -> Value {
        Value::Array(
            self.notes
                .iter()
                .map(|note| {
                    json!({
                        "id":note.id.to_string(), "title":note.title, "group":note.group, "revision":note.extra.get("revision")
                    })
                })
                .collect(),
        )
    }

    fn open_body(&self, filename: &str) -> Result<File, String> {
        #[cfg(unix)]
        let file = {
            use std::ffi::CString;
            use std::os::fd::{AsRawFd, FromRawFd};
            use std::os::unix::fs::OpenOptionsExt;
            let dir = OpenOptions::new()
                .read(true)
                .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
                .open(&self.directory)
                .map_err(|_| "便签目录无效")?;
            let filename = CString::new(filename).map_err(|_| "便签正文路径无效")?;
            // The basename contains only a UUID and suffix. Anchor lookup to
            // the already opened directory and reject links at both steps.
            let fd = unsafe {
                libc::openat(
                    dir.as_raw_fd(),
                    filename.as_ptr(),
                    libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
                )
            };
            if fd < 0 {
                return Err("无法读取便签正文".into());
            }
            unsafe { File::from_raw_fd(fd) }
        };
        #[cfg(not(unix))]
        let file = {
            let path = self.directory.join(filename);
            if fs::symlink_metadata(&self.directory)
                .map_err(|_| "便签目录无效")?
                .is_symlink()
                || !fs::symlink_metadata(&path)
                    .map_err(|_| "无法读取便签正文")?
                    .is_file()
                || path
                    .canonicalize()
                    .map_err(|_| "无法读取便签正文")?
                    .parent()
                    != Some(
                        self.directory
                            .canonicalize()
                            .map_err(|_| "便签目录无效")?
                            .as_path(),
                    )
            {
                return Err("便签正文路径无效".into());
            }
            File::open(path).map_err(|_| "无法读取便签正文")?
        };
        if !file.metadata().map_err(|_| "无法读取便签正文")?.is_file() {
            return Err("便签正文必须是普通文件".into());
        }
        Ok(file)
    }

    pub(crate) fn read(&self, id: Uuid) -> Result<String, String> {
        let note = self
            .notes
            .iter()
            .find(|note| note.id == id)
            .ok_or("便签不存在")?;
        let Some(body) = self.bodies.get(&id) else {
            return Ok(note.text.clone());
        };
        self.read_body(body)
    }

    #[cfg(target_os = "macos")]
    pub(crate) fn validate_staged_bodies(mut self, root: &Path) -> Result<(), String> {
        self.directory = root.join("notes-v4");
        for body in self.bodies.values() {
            let _plaintext = Zeroizing::new(self.read_body(body)?);
        }
        Ok(())
    }

    fn read_body(&self, body: &Body) -> Result<String, String> {
        let filename = format!("{}.enc", body.file.to_string().to_uppercase());
        let file = self.open_body(&filename)?;
        let mut sealed = Zeroizing::new(Vec::new());
        file.take(MAX_BODY + 1)
            .read_to_end(&mut sealed)
            .map_err(|_| "无法读取便签正文")?;
        if sealed.len() < 28 || sealed.len() as u64 > MAX_BODY {
            return Err("便签正文格式无效".into());
        }
        let key = Zeroizing::new(STANDARD.decode(&body.key).map_err(|_| "便签密钥无效")?);
        let key = aead::UnboundKey::new(&aead::AES_256_GCM, &key).map_err(|_| "便签密钥无效")?;
        let (nonce, bytes) = sealed.split_at_mut(12);
        let nonce =
            aead::Nonce::try_assume_unique_for_key(nonce).map_err(|_| "便签正文格式无效")?;
        let clear = aead::LessSafeKey::new(key)
            .open_in_place(nonce, aead::Aad::empty(), bytes)
            .map_err(|_| "便签正文验证失败")?;
        let expected = STANDARD.decode(&body.digest).map_err(|_| "便签摘要无效")?;
        if digest::digest(&digest::SHA256, clear).as_ref() != expected {
            return Err("便签正文校验失败".into());
        }
        String::from_utf8(clear.to_vec()).map_err(|_| "便签正文编码无效".into())
    }
}

impl NoteArchive {
    fn stage_body(&self, text: &str, pending: &mut Vec<PathBuf>) -> Result<Body, String> {
        if text.len() as u64 + 28 > MAX_BODY {
            return Err("单条便签超过 2 MiB，未保存".into());
        }
        fs::create_dir_all(&self.directory).map_err(|_| "无法创建便签目录")?;
        if fs::symlink_metadata(&self.directory).is_ok_and(|meta| meta.is_symlink()) {
            return Err("便签目录无效".into());
        }
        let rng = SystemRandom::new();
        let mut key = Zeroizing::new([0u8; 32]);
        let mut nonce = [0u8; 12];
        rng.fill(&mut *key)
            .and_then(|()| rng.fill(&mut nonce))
            .map_err(|_| "无法生成加密材料")?;
        let cipher =
            aead::UnboundKey::new(&aead::AES_256_GCM, &*key).map_err(|_| "便签加密失败")?;
        let mut sealed = Zeroizing::new(text.as_bytes().to_vec());
        aead::LessSafeKey::new(cipher)
            .seal_in_place_append_tag(
                aead::Nonce::assume_unique_for_key(nonce),
                aead::Aad::empty(),
                &mut *sealed,
            )
            .map_err(|_| "便签加密失败")?;
        let file = Uuid::new_v4();
        let path = self
            .directory
            .join(format!("{}.enc", file.to_string().to_uppercase()));
        let mut options = OpenOptions::new();
        options.create_new(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut target = options.open(&path).map_err(|_| "创建便签正文失败")?;
        pending.push(path);
        target
            .write_all(&nonce)
            .and_then(|()| target.write_all(&sealed))
            .and_then(|()| target.sync_all())
            .map_err(|_| "写入便签正文失败")?;
        Ok(Body {
            file,
            key: STANDARD.encode(key.as_slice()),
            digest: STANDARD.encode(digest::digest(&digest::SHA256, text.as_bytes())),
        })
    }

    fn stage_save(
        &self,
        id: Uuid,
        revision: Option<String>,
        text: &str,
        pending: &mut Vec<PathBuf>,
    ) -> Result<Self, String> {
        let original = self
            .notes
            .iter()
            .find(|note| note.id == id)
            .ok_or("便签不存在")?;
        if revision.as_deref() != original.extra.get("revision").and_then(Value::as_str) {
            return Err("便签已被修改，请重新打开".into());
        }
        let mut headers = self.notes.clone();
        let mut bodies = self.bodies.clone();
        for note in &mut headers {
            if note.id == id {
                bodies.insert(id, self.stage_body(text, pending)?);
                note.extra.insert(
                    "revision".into(),
                    json!(Uuid::new_v4().to_string().to_uppercase()),
                );
                note.extra
                    .insert("modified".into(), json!(crate::vault::modified_time()?));
            } else if let std::collections::hash_map::Entry::Vacant(entry) = bodies.entry(note.id) {
                entry.insert(self.stage_body(&note.text, pending)?);
            }
            note.text.zeroize();
            note.text.clear();
        }
        Ok(Self {
            directory: self.directory.clone(),
            notes: headers,
            bodies,
            groups: self.groups.clone(),
        })
    }

    fn archive(&self) -> impl Serialize + '_ {
        #[derive(Serialize)]
        struct Archive<'a> {
            version: u8,
            headers: &'a [Note],
            groups: &'a [String],
            bodies: HashMap<String, &'a Body>,
        }
        Archive {
            version: 4,
            headers: &self.notes,
            groups: &self.groups,
            bodies: self
                .bodies
                .iter()
                .map(|(id, body)| (id.to_string().to_uppercase(), body))
                .collect(),
        }
    }
}

pub(crate) fn save_workspace_note(
    workspace: &mut Workspace,
    id: Uuid,
    revision: Option<String>,
    text: &str,
) -> Result<Value, String> {
    let mut pending = Vec::new();
    let result = (|| {
        let next = workspace
            .notes
            .stage_save(id, revision, text, &mut pending)?;
        let revision = next
            .notes
            .iter()
            .find(|note| note.id == id)
            .and_then(|note| note.extra.get("revision"))
            .cloned()
            .ok_or("便签版本无效")?;
        let obsolete = workspace.notes.bodies.get(&id).map(|body| body.file);
        workspace.replace_account("workspace-notes.v3", &next.archive())?;
        workspace.notes = next;
        if let Some(file) = obsolete {
            if !workspace
                .notes
                .bodies
                .values()
                .any(|body| body.file == file)
            {
                let filename = format!("{}.enc", file.to_string().to_uppercase());
                let _ = fs::remove_file(workspace.notes.directory.join(filename));
            }
        }
        Ok(revision)
    })();
    if result.is_err() {
        for path in pending {
            let _ = fs::remove_file(path);
        }
    }
    result
}

pub(crate) fn duplicate_workspace_note(
    workspace: &mut Workspace,
    id: Uuid,
    revision: Option<String>,
    suffix: &str,
) -> Result<Value, String> {
    let archive = &workspace.notes;
    let mut copy = archive
        .notes
        .iter()
        .find(|note| note.id == id)
        .ok_or("便签不存在")?
        .clone();
    if revision.as_deref() != copy.extra.get("revision").and_then(Value::as_str) {
        return Err("便签已被修改，请重新打开".into());
    }
    let text = Zeroizing::new(archive.read(id)?);
    copy.title = format!("{} {}", copy.title, suffix);
    append_note_copy(workspace, copy, &text)
}

fn append_note_copy(workspace: &mut Workspace, mut copy: Note, text: &str) -> Result<Value, String> {
    let archive = &workspace.notes;
    copy.id = Uuid::new_v4();
    let revision = Uuid::new_v4().to_string().to_uppercase();
    copy.extra.insert("revision".into(), json!(revision));
    copy.extra
        .insert("modified".into(), json!(crate::vault::modified_time()?));
    copy.text.zeroize();
    copy.text.clear();
    let metadata = json!({
        "id": copy.id, "title": copy.title, "group": copy.group, "revision": revision
    });
    let mut next = NoteArchive {
        directory: archive.directory.clone(),
        notes: archive.notes.clone(),
        bodies: archive.bodies.clone(),
        groups: archive.groups.clone(),
    };
    let mut pending = Vec::new();
    let result = (|| {
        let archive = &workspace.notes;
        for note in &mut next.notes {
            if let std::collections::hash_map::Entry::Vacant(entry) = next.bodies.entry(note.id) {
                entry.insert(archive.stage_body(&note.text, &mut pending)?);
            }
            note.text.zeroize();
            note.text.clear();
        }
        next.bodies
            .insert(copy.id, archive.stage_body(text, &mut pending)?);
        next.notes.push(copy);
        workspace.replace_account("workspace-notes.v3", &next.archive())?;
        workspace.notes = next;
        Ok(metadata)
    })();
    if result.is_err() {
        for path in pending {
            let _ = fs::remove_file(path);
        }
    }
    result
}

#[tauri::command]
pub(crate) async fn preserve_sync_draft(
    app: tauri::AppHandle,
    window: tauri::WebviewWindow,
    title: String,
    group: String,
    text: String,
) -> Result<Value, String> {
    use tauri::Manager;
    let text = Zeroizing::new(text);
    if window.label() != "main" || title.trim().is_empty() || group.trim().is_empty() {
        return Err("便签草稿资料无效".into());
    }
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<Mutex<Workspace>>();
        let mut workspace = state.lock().map_err(|_| "工作区状态不可用")?;
        let copy = Note {
            id: Uuid::nil(),
            title: format!("{title} (Conflict)"),
            group,
            text: String::new(),
            extra: HashMap::new(),
        };
        append_note_copy(&mut workspace, copy, &text)
    })
    .await
    .map_err(|_| "无法保存冲突草稿")?
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub(crate) enum NoteChange {
    Create {
        title: String,
        group: String,
    },
    Rename {
        id: Uuid,
        revision: Option<String>,
        title: String,
        group: String,
    },
    Delete {
        id: Uuid,
        revision: Option<String>,
    },
}

pub(crate) fn change_workspace_note(
    workspace: &mut Workspace,
    change: NoteChange,
) -> Result<Value, String> {
    let mut next = workspace.notes.clone();
    let name = |title: String, group: String| -> Result<(String, String), String> {
        let title = title.trim();
        if title.is_empty() {
            return Err("请输入便签名称".into());
        }
        let group = group.trim();
        Ok((
            title.into(),
            if group.is_empty() {
                "未分组".into()
            } else {
                group.into()
            },
        ))
    };
    let obsolete;
    let metadata;
    match change {
        NoteChange::Create { title, group } => {
            let (title, group) = name(title, group)?;
            let id = Uuid::new_v4();
            let revision = Uuid::new_v4().to_string().to_uppercase();
            let modified = crate::vault::modified_time()?;
            metadata = json!({"id":id,"title":title,"group":group,"revision":revision});
            next.notes.push(Note {
                id,
                title,
                group,
                text: String::new(),
                extra: HashMap::from([
                    ("revision".into(), json!(revision)),
                    ("modified".into(), json!(modified)),
                ]),
            });
            obsolete = None;
        }
        NoteChange::Rename {
            id,
            revision,
            title,
            group,
        } => {
            let (title, group) = name(title, group)?;
            let note = next
                .notes
                .iter_mut()
                .find(|note| note.id == id)
                .ok_or("便签不存在")?;
            if revision.as_deref() != note.extra.get("revision").and_then(Value::as_str) {
                return Err("便签已被修改，请重新打开".into());
            }
            let revision = Uuid::new_v4().to_string().to_uppercase();
            note.title = title;
            note.group = group;
            note.extra.insert("revision".into(), json!(revision));
            note.extra
                .insert("modified".into(), json!(crate::vault::modified_time()?));
            metadata = json!({"id":id,"title":note.title,"group":note.group,"revision":revision});
            obsolete = None;
        }
        NoteChange::Delete { id, revision } => {
            let note = next
                .notes
                .iter()
                .find(|note| note.id == id)
                .ok_or("便签不存在")?;
            if revision.as_deref() != note.extra.get("revision").and_then(Value::as_str) {
                return Err("便签已被修改，请重新打开".into());
            }
            next.notes.retain(|note| note.id != id);
            obsolete = next.bodies.remove(&id).map(|body| body.file);
            metadata = Value::Null;
        }
    }
    let mut pending = Vec::new();
    let result = (|| {
        for note in &mut next.notes {
            if let std::collections::hash_map::Entry::Vacant(entry) = next.bodies.entry(note.id) {
                entry.insert(workspace.notes.stage_body(&note.text, &mut pending)?);
            }
            note.text.zeroize();
            note.text.clear();
        }
        workspace.replace_account("workspace-notes.v3", &next.archive())?;
        workspace.notes = next;
        if let Some(file) = obsolete {
            if !workspace
                .notes
                .bodies
                .values()
                .any(|body| body.file == file)
            {
                let filename = format!("{}.enc", file.to_string().to_uppercase());
                let _ = fs::remove_file(workspace.notes.directory.join(filename));
            }
        }
        Ok(metadata)
    })();
    if result.is_err() {
        for path in pending {
            let _ = fs::remove_file(path);
        }
    }
    result
}

#[tauri::command]
pub(crate) async fn change_note(
    app: tauri::AppHandle,
    change: NoteChange,
) -> Result<Value, String> {
    use tauri::Manager;
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<Mutex<Workspace>>();
        let mut workspace = state.lock().map_err(|_| "工作区状态不可用")?;
        change_workspace_note(&mut workspace, change)
    })
    .await
    .map_err(|_| "无法更新便签")?
}

#[tauri::command]
pub(crate) async fn duplicate_note(
    app: tauri::AppHandle,
    id: String,
    revision: Option<String>,
    suffix: String,
) -> Result<Value, String> {
    use tauri::Manager;
    let id = Uuid::parse_str(&id).map_err(|_| "便签编号无效")?;
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<Mutex<Workspace>>();
        let mut workspace = state.lock().map_err(|_| "工作区状态不可用")?;
        duplicate_workspace_note(&mut workspace, id, revision, &suffix)
    })
    .await
    .map_err(|_| "无法复制便签")?
}

#[tauri::command]
pub(crate) async fn save_note(
    app: tauri::AppHandle,
    id: String,
    revision: Option<String>,
    text: String,
) -> Result<Value, String> {
    use tauri::Manager;
    let text = Zeroizing::new(text);
    let id = Uuid::parse_str(&id).map_err(|_| "便签编号无效")?;
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<Mutex<Workspace>>();
        let mut workspace = state.lock().map_err(|_| "工作区状态不可用")?;
        save_workspace_note(&mut workspace, id, revision, &text)
    })
    .await
    .map_err(|_| "无法保存便签")?
}

#[tauri::command]
pub(crate) async fn read_note(
    id: String,
    workspace: State<'_, Mutex<Workspace>>,
) -> Result<String, String> {
    let id = Uuid::parse_str(&id).map_err(|_| "便签编号无效")?;
    workspace
        .lock()
        .map_err(|_| "工作区状态不可用")?
        .notes
        .read(id)
}

#[cfg(test)]
mod tests {
    use super::*;
    use ring::rand::{SecureRandom, SystemRandom};
    use std::fs;

    #[test]
    fn reads_swift_combined_body_and_rejects_modified_ciphertext() {
        let directory = std::env::temp_dir().join(format!("pocketssh-note-{}", Uuid::new_v4()));
        let bodies = directory.join("notes-v4");
        fs::create_dir_all(&bodies).unwrap();
        let id = Uuid::new_v4();
        let file = Uuid::new_v4();
        let key = Zeroizing::new({
            let mut key = [0_u8; 32];
            SystemRandom::new().fill(&mut key).unwrap();
            key
        });
        let mut nonce = [0_u8; 12];
        SystemRandom::new().fill(&mut nonce).unwrap();
        let text = "# 中文便签";
        let mut combined = text.as_bytes().to_vec();
        let cipher = aead::UnboundKey::new(&aead::AES_256_GCM, &*key).unwrap();
        aead::LessSafeKey::new(cipher)
            .seal_in_place_append_tag(
                aead::Nonce::assume_unique_for_key(nonce),
                aead::Aad::empty(),
                &mut combined,
            )
            .unwrap();
        let mut body = nonce.to_vec();
        body.append(&mut combined);
        let path = bodies.join(format!("{}.enc", file.to_string().to_uppercase()));
        fs::write(&path, &body).unwrap();
        let mut archive = json!({
            "version":4,"headers":[{"id":id,"title":"Local note","group":"General","text":""}],
            "bodies":{(id.to_string().to_uppercase()):{
                "file":file,"key":STANDARD.encode(key.as_slice()),
                "digest":STANDARD.encode(digest::digest(&digest::SHA256,text.as_bytes()))
            }}
        });
        let encoded = Zeroizing::new(STANDARD.encode(archive.to_string()));
        if let Value::String(key) = &mut archive["bodies"][id.to_string().to_uppercase()]["key"] {
            key.zeroize();
        }
        let notes = NoteArchive::decode(Some(&*encoded), &directory).unwrap();
        assert_eq!(notes.read(id).unwrap(), text);
        assert!(notes.list()[0].get("text").is_none());
        #[cfg(unix)]
        {
            use std::os::unix::fs::symlink;
            let moved = directory.join("moved");
            fs::rename(&bodies, &moved).unwrap();
            symlink(&moved, &bodies).unwrap();
            assert!(notes.read(id).is_err());
            fs::remove_file(&bodies).unwrap();
            fs::rename(&moved, &bodies).unwrap();

            let moved_file = directory.join("moved.enc");
            fs::rename(&path, &moved_file).unwrap();
            symlink(&moved_file, &path).unwrap();
            assert!(notes.read(id).is_err());
            fs::remove_file(&path).unwrap();
            fs::rename(&moved_file, &path).unwrap();
        }
        body[13] ^= 1;
        fs::write(&path, &body).unwrap();
        assert!(notes.read(id).is_err());
        fs::remove_dir_all(directory).unwrap();
    }
}

impl NoteArchive {
    pub(crate) fn sync_items(&self) -> Result<Vec<Value>, String> {
        self.notes
            .iter()
            .map(|note| {
                let mut value = serde_json::to_value(note).map_err(|_| "便签编码失败")?;
                value["text"] = json!(self.read(note.id)?);
                Ok(value)
            })
            .collect()
    }

    pub(crate) fn remove_replaced_bodies(&self, replacement: &Self) {
        let retained: HashSet<_> = replacement.bodies.values().map(|body| body.file).collect();
        for body in self.bodies.values() {
            if !retained.contains(&body.file) {
                let filename = format!("{}.enc", body.file.to_string().to_uppercase());
                let _ = fs::remove_file(self.directory.join(filename));
            }
        }
    }

    pub(crate) fn stage_synced(
        &self,
        items: Value,
        groups: Vec<String>,
        pending: &mut Vec<PathBuf>,
    ) -> Result<Self, String> {
        let mut notes: Vec<Note> = serde_json::from_value(items).map_err(|_| "便签资料无效")?;
        let mut bodies = HashMap::new();
        for note in &mut notes {
            let body = match self.bodies.get(&note.id) {
                Some(body) if self.read(note.id)? == note.text => body.clone(),
                _ => self.stage_body(&note.text, pending)?,
            };
            if bodies.insert(note.id, body).is_some() {
                return Err("便签编号重复".into());
            }
            note.text.zeroize();
            note.text.clear();
        }
        Ok(Self { directory: self.directory.clone(), notes, bodies, groups })
    }
}
