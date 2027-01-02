pub(crate) mod authenticator;
pub(crate) mod database_profiles;
pub(crate) mod onedrive;
pub(crate) mod sync;
#[cfg(target_os = "macos")]
mod pasteboard;
#[cfg(target_os = "windows")]
#[path = "vault/pasteboard_windows.rs"]
mod pasteboard;
#[cfg(target_os = "windows")]
pub(crate) use pasteboard::clear_before_exit as clear_clipboard_before_exit;
#[cfg(target_os = "macos")]
mod legacy;
#[cfg(target_os = "macos")]
mod keychain;

use base64::{engine::general_purpose::STANDARD, Engine};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::Mutex,
};
use tauri::{AppHandle, Manager, State};
use zeroize::{Zeroize, Zeroizing};

use crate::{call, start_session, TerminalState};

#[derive(Clone, Default, Deserialize, Serialize)]
pub(crate) struct Credentials {
    #[serde(default, deserialize_with = "nullable_string")]
    pub(crate) password: String,
    #[serde(default, deserialize_with = "nullable_string")]
    pub(crate) pem: String,
    #[serde(default, deserialize_with = "nullable_string")]
    pub(crate) passphrase: String,
}

fn nullable_string<'de, D: serde::Deserializer<'de>>(deserializer: D) -> Result<String, D::Error> {
    Ok(Option::<String>::deserialize(deserializer)?.unwrap_or_default())
}

impl Credentials {
    fn usable(&self) -> bool {
        !self.password.is_empty() || !self.pem.is_empty()
    }
}

impl Drop for Credentials {
    fn drop(&mut self) {
        self.password.zeroize();
        self.pem.zeroize();
        self.passphrase.zeroize();
    }
}

#[derive(Clone, Deserialize, Serialize)]
struct Host {
    #[serde(default = "new_id", deserialize_with = "decode_id")]
    id: String,
    name: String,
    address: String,
    port: u16,
    user: String,
    #[serde(default = "unfiled", deserialize_with = "decode_group")]
    group: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    credential: Option<Credentials>,
    #[serde(flatten)]
    extra: HashMap<String, Value>,
}

fn new_id() -> String {
    uuid::Uuid::new_v4().to_string().to_uppercase()
}

fn decode_id<'de, D: serde::Deserializer<'de>>(deserializer: D) -> Result<String, D::Error> {
    let id = Option::<uuid::Uuid>::deserialize(deserializer)?;
    Ok(id
        .map(|id| id.to_string().to_uppercase())
        .unwrap_or_else(new_id))
}

fn decode_group<'de, D: serde::Deserializer<'de>>(deserializer: D) -> Result<String, D::Error> {
    Ok(Option::<String>::deserialize(deserializer)?.unwrap_or_else(unfiled))
}

fn unfiled() -> String {
    "未分组".into()
}

#[derive(Default)]
pub(crate) struct Workspace {
    hosts: Vec<Host>,
    store: Option<UnlockedArchive>,
    pub(crate) notes: crate::notes::NoteArchive,
}

impl Workspace {
    pub(crate) fn attachment_material(
        &self,
        id: &str,
    ) -> Result<(PathBuf, Zeroizing<Vec<u8>>), &'static str> {
        let store = self.store.as_ref().ok_or("请先解锁工作区")?;
        let directory = store.path.parent().ok_or("工作区目录无效")?;
        let encoded = store
            .archive
            .entries
            .get(&format!("attachment.{id}"))
            .ok_or("附件密钥缺失")?;
        let key = Zeroizing::new(STANDARD.decode(encoded).map_err(|_| "附件密钥无效")?);
        Ok((directory.join("attachments"), key))
    }

    pub(crate) fn attachment_directory(&self) -> Result<PathBuf, &'static str> {
        self.store
            .as_ref()
            .ok_or("请先解锁工作区")?
            .path
            .parent()
            .map(|parent| parent.join("attachments"))
            .ok_or("工作区目录无效")
    }

    pub(crate) fn indexed_attachment(&self, digest: &str) -> Option<String> {
        let encoded = self
            .store
            .as_ref()?
            .archive
            .entries
            .get(&format!("attachment-index.{digest}"))?;
        String::from_utf8(STANDARD.decode(encoded).ok()?).ok()
    }

    pub(crate) fn store_attachment_key(
        &mut self,
        id: &str,
        digest: &str,
        key: &[u8],
    ) -> Result<(), String> {
        let account = format!("attachment.{id}");
        let index = format!("attachment-index.{digest}");
        self.store
            .as_mut()
            .ok_or("请先解锁工作区")?
            .replace_entries([
                (account.as_str(), STANDARD.encode(key)),
                (index.as_str(), STANDARD.encode(id)),
            ])
    }

    pub(crate) fn replace_account(
        &mut self,
        account: &str,
        value: &impl Serialize,
    ) -> Result<(), String> {
        self.store
            .as_mut()
            .ok_or("请先解锁工作区")?
            .replace_account(account, value)
    }
}

pub(crate) fn modified_time() -> Result<f64, String> {
    Ok(std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_err(|_| "系统时间无效")?
        .as_secs_f64()
        - 978_307_200.0)
}

pub(crate) fn encode_entry(data: &impl Serialize) -> Result<String, String> {
    let bytes = Zeroizing::new(serde_json::to_vec(data).map_err(|_| "工作区编码失败")?);
    Ok(STANDARD.encode(&*bytes))
}

struct UnlockedArchive {
    path: PathBuf,
    password: Zeroizing<String>,
    image: Vec<u8>,
    archive: Archive,
}

// Swift stores PostgreSQL and MySQL profiles in the same account.
const DATABASE_ACCOUNT: &str = "postgres-profiles.v1";
const AUTHENTICATOR_ACCOUNT: &str = "authenticators.v1";

type GroupedRecords = Vec<serde_json::Map<String, Value>>;

fn profile_groups(records: &GroupedRecords) -> impl Iterator<Item = &str> {
    records
        .iter()
        .filter_map(|record| record.get("group").and_then(Value::as_str))
}

impl UnlockedArchive {
    fn grouped_records(&self, account: &str) -> Result<GroupedRecords, String> {
        Ok(decode_account(self.archive.entries.get(account))?.unwrap_or_default())
    }

    fn group_names(&self) -> Result<Vec<String>, String> {
        let databases = self.grouped_records(DATABASE_ACCOUNT)?;
        let authenticators = self.grouped_records(AUTHENTICATOR_ACCOUNT)?;
        Ok(profile_groups(&databases)
            .chain(profile_groups(&authenticators))
            .map(str::to_owned)
            .collect())
    }

