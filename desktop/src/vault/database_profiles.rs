use super::*;
use crate::database::{Connection, Engine, Tls};
use uuid::Uuid;

const DELETION_ACCOUNT: &str = "workspace-conflict-deletions.v1";

#[derive(Deserialize, Serialize)]
struct Profile {
    id: Uuid,
    name: String,
    group: String,
    host: String,
    port: u16,
    user: String,
    database: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    password: Option<String>,
    tls: Tls,
    #[serde(skip_serializing_if = "Option::is_none")]
    ca: Option<String>,
    #[serde(rename = "sshHostID", skip_serializing_if = "Option::is_none")]
    ssh_host_id: Option<Uuid>,
    #[serde(skip_serializing_if = "Option::is_none")]
    modified: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    engine: Option<Engine>,
    #[serde(flatten)]
    extra: HashMap<String, Value>,
}

impl Drop for Profile {
    fn drop(&mut self) {
        if let Some(password) = &mut self.password {
            password.zeroize();
        }
    }
}

impl Profile {
    fn metadata(&self) -> Value {
        json!({
            "id": self.id.to_string().to_uppercase(), "name": self.name, "group": self.group,
            "host": self.host, "port": self.port, "user": self.user, "database": self.database,
            "tls": self.tls, "ca": self.ca, "engine": self.engine.unwrap_or_default(),
            "sshHostID": self.ssh_host_id.map(|id| id.to_string().to_uppercase()),
            "hasPassword": self.password.as_ref().is_some_and(|password| !password.is_empty()),
        })
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Draft {
    id: Option<Uuid>,
    name: String,
    group: String,
    connection: Connection,
    #[serde(default)]
    clear_password: bool,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum ProfileRequest {
    List,
    Save { draft: Draft },
    Delete { id: Uuid },
}

fn profiles(store: &UnlockedArchive) -> Result<Vec<Profile>, String> {
    let profiles: Vec<Profile> =
        decode_account(store.archive.entries.get(DATABASE_ACCOUNT))?.unwrap_or_default();
    let mut ids = std::collections::HashSet::new();
    if profiles.iter().any(|profile| {
        !ids.insert(profile.id)
            || !valid_fields(
                &profile.name,
                &profile.host,
                profile.port,
                &profile.user,
                &profile.database,
            )
    }) {
        return Err("数据库连接资料无效".into());
    }
    Ok(profiles)
}

fn valid_fields(name: &str, host: &str, port: u16, user: &str, database: &str) -> bool {
    port != 0
        && [name, host, user, database]
            .iter()
            .all(|value| !value.trim().is_empty())
}

fn host_for_tunnel(workspace: &Workspace, id: Uuid) -> Result<&Host, String> {
    workspace
        .hosts
        .iter()
        .find(|host| Uuid::parse_str(&host.id).ok() == Some(id))
        .ok_or_else(|| "SSH 隧道主机不存在".into())
}

struct RawProfiles(GroupedRecords);

impl Drop for RawProfiles {
    fn drop(&mut self) {
        for record in &mut self.0 {
            if let Some(Value::String(password)) = record.get_mut("password") {
                password.zeroize();
            }
        }
    }
}

fn execute(workspace: &mut Workspace, request: ProfileRequest) -> Result<Value, String> {
    let store = workspace.store.as_ref().ok_or("请先解锁工作区")?;
    let mut records = profiles(store)?;
    match request {
        ProfileRequest::List => Ok(Value::Array(
            records.iter().map(Profile::metadata).collect(),
        )),
        ProfileRequest::Save { mut draft } => {
            let connection = &mut draft.connection;
            if !valid_fields(
                &draft.name,
                &connection.host,
                connection.port,
                &connection.user,
                &connection.database,
            ) {
                return Err("请输入名称、主机、有效端口、用户名和数据库名".into());
            }
            if let Some(id) = connection.ssh_host_id {
                host_for_tunnel(workspace, id)?;
            }
            let index = draft.id.map(|id| find(&records, id)).transpose()?;
            let previous = index.map(|i| &mut records[i]);
            let password = if draft.clear_password {
                None
            } else if !connection.password.is_empty() {
                Some(std::mem::take(&mut connection.password))
            } else {
                previous
                    .as_ref()
                    .filter(|profile| {
                        profile.host == connection.host.trim()
                            && profile.port == connection.port
                            && profile.user == connection.user.trim()
                            && profile.database == connection.database.trim()
                            && profile.engine.unwrap_or_default() == connection.engine
                            && profile.ssh_host_id == connection.ssh_host_id
                            && profile.tls == connection.tls
                            && profile.ca.as_deref().unwrap_or_default() == connection.ca
                    })
                    .and_then(|profile| profile.password.clone())
            };
            let extra = previous
                .map(|profile| std::mem::take(&mut profile.extra))
                .unwrap_or_default();
            let record = Profile {
                id: draft.id.unwrap_or_else(Uuid::new_v4),
                name: draft.name.trim().into(),
                group: draft.group.trim().into(),
                host: connection.host.trim().into(),
                port: connection.port,
                user: connection.user.trim().into(),
                database: connection.database.trim().into(),
                password,
                tls: connection.tls,
                ca: (!connection.ca.is_empty()).then(|| std::mem::take(&mut connection.ca)),
                ssh_host_id: connection.ssh_host_id,
                modified: Some(modified_time()?),
                engine: Some(connection.engine),
                extra,
            };
            let result = record.metadata();
            let mut raw = RawProfiles(store.grouped_records(DATABASE_ACCOUNT)?);
            let mut encoded = serde_json::to_value(&record).map_err(|_| "数据库连接资料无效")?;
            encoded["id"] = result["id"].clone();
            if record.ssh_host_id.is_some() {
                encoded["sshHostID"] = result["sshHostID"].clone();
            }
            let Value::Object(encoded) = encoded else {
                return Err("数据库连接资料无效".into());
            };
            if let Some(index) = index {
                if let Some(Value::String(password)) = raw.0[index].get_mut("password") {
                    password.zeroize();
                }
                raw.0[index] = encoded;
            } else {
                raw.0.push(encoded);
            }
            workspace.replace_account(DATABASE_ACCOUNT, &raw.0)?;
            Ok(result)
        }
        ProfileRequest::Delete { id } => {
            let index = find(&records, id)?;
            let mut raw = RawProfiles(store.grouped_records(DATABASE_ACCOUNT)?);
            let deleted = Value::Object(raw.0.remove(index));
            let receipts: HashMap<String, Vec<String>> =
                decode_account(store.archive.entries.get(DELETION_ACCOUNT))?.unwrap_or_default();
            let mut request = json!({
                "op":"workspace_deletion","kind":"postgres","receipts":receipts
            });
            request["item"] = deleted;
            let result = call(request)?;
            let receipts: HashMap<String, Vec<String>> =
                serde_json::from_value(result["receipts"].clone()).map_err(|_| "删除记录无效")?;
            let store = workspace.store.as_mut().ok_or("请先解锁工作区")?;
            store.replace_entries([
                (DATABASE_ACCOUNT, encode_entry(&raw.0)?),
                (DELETION_ACCOUNT, encode_entry(&receipts)?),
            ])?;
            Ok(json!({}))
        }
    }
}

fn find(profiles: &[Profile], id: Uuid) -> Result<usize, String> {
    profiles
        .iter()
        .position(|profile| profile.id == id)
        .ok_or_else(|| "数据库连接不存在".into())
}

pub(crate) fn saved_connection(
    app: &AppHandle,
    id: Uuid,
    writable: bool,
) -> Result<Connection, String> {
    let state = app.state::<Mutex<Workspace>>();
    let workspace = state.lock().map_err(|_| "工作区状态不可用")?;
    let store = workspace.store.as_ref().ok_or("请先解锁工作区")?;
    let mut records = profiles(store)?;
    let mut profile = records.swap_remove(find(&records, id)?);
    Ok(Connection {
        engine: profile.engine.unwrap_or_default(),
        host: std::mem::take(&mut profile.host),
        port: profile.port,
        user: std::mem::take(&mut profile.user),
        database: std::mem::take(&mut profile.database),
        password: profile.password.take().unwrap_or_default(),
        tls: profile.tls,
        ca: profile.ca.take().unwrap_or_default(),
        writable,
        ssh_host_id: profile.ssh_host_id,
    })
}

pub(crate) fn connection_payload(app: &AppHandle, connection: Connection) -> Result<Value, String> {
    let Some(id) = connection.ssh_host_id else {
        return Ok(json!(connection));
    };
    let state = app.state::<Mutex<Workspace>>();
    let workspace = state.lock().map_err(|_| "工作区状态不可用")?;
    workspace.store.as_ref().ok_or("请先解锁工作区")?;
    let host = host_for_tunnel(&workspace, id)?;
    let credential = host
        .credential
        .as_ref()
        .filter(|value| value.usable())
        .ok_or("请先保存 SSH 认证资料")?;
    let terminal = app.state::<Mutex<TerminalState>>();
    let terminal = terminal.lock().map_err(|_| "会话状态不可用")?;
    let endpoint = (host.address.clone(), host.port);
    let fingerprint = terminal
        .fingerprint(&endpoint)
        .filter(|value| !value.is_empty())
        .ok_or("请先在 SSH 会话中验证此主机的指纹")?;
    let mut payload = json!(connection);
    payload["ssh"] = json!({
        "address":host.address, "port":host.port, "user":host.user, "trusted":fingerprint,
        "password":credential.password,"pem":credential.pem,"passphrase":credential.passphrase,
    });
    Ok(payload)
}

#[tauri::command]
pub(crate) async fn database_profiles(
    window: tauri::WebviewWindow,
    request: ProfileRequest,
) -> Result<Value, String> {
    if window.label() != "main" {
        return Err("只能在主窗口管理数据库连接".into());
    }
    let app = window.app_handle().clone();
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<Mutex<Workspace>>();
        let mut workspace = state.lock().map_err(|_| "工作区状态不可用")?;
        execute(&mut workspace, request)
    })
    .await
    .map_err(|_| "数据库连接资料不可用".to_string())?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn isolated_swift_profiles_preserve_shape_secrets_and_deletion_receipts() {
        let directory =
            std::env::temp_dir().join(format!("pocketssh-database-profile-{}", Uuid::new_v4()));
        fs::create_dir(&directory).unwrap();
        let path = directory.join("workspace.tauri.enc");
        let password = Zeroizing::new(Uuid::new_v4().to_string());
        let database_password = Zeroizing::new(Uuid::new_v4().to_string());
        super::super::create_archive(&path, &password).unwrap();
        let (mut workspace, _) = super::super::open(&path, &password).unwrap();
        let id = Uuid::new_v4();
        let legacy_id = Uuid::new_v4();
        let host_id = Uuid::new_v4();
        let legacy = json!({
            "id":legacy_id.to_string().to_uppercase(),"name":"Legacy","group":"",
            "host":"127.0.0.1","port":5432,"user":"fixture","database":"fixture",
            "password":database_password.as_str(),"tls":"verify-full","futureMetadata":"preserved"
        });
        workspace
            .replace_account(DATABASE_ACCOUNT, &json!([legacy]))
            .unwrap();
        workspace.hosts.push(
            serde_json::from_value(json!({
                "id":host_id.to_string().to_uppercase(),"name":"SSH fixture",
                "address":"127.0.0.1","port":2222,"user":"fixture","group":""
            }))
            .unwrap(),
        );
        assert_eq!(host_for_tunnel(&workspace, host_id).unwrap().port, 2222);
        let before = execute(&mut workspace, ProfileRequest::List).unwrap();
        assert!(before[0].get("password").is_none() && before[0]["hasPassword"] == true);
        assert!(before[0].get("futureMetadata").is_none());
        assert_eq!(before[0]["engine"], "postgres");

        let draft = |id, name, ssh_id| Draft {
            id,
            name,
            group: String::new(),
            clear_password: false,
            connection: Connection {
                engine: Engine::Postgres,
                host: "127.0.0.1".into(),
                port: 5432,
                user: "fixture".into(),
                database: "fixture".into(),
                password: String::new(),
                tls: Tls::VerifyFull,
                ca: String::new(),
                writable: false,
                ssh_host_id: ssh_id,
            },
        };
        let saved = execute(
            &mut workspace,
            ProfileRequest::Save {
                draft: draft(Some(legacy_id), "Updated".into(), None),
            },
        )
        .unwrap();
        assert_eq!(saved["hasPassword"], true);
        assert!(saved.get("password").is_none());
        let stored = profiles(workspace.store.as_ref().unwrap()).unwrap();
        assert_eq!(stored[0].extra["futureMetadata"], "preserved");
        assert!(stored[0].password.as_deref() == Some(database_password.as_str()));

        assert!(execute(
            &mut workspace,
            ProfileRequest::Save {
                draft: draft(None, "Invalid host".into(), Some(id)),
            }
        )
        .is_err());
        let saved = execute(
            &mut workspace,
            ProfileRequest::Save {
                draft: draft(None, "Tunnel".into(), Some(host_id)),
            },
        )
        .unwrap();
        assert_eq!(saved["sshHostID"], host_id.to_string().to_uppercase());
        assert!(workspace
            .store
            .as_ref()
            .unwrap()
            .linked_database(&host_id.to_string())
            .unwrap());
        let id = Uuid::parse_str(saved["id"].as_str().unwrap()).unwrap();
        execute(&mut workspace, ProfileRequest::Delete { id }).unwrap();
        let (mut reopened, _) = super::super::open(&path, &password).unwrap();
        let listed = execute(&mut reopened, ProfileRequest::List).unwrap();
        assert_eq!(listed.as_array().unwrap().len(), 1);
        assert_eq!(listed[0]["name"], "Updated");
        let store = reopened.store.as_ref().unwrap();
        let receipts: HashMap<String, Vec<String>> =
            decode_account(store.archive.entries.get(DELETION_ACCOUNT))
                .unwrap()
                .unwrap();
        assert_eq!(receipts[&id.to_string().to_uppercase()].len(), 1);
        fs::remove_dir_all(directory).unwrap();
    }
}