    fn linked_database(&self, host: &str) -> Result<bool, String> {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct TunnelReference {
            #[serde(rename = "sshHostID")]
            ssh_host_id: Option<String>,
        }
        let profiles: Vec<TunnelReference> =
            decode_account(self.archive.entries.get(DATABASE_ACCOUNT))?.unwrap_or_default();
        Ok(profiles.iter().any(|profile| {
            profile
                .ssh_host_id
                .as_deref()
                .is_some_and(|id| id.eq_ignore_ascii_case(host))
        }))
    }

    fn replace_account(&mut self, account: &str, data: &impl Serialize) -> Result<(), String> {
        self.replace_entries([(account, encode_entry(data)?)])
    }

    fn replace_entries<'a>(
        &mut self,
        entries: impl IntoIterator<Item = (&'a str, String)>,
    ) -> Result<(), String> {
        self.replace_entries_with_password(entries, None)
    }

    fn replace_entries_with_password<'a>(
        &mut self,
        entries: impl IntoIterator<Item = (&'a str, String)>,
        password: Option<&str>,
    ) -> Result<(), String> {
        let mut next = self.archive.clone();
        for (account, encoded) in entries {
            if let Some(mut previous) = next.entries.insert(account.into(), encoded) {
                previous.zeroize();
            }
        }
        let plaintext = Zeroizing::new(serde_json::to_vec(&next).map_err(|_| "工作区编码失败")?);
        let result = call(
            json!({"op":"vault_encrypt","password":password.unwrap_or(self.password.as_str()),"bytes":STANDARD.encode(&*plaintext)}),
        )?;
        let encrypted = STANDARD
            .decode(result["bytes"].as_str().ok_or("加密响应无效")?)
            .map_err(|_| "加密响应无效")?;

        let parent = self.path.parent().ok_or("工作区目录无效")?;
        let lock_path = parent.join(".workspace-write.lock");
        if fs::symlink_metadata(&lock_path).is_ok_and(|m| !m.is_file() || m.is_symlink()) {
            return Err("工作区锁文件无效".into());
        }
        let lock = OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(&lock_path)
            .map_err(|_| "无法打开工作区锁")?;
        lock.lock().map_err(|_| "无法锁定工作区文件")?;
        if fs::symlink_metadata(&self.path).is_ok_and(|m| !m.is_file() || m.is_symlink())
            || read_image(&self.path)? != self.image
        {
            return Err("本机资料已被其他实例修改，请重新解锁".into());
        }
        let temporary = parent.join(format!(".write-{}", uuid::Uuid::new_v4()));
        let mut options = OpenOptions::new();
        options.create_new(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options
            .open(&temporary)
            .map_err(|_| "无法创建本机加密文件")?;
        let written = file.write_all(&encrypted).and_then(|_| file.sync_all());
        drop(file);
        let replaced = written.and_then(|()| fs::rename(&temporary, &self.path));
        if replaced.is_err() {
            let _ = fs::remove_file(&temporary);
            return Err("无法保存本机加密文件，原资料保持不变".into());
        }
        self.image = encrypted;
        self.archive = next;
        if let Some(password) = password {
            self.password = Zeroizing::new(password.to_owned());
        }
        Ok(())
    }
}

#[derive(Clone, Deserialize, Serialize)]
struct Archive {
    version: u8,
    entries: HashMap<String, String>,
}

impl Drop for Archive {
    fn drop(&mut self) {
        for value in self.entries.values_mut() {
            value.zeroize();
        }
    }
}

fn decode_account<T: serde::de::DeserializeOwned>(
    encoded: Option<&String>,
) -> Result<Option<T>, String> {
    encoded
        .map(|encoded| {
            let data = Zeroizing::new(STANDARD.decode(encoded).map_err(|_| "工作区记录格式无效")?);
            serde_json::from_slice(&data).map_err(|_| "工作区记录格式无效".into())
        })
        .transpose()
}

fn read_image(path: &Path) -> Result<Vec<u8>, String> {
    const LIMIT: u64 = 32 * 1024 * 1024;
    let file = File::open(path).map_err(|_| "无法打开隔离工作区副本")?;
    let mut encrypted = Vec::new();
    file.take(LIMIT + 1)
        .read_to_end(&mut encrypted)
        .map_err(|_| "无法读取隔离工作区副本")?;
    if encrypted.len() as u64 > LIMIT {
        return Err("工作区超过最大大小".into());
    }
    Ok(encrypted)
}

fn open(path: &Path, password: &str) -> Result<(Workspace, HashMap<String, String>), String> {
    if fs::symlink_metadata(path).is_ok_and(|m| m.is_symlink() || !m.is_file()) {
        return Err("隔离工作区副本必须是普通文件".into());
    }
    let path = path.canonicalize().map_err(|_| "无法打开隔离工作区副本")?;
    let image = read_image(&path)?;
    let mut result =
        call(json!({"op":"vault_decrypt","password":password,"bytes":STANDARD.encode(&image)}))?;

    let Value::String(encoded) = result["bytes"].take() else {
        return Err("解密响应无效".into());
    };
    let encoded = Zeroizing::new(encoded);
    let bytes = Zeroizing::new(
        STANDARD
            .decode(encoded.as_bytes())
            .map_err(|_| "工作区格式无效")?,
    );
    let archive: Archive = serde_json::from_slice(&bytes).map_err(|_| "工作区格式无效")?;
    if archive.version != 1 {
        return Err("不支持的本机资料版本".into());
    }
    let hosts: Vec<Host> = decode_account(archive.entries.get("hosts.v1"))?.unwrap_or_default();
    let trust = decode_account(archive.entries.get("trust.v1"))?.unwrap_or_default();
    let notes = crate::notes::NoteArchive::decode(
        archive.entries.get("workspace-notes.v3"),
        path.parent().ok_or("工作区目录无效")?,
    )?;
    Ok((
        Workspace {
            hosts,
            notes,
            store: Some(UnlockedArchive {
                path,
                password: Zeroizing::new(password.into()),
                image,
                archive,
            }),
        },
        trust,
    ))
}

#[cfg(any(test, not(target_os = "macos")))]
fn create_archive(path: &Path, password: &str) -> Result<(), String> {
    create_archive_with_entries(path, password, &Archive {version: 1, entries: HashMap::new()})
}

fn create_archive_with_entries(path: &Path, password: &str, archive: &Archive) -> Result<(), String> {
    let parent = path.parent().ok_or("工作区目录无效")?;
    fs::create_dir_all(parent).map_err(|_| "无法创建工作区目录")?;
    if fs::symlink_metadata(path).is_ok() {
        return Err("本机资料已存在，请重新打开应用解锁".into());
    }
    let clear = Zeroizing::new(serde_json::to_vec(archive).map_err(|_| "工作区编码失败")?);
    let response = call(json!({
        "op": "vault_encrypt", "password": password, "bytes": STANDARD.encode(&*clear)
    }))?;
    let encrypted = STANDARD
        .decode(response["bytes"].as_str().ok_or("加密响应无效")?)
        .map_err(|_| "加密响应无效")?;

    // Publish a complete image without replacing a workspace another process just created.
    let temporary = parent.join(format!(".create-{}", uuid::Uuid::new_v4()));
    let mut options = OpenOptions::new();
    options.create_new(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options
        .open(&temporary)
        .map_err(|_| "无法创建本机加密文件")?;
    let written = file.write_all(&encrypted).and_then(|()| file.sync_all());
    drop(file);
    let result = written.and_then(|()| fs::hard_link(&temporary, path));
    let _ = fs::remove_file(&temporary);
    result.map_err(|error| {
        if error.kind() == std::io::ErrorKind::AlreadyExists {
            "本机资料已存在，请重新打开应用解锁".into()
        } else {
            "无法创建本机资料".into()
        }
    })
}

fn workspace_root(app: &AppHandle) -> Result<PathBuf, String> {
    app.path().app_data_dir().map_err(|_| "无法定位本机工作区".into())
}

fn workspace_file(app: &AppHandle) -> Result<PathBuf, String> {
    let root = workspace_root(app)?;
    let previous = root.join("workspace.tauri.enc");
    #[cfg(target_os = "macos")]
    if fs::symlink_metadata(&previous).is_err() {
        return Ok(root.join(legacy::DIRECTORY).join(legacy::FILE));
    }
    Ok(previous)
}

pub(crate) fn startup_surface(app: &AppHandle) -> &'static str {
    if let Ok(path) = workspace_file(app) {
        if fs::symlink_metadata(&path).is_ok() {
            #[cfg(target_os = "macos")]
            if path.parent().is_some_and(legacy::has_remembered) {
                return "auto-unlock";
            }
            return "unlock";
        }
    }
    #[cfg(target_os = "macos")]
    if let Ok(path) = legacy::source(app) {
        if path.join(legacy::FILE).is_file() {
            return if legacy::has_remembered(&path) {
                "import-remembered"
            } else {
                "import"
            };
        }
    }
    "create"
}

#[tauri::command]
pub(crate) async fn vault_import(
    app: AppHandle,
    window: tauri::WebviewWindow,
    password: String,
    remember: Option<bool>,
) -> Result<(), String> {
    let password = Zeroizing::new(password);
    if window.label() != "main" {
        return Err("请从主窗口导入本机资料".into());
    }
    #[cfg(target_os = "macos")]
    {
        let root = workspace_root(&app)?;
        let source = legacy::source(&app)?;
        tauri::async_runtime::spawn_blocking(move || legacy::initialize(&root, Some(&source), &password, remember.unwrap_or(false), false))
            .await
            .map_err(|_| "无法完成工作区导入")?
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (app, password, remember);
        Err("此平台不支持导入 macOS 工作区".into())
    }
}

#[tauri::command]
pub(crate) async fn vault_create(
    app: AppHandle,
    window: tauri::WebviewWindow,
    password: String,
    remember: Option<bool>,
    migrate: Option<bool>,
) -> Result<(), String> {
    let password = Zeroizing::new(password);
    if window.label() != "main" {
        return Err("请从主窗口创建本机资料".into());
    }
    #[cfg(target_os = "macos")]
    let create = {
        let root = workspace_root(&app)?;
        move || {
            let migrate = migrate.unwrap_or(false);
            if migrate && legacy::source(&app)?.join(legacy::FILE).exists() {
                return Err("已发现旧版工作区，请重新打开应用导入".into());
            }
            legacy::initialize(&root, None, &password, remember.unwrap_or(false), migrate)
        }
    };
    #[cfg(not(target_os = "macos"))]
    let create = {
        let _ = (migrate, remember);
        let path = workspace_file(&app)?;
        move || create_archive(&path, &password)
    };
    tauri::async_runtime::spawn_blocking(create)
        .await
        .map_err(|_| "无法完成工作区创建")?
}

#[cfg(target_os = "macos")]
#[tauri::command]
pub(crate) async fn vault_auto_unlock(
    app: AppHandle,
    window: tauri::WebviewWindow,
    import: bool,
    remember: Option<bool>,
    workspace: State<'_, Mutex<Workspace>>,
    terminal: State<'_, Mutex<TerminalState>>,
) -> Result<Value, String> {
    if window.label() != "main" {
        return Err("请从主窗口解锁本机资料".into());
    }
    let root = workspace_root(&app)?;
    let source = import.then(|| legacy::source(&app)).transpose()?;
    let path = workspace_file(&app)?;
    let (next, trust) = tauri::async_runtime::spawn_blocking(move || {
        let directory = source.as_deref().or_else(|| path.parent()).ok_or("工作区目录无效")?;
        let password = legacy::remembered(directory)?;
        if let Some(source) = source {
            legacy::initialize(&root, Some(&source), &password, remember.unwrap_or(true), false)?;
        }
        open(&path, &password)
    })
    .await
    .map_err(|_| "无法完成自动解锁")??;
    install_workspace(next, trust, &workspace, &terminal)
}

#[tauri::command]
pub(crate) async fn vault_unlock(
    app: AppHandle,
    window: tauri::WebviewWindow,
    password: String,
    remember: Option<bool>,
    workspace: State<'_, Mutex<Workspace>>,
    terminal: State<'_, Mutex<TerminalState>>,
) -> Result<Value, String> {
    let password = Zeroizing::new(password);
    if window.label() != "main" {
        return Err("请从主窗口解锁本机资料".into());
    }
    #[cfg(not(target_os = "macos"))]
    let _ = remember;
    let path = workspace_file(&app)?;
    let (next, trust) = tauri::async_runtime::spawn_blocking(move || {
        let (next, trust) = open(&path, &password)?;
        #[cfg(target_os = "macos")]
        if let Some(remember) = remember {
            let store = next.store.as_ref().ok_or("请先解锁工作区")?;
            store.group_names()?;
            let directory = store.path.parent().ok_or("工作区目录无效")?;
            legacy::update_remembered(directory, &password, remember)?;
        }
        Ok::<_, String>((next, trust))
    })
        .await
        .map_err(|_| "无法完成工作区解锁")??;
    install_workspace(next, trust, &workspace, &terminal)
}

fn install_workspace(
    next: Workspace,
    trust: HashMap<String, String>,
    workspace: &Mutex<Workspace>,
    terminal: &Mutex<TerminalState>,
) -> Result<Value, String> {
    let profile_groups = next.store.as_ref().ok_or("请先解锁工作区")?.group_names()?;
    let projects = workspace_projects(&next, profile_groups);
    let mut workspace = workspace.lock().map_err(|_| "工作区状态不可用")?;
    let mut terminal = terminal.lock().map_err(|_| "会话状态不可用")?;
    // The archive is authoritative. Explicit approvals during this process
    // remain separate from the saved archive and never override an archived pin.
    terminal.archived_fingerprints = trust;
    *workspace = next;
    Ok(projects)
}

fn host_list(hosts: &[Host]) -> Value {
    Value::Array(
        hosts
            .iter()
            .map(|host| {
                json!({
                    "id": host.id, "name": host.name, "address": host.address, "port": host.port,
                    "user": host.user, "group": host.group,
                    "hasCredential": host.credential.as_ref().is_some_and(Credentials::usable)
                })
            })
            .collect(),
    )
}

#[derive(Deserialize)]
pub(crate) struct HostDraft {
    id: Option<String>,
    name: String,
    address: String,
    port: u16,
    user: String,
    group: String,
    credential: Option<Credentials>,
    clear_credential: bool,
}

fn apply_host(workspace: &mut Workspace, draft: HostDraft) -> Result<Value, String> {
    let mut hosts = workspace.hosts.clone();
    let name = draft.name.trim();
    let address = draft.address.trim();
    let user = draft.user.trim();
    if name.is_empty() || address.is_empty() || user.is_empty() || draft.port == 0 {
        return Err("请输入名称、地址、有效端口和用户名".into());
    }
    let index = draft
        .id
        .as_ref()
        .map(|id| {
            hosts
                .iter()
                .position(|host| &host.id == id)
                .ok_or("主机不存在")
        })
        .transpose()?;
    let previous = index.map(|i| &hosts[i]);
    let mut extra = previous.map(|host| host.extra.clone()).unwrap_or_default();
    let modified = modified_time()?;
    extra.insert("modified".into(), json!(modified));
    let credential = if draft.clear_credential {
        None
    } else if let Some(credential) = draft.credential {
        if !credential.usable() {
            return Err("请输入密码或选择私钥".into());
        }
        Some(credential)
    } else {
        previous
            .filter(|host| host.address == address && host.port == draft.port && host.user == user)
            .and_then(|host| host.credential.clone())
    };
    let host = Host {
        id: draft.id.unwrap_or_else(new_id),
        name: name.into(),
        address: address.into(),
        port: draft.port,
        user: user.into(),
        group: if draft.group.trim().is_empty() {
            unfiled()
        } else {
            draft.group.trim().into()
        },
        credential,
        extra,
    };
    if let Some(index) = index {
        hosts[index] = host;
    } else {
        hosts.push(host);
    }
    workspace
        .store
        .as_mut()
        .ok_or("请先解锁工作区")?
        .replace_account("hosts.v1", &hosts)?;
    workspace.hosts = hosts;
    Ok(host_list(&workspace.hosts))
}

#[tauri::command]
pub(crate) async fn save_host(app: AppHandle, draft: HostDraft) -> Result<Value, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<Mutex<Workspace>>();
        let mut workspace = state.lock().map_err(|_| "工作区状态不可用")?;
        apply_host(&mut workspace, draft)
    })
    .await
    .map_err(|_| "无法保存主机")?
}

#[tauri::command]
pub(crate) async fn delete_host(app: AppHandle, id: String) -> Result<Value, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<Mutex<Workspace>>();
        let mut workspace = state.lock().map_err(|_| "工作区状态不可用")?;
        if !workspace.hosts.iter().any(|host| host.id == id) {
            return Err("主机不存在".into());
        }
        if workspace
            .store
            .as_ref()
            .ok_or("请先解锁工作区")?
            .linked_database(&id)?
        {
            return Err("该主机仍用于数据库 SSH 隧道，请先改绑数据库".into());
        }
        let next: Vec<_> = workspace
            .hosts
            .iter()
            .filter(|host| host.id != id)
            .cloned()
            .collect();
        workspace
            .store
            .as_mut()
            .ok_or("请先解锁工作区")?
            .replace_account("hosts.v1", &next)?;
        workspace.hosts = next;
        Ok(host_list(&workspace.hosts))
    })
    .await
    .map_err(|_| "无法删除主机")?
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub(crate) enum GroupChange {
    Host {
        id: String,
    },
    Note {
        id: uuid::Uuid,
        revision: Option<String>,
    },
    Rename,
}

fn workspace_projects(workspace: &Workspace, profile_groups: Vec<String>) -> Value {
    let groups: std::collections::BTreeSet<_> = workspace
        .notes
        .groups()
        .iter()
        .cloned()
        .chain(profile_groups)
        .collect();
    json!({"hosts":host_list(&workspace.hosts),"notes":workspace.notes.list(),"groups":groups,"previewProjects":authenticator::list(workspace)})
}

fn apply_group_change(
    workspace: &mut Workspace,
    source: &str,
    destination: &str,
    change: GroupChange,
) -> Result<Value, String> {
    let store = workspace.store.as_mut().ok_or("请先解锁工作区")?;
    let mut profile_groups = store.group_names()?;
    let destination = destination.trim();
    let has_group = |group: &str| {
        group == "未分组"
            || profile_groups.iter().any(|name| name == group)
            || workspace.notes.has_group(group)
            || workspace.hosts.iter().any(|host| host.group == group)
    };
    if source == destination || destination.is_empty() {
        return Err("分组不可用".into());
    }
    let rename = matches!(&change, GroupChange::Rename);
    if (rename && (source == "未分组" || !has_group(source) || has_group(destination)))
        || (!rename && !has_group(destination))
    {
        return Err("分组不可用".into());
    }

    let mut hosts = workspace.hosts.clone();
    let mut notes = workspace.notes.clone();
    let mut entries = Vec::new();
    match change {
        GroupChange::Host { id } => {
            let host = hosts
                .iter_mut()
                .find(|host| host.id == id && host.group == source)
                .ok_or("项目已变化，请重试")?;
            host.group = destination.into();
            host.extra
                .insert("modified".into(), json!(modified_time()?));
            entries.push(("hosts.v1", encode_entry(&hosts)?));
        }
        GroupChange::Note { id, revision } => {
            notes.regroup(source, destination, Some((id, revision)))?;
            entries.push(("workspace-notes.v3", notes.encode_groups()?));
        }
        GroupChange::Rename => {
            for host in hosts.iter_mut().filter(|host| host.group == source) {
                host.group = destination.into();
            }
            notes.regroup(source, destination, None)?;
            let encoded_notes = notes.encode_groups()?;
            entries.push(("hosts.v1", encode_entry(&hosts)?));
            entries.push(("workspace-notes.v3", encoded_notes));
            for account in [DATABASE_ACCOUNT, AUTHENTICATOR_ACCOUNT] {
                let mut records = store.grouped_records(account)?;
                let mut changed = false;
                for record in &mut records {
                    if record.get("group").and_then(Value::as_str) == Some(source) {
                        record.insert("group".into(), json!(destination));
                        changed = true;
                    }
                }
                if changed {
                    entries.push((account, encode_entry(&records)?));
                }
            }
            for group in profile_groups.iter_mut().filter(|name| *name == source) {
                *group = destination.into();
            }
        }
    }
    store.replace_entries(entries)?;
    workspace.hosts = hosts;
    workspace.notes = notes;
    Ok(workspace_projects(workspace, profile_groups))
}

#[tauri::command]
pub(crate) async fn change_group(
    app: AppHandle,
    source: String,
    destination: String,
    change: GroupChange,
) -> Result<Value, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<Mutex<Workspace>>();
        let mut workspace = state.lock().map_err(|_| "工作区状态不可用")?;
        apply_group_change(&mut workspace, &source, &destination, change)
    })
    .await
    .map_err(|_| "无法保存分组")?
}

#[tauri::command]
pub(crate) async fn connect_saved(
    id: String,
    workspace: State<'_, Mutex<Workspace>>,
    terminal: State<'_, Mutex<TerminalState>>,
) -> Result<Value, String> {
    let host = workspace
        .lock()
        .map_err(|_| "工作区状态不可用")?
        .hosts
        .iter()
        .find(|host| host.id == id)
        .cloned()
        .ok_or("主机不存在")?;
    let credential = host
        .credential
        .filter(Credentials::usable)
        .ok_or("主机没有保存认证资料，请手动连接")?;
    start_session(&terminal, host.address, host.port, host.user, credential)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    #[test]
    fn inserted_note_image_survives_archive_and_note_reopen() {
        use crate::note_panels::{insert_attachment, read_attachment};
        use crate::notes::{change_workspace_note, save_workspace_note, NoteChange};
        use uuid::Uuid;

        let directory = std::env::temp_dir().join(format!("pocketssh-image-{}", Uuid::new_v4()));
        let path = directory.join("workspace.tauri.enc");
        let password = Zeroizing::new(Uuid::new_v4().to_string());
        create_archive(&path, &password).unwrap();
        let (mut workspace, _) = open(&path, &password).unwrap();
        #[cfg(target_os = "macos")]
        {
            workspace.replace_account("hosts.v1", &json!([{
                "name": "Fixture host", "address": "localhost", "port": 22,
                "user": "fixture", "group": "Imported SSH"
            }])).unwrap();
            workspace.replace_account(DATABASE_ACCOUNT, &json!([
                {"id": Uuid::new_v4(), "name": "Fixture database", "group": "Imported database"}
            ])).unwrap();
            workspace.replace_account(AUTHENTICATOR_ACCOUNT, &json!([
                {"id": Uuid::new_v4(), "issuer": "Fixture", "group": "Imported authenticator"}
            ])).unwrap();
            workspace.replace_account("trust.v1", &json!({"localhost:22": "fixture-fingerprint"})).unwrap();
        }
        let note = change_workspace_note(
            &mut workspace,
            NoteChange::Create {
                title: "图片便签".into(),
                group: String::new(),
            },
        )
        .unwrap();
        let id = Uuid::parse_str(note["id"].as_str().unwrap()).unwrap();
        let png = STANDARD.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jXioAAAAASUVORK5CYII=").unwrap();
        let attachment = insert_attachment(&mut workspace, &png).unwrap();
        assert_eq!(insert_attachment(&mut workspace, &png).unwrap(), attachment);
        let text = format!("![图](attachment://{attachment})");
        save_workspace_note(
            &mut workspace,
            id,
            note["revision"].as_str().map(str::to_owned),
            &text,
        )
        .unwrap();
        drop(workspace);

        #[cfg(target_os = "macos")]
        let (path, legacy_path, original) = {
            let legacy_path = directory.join("PocketSSH").join(legacy::DIRECTORY);
            fs::create_dir_all(&legacy_path).unwrap();
            for name in ["notes-v4", "attachments"] {
                fs::rename(directory.join(name), legacy_path.join(name)).unwrap();
            }
            fs::rename(&path, legacy_path.join(legacy::FILE)).unwrap();
            let original = fs::read(legacy_path.join(legacy::FILE)).unwrap();
            fs::write(legacy_path.join("auto-unlock.secret"), b"isolated fixture").unwrap();
            let destination = directory.join("tauri");
            assert!(legacy::initialize(&destination, Some(&legacy_path), "wrong password", false, false).is_err());
            assert!(!destination.exists());
            assert_eq!(fs::read(legacy_path.join(legacy::FILE)).unwrap(), original);
            let rejected = legacy_path.join("attachments").join("unsupported.enc");
            std::os::unix::fs::symlink("not-a-ciphertext-file", &rejected).unwrap();
            assert!(legacy::initialize(&destination, Some(&legacy_path), &password, false, false).is_err());
            assert!(!destination.exists());
            assert_eq!(fs::read_link(&rejected).unwrap(), Path::new("not-a-ciphertext-file"));
            fs::remove_file(rejected).unwrap();

            let body = fs::read_dir(legacy_path.join("notes-v4"))
                .unwrap().next().unwrap().unwrap().path();
            let ciphertext = fs::read(&body).unwrap();
            fs::remove_file(&body).unwrap();
            let missing = legacy::initialize(&destination, Some(&legacy_path), &password, false, false);
            assert!(missing.unwrap_err().contains("旧版便签正文验证失败"));
            assert!(!destination.exists());
            assert!(!body.exists());
            assert_eq!(fs::read(legacy_path.join(legacy::FILE)).unwrap(), original);

            let mut damaged = ciphertext.clone();
            *damaged.last_mut().unwrap() ^= 1;
            fs::write(&body, &damaged).unwrap();
            let corrupt = legacy::initialize(&destination, Some(&legacy_path), &password, false, false);
            assert!(corrupt.unwrap_err().contains("旧版便签正文验证失败"));
            assert!(!destination.exists());
            assert_eq!(fs::read(&body).unwrap(), damaged);
            assert_eq!(fs::read(legacy_path.join(legacy::FILE)).unwrap(), original);
            fs::write(&body, ciphertext).unwrap();

            let fresh = directory.join("fresh");
            legacy::initialize(&fresh, None, &password, false, false).unwrap();
            assert!(legacy::initialize(&fresh, Some(&legacy_path), &password, false, false).is_err());
            let (fresh_workspace, _) = open(&fresh.join(legacy::DIRECTORY).join(legacy::FILE), &password).unwrap();
            assert!(fresh_workspace.notes.read(id).is_err());

            legacy::initialize(&destination, Some(&legacy_path), &password, false, false).unwrap();
            let imported = destination.join(legacy::DIRECTORY);
            assert!(!imported.join("auto-unlock.secret").exists());
            assert!(legacy::initialize(&destination, Some(&legacy_path), &password, false, false).is_err());
            (imported.join(legacy::FILE), legacy_path.join(legacy::FILE), original)
        };

        let (reopened, _trust) = open(&path, &password).unwrap();
        #[cfg(target_os = "macos")]
        {
            assert_eq!(reopened.hosts[0].name, "Fixture host");
            assert_eq!(_trust["localhost:22"], "fixture-fingerprint");
            assert_eq!(reopened.store.as_ref().unwrap().group_names().unwrap(),
                ["Imported database", "Imported authenticator"]);
        }
        assert_eq!(reopened.notes.read(id).unwrap(), text);
        assert!(reopened.attachment_material(&"f".repeat(64)).is_err());
        let (cache, key) = reopened.attachment_material(&attachment).unwrap();
        assert_ne!(
            fs::read(cache.join(format!("{attachment}.enc"))).unwrap(),
            png
        );
        assert_eq!(*read_attachment(&cache, &attachment, &key).unwrap(), png);
        #[cfg(target_os = "macos")]
        {
            assert_eq!(fs::read(&path).unwrap(), original);
            assert_eq!(fs::read(&legacy_path).unwrap(), original);
            let (fallback, _) = open(&legacy_path, &password).unwrap();
            assert_eq!(fallback.notes.read(id).unwrap(), text);
        }
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn note_create_rename_and_delete_survive_reopen() {
        use crate::notes::{change_workspace_note, save_workspace_note, NoteChange};
        use uuid::Uuid;

        let directory =
            std::env::temp_dir().join(format!("pocketssh-note-metadata-{}", Uuid::new_v4()));
        let path = directory.join("workspace.tauri.enc");
        let password = Zeroizing::new(Uuid::new_v4().to_string());
        create_archive(&path, &password).unwrap();
        let (mut workspace, _) = open(&path, &password).unwrap();
        let new = change_workspace_note(
            &mut workspace,
            NoteChange::Create {
                title: "测试便签".into(),
                group: "A".into(),
            },
        )
        .unwrap();
        let id = Uuid::parse_str(new["id"].as_str().unwrap()).unwrap();
        let other = change_workspace_note(
            &mut workspace,
            NoteChange::Create {
                title: "第二条".into(),
                group: String::new(),
            },
        )
        .unwrap();
        let other_id = Uuid::parse_str(other["id"].as_str().unwrap()).unwrap();
        let saved = save_workspace_note(
            &mut workspace,
            id,
            new["revision"].as_str().map(str::to_owned),
            "# 测试正文",
        )
        .unwrap();
        drop(workspace);

        let (mut reopened, _) = open(&path, &password).unwrap();
        let renamed = change_workspace_note(
            &mut reopened,
            NoteChange::Rename {
                id,
                revision: saved.as_str().map(str::to_owned),
                title: "重新命名".into(),
                group: "B".into(),
            },
        )
        .unwrap();
        assert!(change_workspace_note(
            &mut reopened,
            NoteChange::Delete {
                id,
                revision: saved.as_str().map(str::to_owned)
            }
        )
        .is_err());
        drop(reopened);

        let (mut reopened, _) = open(&path, &password).unwrap();
        assert_eq!(reopened.notes.read(id).unwrap(), "# 测试正文");
        assert_eq!(reopened.notes.list()[0]["title"], "重新命名");
        assert_eq!(reopened.notes.list()[0]["group"], "B");
        change_workspace_note(
            &mut reopened,
            NoteChange::Delete {
                id,
                revision: renamed["revision"].as_str().map(str::to_owned),
            },
        )
        .unwrap();
        drop(reopened);

        let (final_workspace, _) = open(&path, &password).unwrap();
        assert!(final_workspace.notes.read(id).is_err());
        assert_eq!(final_workspace.notes.read(other_id).unwrap(), "");
        assert_eq!(final_workspace.notes.list()[0]["group"], "未分组");
        assert_eq!(fs::read_dir(directory.join("notes-v4")).unwrap().count(), 1);
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn creates_empty_archive_without_overwriting_existing_data() {
        let directory =
            std::env::temp_dir().join(format!("pocketssh-create-{}", uuid::Uuid::new_v4()));
        let path = directory.join("workspace.tauri.enc");
        let password = Zeroizing::new(uuid::Uuid::new_v4().to_string());
        let other = Zeroizing::new(uuid::Uuid::new_v4().to_string());
        std::thread::scope(|threads| {
            let first = threads.spawn(|| create_archive(&path, &password));
            let second = threads.spawn(|| create_archive(&path, &password));
            assert_ne!(
                first.join().unwrap().is_ok(),
                second.join().unwrap().is_ok()
            );
        });

        let image = fs::read(&path).unwrap();
        assert!(create_archive(&path, &other).is_err());
        assert_eq!(fs::read(&path).unwrap(), image);
        let (workspace, trust) = open(&path, &password).unwrap();
        assert!(workspace.hosts.is_empty());
        assert_eq!(workspace.notes.list(), json!([]));
        assert!(trust.is_empty());
        assert!(open(&path, &other).is_err());
        assert_eq!(fs::read_dir(&directory).unwrap().count(), 1);
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn legacy_notes_save_reopen_and_reject_stale_writes() {
        use crate::notes::{duplicate_workspace_note, save_workspace_note};
        use uuid::Uuid;

        let directory =
            std::env::temp_dir().join(format!("pocketssh-note-save-{}", Uuid::new_v4()));
        fs::create_dir(&directory).unwrap();
        let path = directory.join("workspace.tauri.enc");
        let password = Zeroizing::new(Uuid::new_v4().to_string());
        let first = Uuid::new_v4();
        let second = Uuid::new_v4();
        let initial_revision = Uuid::new_v4().to_string().to_uppercase();
        let legacy = json!({"version":1,"groups":["测试"],"items":[
            {"id":first,"title":"旧便签","group":"测试","text":"# 原始正文",
              "revision":initial_revision,"modified":1234.0},
            {"id":second,"title":"其他便签","group":"测试","text":"# 保留正文",
              "revision":Uuid::new_v4(),"modified":1234.0}
        ]});
        let archive = json!({"version":1,"entries":{
            "workspace-notes.v3":STANDARD.encode(legacy.to_string())
        }});
        let sealed = call(json!({
            "op":"vault_encrypt","password":password.as_str(),"bytes":STANDARD.encode(archive.to_string())
        })).unwrap();
        fs::write(
            &path,
            STANDARD.decode(sealed["bytes"].as_str().unwrap()).unwrap(),
        )
        .unwrap();

        let (mut workspace, _) = open(&path, &password).unwrap();
        let (mut stale_archive, _) = open(&path, &password).unwrap();
        assert_eq!(workspace.notes.read(first).unwrap(), "# 原始正文");
        let first_save = save_workspace_note(
            &mut workspace,
            first,
            Some(initial_revision.clone()),
            "# 第一次保存",
        )
        .unwrap();
        let bodies = directory.join("notes-v4");
        assert_eq!(fs::read_dir(&bodies).unwrap().count(), 2);
        assert!(save_workspace_note(
            &mut stale_archive,
            first,
            Some(initial_revision.clone()),
            "# 过期档案"
        )
        .is_err());
        assert_eq!(fs::read_dir(&bodies).unwrap().count(), 2);
        assert_eq!(stale_archive.notes.read(first).unwrap(), "# 原始正文");
        drop(workspace);

        let (mut reopened, _) = open(&path, &password).unwrap();
        assert_eq!(reopened.notes.read(first).unwrap(), "# 第一次保存");
        assert_eq!(reopened.notes.read(second).unwrap(), "# 保留正文");
        assert_eq!(reopened.notes.list()[0]["group"], "测试");
        assert!(
            save_workspace_note(&mut reopened, first, Some(initial_revision), "# 过期版本")
                .is_err()
        );
        assert_eq!(fs::read_dir(&bodies).unwrap().count(), 2);
        let next_revision = first_save.as_str().unwrap().to_owned();
        let second_save =
            save_workspace_note(&mut reopened, first, Some(next_revision), "# 重开后编辑").unwrap();
        assert_ne!(first_save, second_save);
        assert_eq!(fs::read_dir(&bodies).unwrap().count(), 2);
        drop(reopened);

        let (mut final_workspace, _) = open(&path, &password).unwrap();
        assert_eq!(final_workspace.notes.read(first).unwrap(), "# 重开后编辑");
        assert_eq!(final_workspace.notes.read(second).unwrap(), "# 保留正文");
        let saved_text = "# 重开后编辑\n![示意](attachment:existing)";
        let revision = save_workspace_note(
            &mut final_workspace,
            first,
            second_save.as_str().map(str::to_owned),
            saved_text,
        )
        .unwrap();
        let revision = revision.as_str().map(str::to_owned);
        let (mut stale_copy, _) = open(&path, &password).unwrap();
        assert!(duplicate_workspace_note(&mut final_workspace, first, None, "副本").is_err());
        let copy = duplicate_workspace_note(&mut final_workspace, first, revision.clone(), "副本")
            .unwrap();
        let copy_id = Uuid::parse_str(copy["id"].as_str().unwrap()).unwrap();
        assert_ne!(copy_id, first);
        assert_ne!(copy["revision"].as_str(), revision.as_deref());
        assert_eq!(copy["title"], "旧便签 副本");
        assert_eq!(copy["group"], "测试");
        assert!(duplicate_workspace_note(&mut stale_copy, first, revision, "副本").is_err());
        assert_eq!(stale_copy.notes.list().as_array().unwrap().len(), 2);
        assert_eq!(fs::read_dir(&bodies).unwrap().count(), 3);
        drop(final_workspace);

        let (reopened_copy, _) = open(&path, &password).unwrap();
        assert_eq!(reopened_copy.notes.read(copy_id).unwrap(), saved_text);
        assert_eq!(reopened_copy.notes.read(first).unwrap(), saved_text);
        assert_eq!(reopened_copy.notes.read(second).unwrap(), "# 保留正文");
        assert_eq!(reopened_copy.notes.list()[2], copy);
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn groups_move_rename_and_reopen_atomically() {
        use uuid::Uuid;

        let directory = std::env::temp_dir().join(format!("pocketssh-groups-{}", Uuid::new_v4()));
        fs::create_dir(&directory).unwrap();
        let password = Zeroizing::new(Uuid::new_v4().to_string());
        let path = directory.join("workspace.tauri.enc");
        let id = Uuid::new_v4();
        let host = new_id();
        let revision = new_id();
        let database_password = Zeroizing::new(Uuid::new_v4().to_string());
        let authenticator_secret = Zeroizing::new(Uuid::new_v4().to_string());
        let databases = json!([
            {"id":new_id(),"group":"Destination","name":"PostgreSQL","engine":"postgres",
             "password":database_password.as_str(),"sshHostID":host,"unknown":{"enabled":true}},
            {"id":new_id(),"group":"Destination","name":"MySQL","engine":"mysql","ca":"fixture-ca"},
            {"id":new_id(),"group":"Database only","name":"Separate","engine":"mysql"}
        ]);
        let authenticators = json!([
            {"id":new_id(),"group":"Destination","name":"Mixed","secret":authenticator_secret.as_str(),"digits":8},
            {"id":new_id(),"group":"Authenticator only","name":"Separate","algorithm":"SHA1"}
        ]);
        let entries = json!({
            "postgres-profiles.v1": STANDARD.encode(databases.to_string()),
            "authenticators.v1": STANDARD.encode(authenticators.to_string()),
            "hosts.v1": STANDARD.encode(json!([{
                "id": host, "group": "Source", "name": "Loopback",
                "address": "localhost", "port": 22, "user": "test"
            }]).to_string()),
            "workspace-notes.v3": STANDARD.encode(json!({
                "version":1, "groups":["Destination", "Empty"], "items":[{
                    "id": id, "title": "Note", "group": "Source", "text": "Original",
                    "revision": revision, "modified": 123.0
                }]
            }).to_string()),
            "unrelated": STANDARD.encode("preserved")
        });
        let sealed = call(json!({
            "op":"vault_encrypt","password":password.as_str(),
            "bytes":STANDARD.encode(json!({"version":1,"entries":entries}).to_string())
        }))
        .unwrap();
        fs::write(
            &path,
            STANDARD.decode(sealed["bytes"].as_str().unwrap()).unwrap(),
        )
        .unwrap();
        let (mut workspace, _) = open(&path, &password).unwrap();
        let (mut stale, _) = open(&path, &password).unwrap();
        let public = workspace_projects(
            &workspace,
            workspace.store.as_ref().unwrap().group_names().unwrap(),
        );
        assert_eq!(
            public["groups"],
            json!([
                "Authenticator only",
                "Database only",
                "Destination",
                "Empty"
            ])
        );
        assert!(!public.to_string().contains("fixture-db-password"));
        assert!(!public.to_string().contains("fixture-auth-secret"));

        apply_group_change(
            &mut workspace,
            "Source",
            "Destination",
            GroupChange::Host { id: host },
        )
        .unwrap();
        assert!(apply_group_change(
            &mut workspace,
            "Source",
            "Destination",
            GroupChange::Note { id, revision: None }
        )
        .is_err());
        apply_group_change(
            &mut workspace,
            "Source",
            "Destination",
            GroupChange::Note {
                id,
                revision: Some(revision.clone()),
            },
        )
        .unwrap();
        let moved = workspace.notes.list();
        let image = fs::read(&path).unwrap();
        assert!(apply_group_change(&mut stale, "Source", "Stale", GroupChange::Rename).is_err());
        assert_eq!(stale.hosts[0].group, "Source");
        assert_eq!(stale.notes.list()[0]["revision"], revision);
        assert!(apply_group_change(
            &mut stale,
            "Destination",
            "Stale mixed",
            GroupChange::Rename
        )
        .is_err());
        assert_eq!(
            stale
                .store
                .as_ref()
                .unwrap()
                .grouped_records(DATABASE_ACCOUNT)
                .unwrap()[0]["group"],
            "Destination"
        );
        assert_eq!(
            stale
                .store
                .as_ref()
                .unwrap()
                .grouped_records(AUTHENTICATOR_ACCOUNT)
                .unwrap()[0]["group"],
            "Destination"
        );
        assert_eq!(fs::read(&path).unwrap(), image);
        assert!(
            apply_group_change(&mut workspace, "Destination", "Empty", GroupChange::Rename)
                .is_err()
        );
        apply_group_change(
            &mut workspace,
            "Destination",
            "Renamed",
            GroupChange::Rename,
        )
        .unwrap();
        apply_group_change(
            &mut workspace,
            "Database only",
            "Database renamed",
            GroupChange::Rename,
        )
        .unwrap();
        apply_group_change(
            &mut workspace,
            "Authenticator only",
            "Authenticator renamed",
            GroupChange::Rename,
        )
        .unwrap();
        drop(workspace);

        let (reopened, _) = open(&path, &password).unwrap();
        assert_eq!(reopened.hosts[0].group, "Renamed");
        assert_eq!(reopened.notes.list()[0]["group"], "Renamed");
        assert_ne!(reopened.notes.list()[0]["revision"], moved[0]["revision"]);
        assert_ne!(moved[0]["revision"], revision);
        assert_eq!(
            reopened.notes.groups(),
            &[
                "Empty",
                "Renamed",
                "Database renamed",
                "Authenticator renamed"
            ]
        );
        assert_eq!(reopened.notes.read(id).unwrap(), "Original");
        let store = reopened.store.as_ref().unwrap();
        let mut expected_databases = databases;
        expected_databases[0]["group"] = json!("Renamed");
        expected_databases[1]["group"] = json!("Renamed");
        expected_databases[2]["group"] = json!("Database renamed");
        let mut expected_authenticators = authenticators;
        expected_authenticators[0]["group"] = json!("Renamed");
        expected_authenticators[1]["group"] = json!("Authenticator renamed");
        assert!(
            json!(store.grouped_records(DATABASE_ACCOUNT).unwrap()) == expected_databases,
            "database records changed unexpectedly"
        );
        assert!(
            json!(store.grouped_records(AUTHENTICATOR_ACCOUNT).unwrap()) == expected_authenticators,
            "authenticator records changed unexpectedly"
        );
        assert_eq!(
            reopened.store.unwrap().archive.entries["unrelated"],
            STANDARD.encode("preserved")
        );
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn isolated_swift_archive_round_trip_and_redacted_host_list() {
        let nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let password = Zeroizing::new(nonce.to_string());
        let entries = json!({
            "hosts.v1": STANDARD.encode(br#"[{"id":null,"group":null,"name":"Loopback","address":"localhost","port":2222,"user":"test","credential":{"password":null,"pem":null,"passphrase":null}}]"#),
            "trust.v1": STANDARD.encode(br#"{"localhost:2222":"test-fingerprint","deleted.example:22":"previous-fingerprint"}"#),
            "unrelated-account": STANDARD.encode("preserved"),
            "postgres-profiles.v1": STANDARD.encode(br#"[{"sshHostID":"aaaaaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaaa"}]"#)
        });
        let encrypted = call(json!({
            "op":"vault_encrypt","password":password.as_str(),
            "bytes":STANDARD.encode(json!({"version":1,"entries":entries}).to_string())
        }))
        .unwrap();
        let directory =
            std::env::temp_dir().join(format!("pocketssh-compat-{}-{nonce}", std::process::id()));
        fs::create_dir(&directory).unwrap();
        let path = directory.join("workspace.tauri.enc");
        std::fs::write(
            &path,
            STANDARD
                .decode(encrypted["bytes"].as_str().unwrap())
                .unwrap(),
        )
        .unwrap();
        let result = open(&path, &password);
        let wrong_password = Zeroizing::new((nonce + 1).to_string());
        let wrong = open(&path, &wrong_password);
        let (mut workspace, trusted) = result.unwrap();
        assert!(wrong.is_err());
        assert_eq!(trusted["localhost:2222"], "test-fingerprint");
        let endpoint = ("deleted.example".to_string(), 22);
        let mut state = TerminalState {
            archived_fingerprints: trusted,
            ..Default::default()
        };
        assert_eq!(state.fingerprint(&endpoint), Some("previous-fingerprint"));
        state.archived_fingerprints = HashMap::new();
        assert_eq!(state.fingerprint(&endpoint), None);
        assert!(uuid::Uuid::parse_str(&workspace.hosts[0].id).is_ok());
        assert!(!workspace.hosts[0].credential.as_ref().unwrap().usable());
        let store = workspace.store.as_ref().unwrap();
        assert!(store
            .linked_database("AAAAAAAA-AAAA-4AAA-AAAA-AAAAAAAAAAAA")
            .unwrap());
        assert!(!store.linked_database(&workspace.hosts[0].id).unwrap());
        let visible = host_list(&workspace.hosts);
        assert!(visible[0].get("credential").is_none());
        assert_eq!(visible[0]["group"], unfiled());
        let (mut stale, _) = open(&path, &password).unwrap();
        let draft = |name: &str| HostDraft {
            id: None,
            name: name.into(),
            address: "localhost".into(),
            port: 2223,
            user: "test".into(),
            group: "Development".into(),
            credential: None,
            clear_credential: false,
        };
        assert_eq!(
            apply_host(&mut workspace, draft("New host"))
                .unwrap()
                .as_array()
                .unwrap()
                .len(),
            2
        );
        assert!(apply_host(&mut stale, draft("Stale host")).is_err());
        let (reopened, reloaded_trust) = open(&path, &password).unwrap();
        assert_eq!(reopened.hosts[1].name, "New host");
        assert_eq!(reloaded_trust["localhost:2222"], "test-fingerprint");
        assert_eq!(
            reopened.store.unwrap().archive.entries["unrelated-account"],
            STANDARD.encode("preserved")
        );
        fs::remove_dir_all(directory).unwrap();
    }
}
