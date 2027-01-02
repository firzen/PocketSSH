use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::Write;
use std::path::Path;
use std::sync::Mutex;
use zeroize::Zeroize;

use crate::call;

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Request {
    Prepare,
    Stage {
        ticket: u64,
    },
    Abort {
        ticket: u64,
    },
    Open {
        ticket: u64,
        connection: Connection,
    },
    OpenSaved {
        ticket: u64,
        #[serde(rename = "profileID")]
        profile_id: uuid::Uuid,
        #[serde(default)]
        writable: bool,
    },
    Objects {
        id: u64,
    },
    Preview {
        id: u64,
        schema: String,
        table: String,
        selection: PreviewSelection,
    },
    Review {
        sql: String,
    },
    Query {
        id: u64,
        sql: String,
    },
    Cancel {
        id: u64,
    },
    Close {
        id: u64,
    },
}

#[derive(Deserialize)]
#[serde(tag = "mode", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum PreviewSelection {
    Page {
        #[serde(default)]
        offset: u64,
        sort_column: Option<String>,
        #[serde(default)]
        descending: bool,
        filter_column: Option<String>,
        filter_value: Option<String>,
    },
    Detail {
        detail_column: String,
        locator: String,
    },
}

#[derive(Clone, Copy, Default, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub(crate) enum Engine {
    #[default]
    Postgres,
    Mysql,
}

#[derive(Clone, Copy, Default, Deserialize, PartialEq, Serialize)]
pub(crate) enum Tls {
    #[default]
    #[serde(rename = "verify-full")]
    VerifyFull,
    #[serde(rename = "disable")]
    Disable,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Connection {
    pub(crate) engine: Engine,
    pub(crate) host: String,
    pub(crate) port: u16,
    pub(crate) user: String,
    pub(crate) database: String,
    #[serde(default)]
    pub(crate) password: String,
    #[serde(default)]
    pub(crate) tls: Tls,
    #[serde(default)]
    pub(crate) ca: String,
    #[serde(default)]
    pub(crate) writable: bool,
    #[serde(rename = "sshHostID", skip_serializing)]
    pub(crate) ssh_host_id: Option<uuid::Uuid>,
}

impl Drop for Connection {
    fn drop(&mut self) {
        self.password.zeroize();
    }
}

#[derive(Default)]
struct Handles {
    hidden: bool,
    // A ticket can start at most one open. Keep it registered for stage/abort
    // until the worker finishes.
    tickets: HashMap<u64, bool>,
    sessions: HashSet<u64>,
}

#[derive(Default)]
pub(crate) struct Service(Mutex<Handles>);

impl Service {
    pub(crate) fn suspend(&self) {
        let mut handles = self.0.lock().unwrap();
        handles.hidden = true;
        for (ticket, _) in handles.tickets.drain() {
            let _ = core_handle("pg_abort", ticket);
        }
        for id in handles.sessions.drain() {
            let _ = core_handle("pg_close", id);
        }
    }

    pub(crate) fn resume(&self) {
        self.0.lock().unwrap().hidden = false;
    }

    fn open(
        &self,
        ticket: u64,
        build_request: impl FnOnce() -> Result<Value, String>,
    ) -> Result<Value, String> {
        {
            let mut handles = self.0.lock().unwrap();
            if handles.hidden {
                return Err("主窗口已关闭".into());
            }
            let started = handles.tickets.get_mut(&ticket).ok_or("连接已取消")?;
            if *started {
                return Err("数据库连接正在打开".into());
            }
            *started = true;
        }
        let result = build_request().and_then(|mut request| {
            request["op"] = json!("pg_open");
            request["ticket"] = json!(ticket);
            call(request)
        });
        let mut handles = self.0.lock().unwrap();
        let active = handles.tickets.remove(&ticket).is_some();
        let _ = core_handle("pg_abort", ticket);
        if !active {
            if let Ok(reply) = result {
                core_handle("pg_close", response_id(&reply)?)?;
            }
            return Err("连接已取消".into());
        }
        let reply = result?;
        handles.sessions.insert(response_id(&reply)?);
        Ok(reply)
    }

    fn execute(&self, request: Request) -> Result<Value, String> {
        let mut handles = self.0.lock().unwrap();
        if handles.hidden {
            return Err("主窗口已关闭".into());
        }
        match request {
            Request::Prepare => {
                let result = call(json!({"op":"pg_prepare"}))?;
                handles.tickets.insert(response_id(&result)?, false);
                Ok(result)
            }
            Request::Stage { ticket } => {
                if !handles.tickets.contains_key(&ticket) {
                    return Err("连接已取消".into());
                }
                core_handle("pg_stage", ticket)
            }
            Request::Abort { ticket } => {
                if handles.tickets.remove(&ticket).is_some() {
                    core_handle("pg_abort", ticket)?;
                }
                Ok(json!({}))
            }
            Request::Open { ticket, connection } => {
                drop(handles);
                self.open(ticket, || {
                    if connection.ssh_host_id.is_some() {
                        return Err("请先解锁工作区".into());
                    }
                    Ok(json!(connection))
                })
            }
            Request::OpenSaved { .. } => Err("请先解锁工作区".into()),
            Request::Close { id } => {
                if handles.sessions.remove(&id) {
                    core_handle("pg_close", id)?;
                }
                Ok(json!({}))
            }
            Request::Cancel { id } => {
                handles.require_session(id)?;
                core_handle("pg_cancel", id)
            }
            Request::Objects { id } => {
                handles.require_session(id)?;
                drop(handles);
                core_handle("pg_objects", id)
            }
            Request::Preview {
                id,
                schema,
                table,
                selection,
            } => {
                handles.require_session(id)?;
                drop(handles);
                let mut request = json!({"op":"pg_preview","id":id,"schema":schema,"table":table});
                match selection {
                    PreviewSelection::Page {
                        offset,
                        sort_column,
                        descending,
                        filter_column,
                        filter_value,
                    } => {
                        request["offset"] = json!(offset);
                        request["sort_column"] = json!(sort_column);
                        request["descending"] = json!(descending);
                        request["filter_column"] = json!(filter_column);
                        request["filter_value"] = json!(filter_value);
                    }
                    PreviewSelection::Detail {
                        detail_column,
                        locator,
                    } => {
                        request["detail_column"] = json!(detail_column);
                        request["locator"] = json!(locator);
                    }
                }
                call(request)
            }
            Request::Query { id, sql } => {
                handles.require_session(id)?;
                drop(handles);
                call(json!({"op":"pg_query","id":id,"sql":sql}))
            }
            Request::Review { sql } => {
                drop(handles);
                call(json!({"op":"pg_review","sql":sql}))
            }
        }
    }
}

impl Handles {
    fn require_session(&self, id: u64) -> Result<(), String> {
        if self.sessions.contains(&id) {
            Ok(())
        } else {
            Err("数据库会话已关闭".into())
        }
    }
}

fn response_id(reply: &Value) -> Result<u64, String> {
    reply["id"].as_u64().ok_or_else(|| "核心响应无效".into())
}

fn core_handle(op: &str, id: u64) -> Result<Value, String> {
    call(json!({"op":op,"id":id}))
}

#[tauri::command]
pub(crate) async fn database(
    window: tauri::WebviewWindow,
    request: Request,
) -> Result<Value, String> {
    use tauri::Manager;
    if window.label() != "main" {
        return Err("只能在主窗口使用数据库".into());
    }
    let app = window.app_handle().clone();
    tauri::async_runtime::spawn_blocking(move || {
        let service = app.state::<Service>();
        use crate::vault::database_profiles::{connection_payload, saved_connection};
        match request {
            Request::Open { ticket, connection } => {
                service.open(ticket, || connection_payload(&app, connection))
            }
            Request::OpenSaved {
                ticket,
                profile_id,
                writable,
            } => service.open(ticket, || {
                connection_payload(&app, saved_connection(&app, profile_id, writable)?)
            }),
            request => service.execute(request),
        }
    })
    .await
    .map_err(|_| "数据库服务不可用".to_string())?
}

const MAX_CSV_BYTES: usize = 8 * 1024 * 1024;

#[tauri::command]
pub(crate) async fn database_export_csv(
    window: tauri::WebviewWindow,
    csv: String,
    engine: String,
    preview: bool,
    limited: bool,
    mixed: bool,
) -> Result<bool, String> {
    use tauri_plugin_dialog::DialogExt;

    if window.label() != "main" {
        return Err("只能在主窗口导出数据库结果".into());
    }
    if csv.len() > MAX_CSV_BYTES {
        return Err("CSV 超过 8 MiB 导出上限".into());
    }
    if !matches!(engine.as_str(), "postgres" | "mysql") {
        return Err("数据库类型无效".into());
    }
    let (suffix, title) = if preview {
        (
            "preview",
            "仅导出当前页。长文本可能已截断，二进制字段显示字节数。",
        )
    } else if limited || mixed {
        ("result", "仅导出已显示的结果。")
    } else {
        ("result", "导出当前结果为 CSV")
    };
    let panel = window
        .dialog()
        .file()
        .set_title(title)
        .set_file_name(format!("{engine}-{suffix}.csv"))
        .add_filter("CSV", &["csv"]);
    #[cfg(not(target_os = "macos"))]
    let panel = panel.set_parent(&window);
    tauri::async_runtime::spawn_blocking(move || {
        let Some(path) = panel.blocking_save_file() else {
            return Ok(false);
        };
        let path = path.into_path().map_err(|_| "无法访问所选文件")?;
        write_csv(&path, &csv).map_err(|_| "无法保存 CSV")?;
        Ok(true)
    })
    .await
    .map_err(|_| "CSV 导出不可用".to_string())?
}

fn write_csv(path: &Path, csv: &str) -> std::io::Result<()> {
    let temporary = path.with_file_name(format!(".pocketssh-csv-{}.tmp", uuid::Uuid::new_v4()));
    let mut options = fs::OpenOptions::new();
    options.create_new(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(&temporary)?;
    let written = file
        .write_all(csv.as_bytes())
        .and_then(|()| file.sync_all());
    drop(file);
    let result = written.and_then(|()| fs::rename(&temporary, path));
    if result.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{thread, time::Duration};

    #[test]
    fn csv_replaces_selected_file_with_exact_utf8_bytes() {
        let directory = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        fs::create_dir(&directory).unwrap();
        let path = directory.join("result.csv");
        fs::write(&path, "previous result").unwrap();
        let csv = "name,value\r\n你好,42";
        let result = write_csv(&path, csv).and_then(|()| fs::read(&path));
        fs::remove_dir_all(directory).unwrap();
        assert_eq!(result.unwrap(), csv.as_bytes());
    }

    #[test]
    fn suspend_aborts_an_open_in_progress() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let service = Service::default();
        let ticket = response_id(&service.execute(Request::Prepare).unwrap()).unwrap();
        let connection = Connection {
            engine: Engine::Postgres,
            host: "127.0.0.1".into(),
            port: listener.local_addr().unwrap().port(),
            user: "pockettest".into(),
            database: "pockettest".into(),
            password: String::new(),
            tls: Tls::Disable,
            ca: String::new(),
            writable: false,
            ssh_host_id: None,
        };
        thread::scope(|scope| {
            let service = &service;
            let worker = scope.spawn(move || service.execute(Request::Open { ticket, connection }));
            let deadline = std::time::Instant::now() + Duration::from_secs(3);
            while service.execute(Request::Stage { ticket }).unwrap()["database"] != true {
                assert!(std::time::Instant::now() < deadline);
                thread::sleep(Duration::from_millis(10));
            }
            service.suspend();
            service.resume();
            assert_eq!(worker.join().unwrap().unwrap_err(), "连接已取消");
            assert!(core_handle("pg_stage", ticket).is_err());
        });
    }

    #[test]
    #[ignore = "requires disposable local PostgreSQL and MariaDB servers"]
    fn localhost_lifecycle() {
        for (engine, env, sleep, expected) in [
            (
                "postgres",
                "POCKETSSH_TEST_PG_PORT",
                "SELECT pg_sleep(10)",
                "PostgreSQL SQLSTATE 57014",
            ),
            (
                "mysql",
                "POCKETSSH_TEST_MY_PORT",
                "SELECT SLEEP(10)",
                "MySQL SQLSTATE 70100",
            ),
        ] {
            let port = std::env::var(env).unwrap().parse::<u16>().unwrap();
            let service = Service::default();
            let invoke = |data| service.execute(serde_json::from_value(data).unwrap());
            let prepare = || response_id(&invoke(json!({"op":"prepare"})).unwrap()).unwrap();
            let open = |ticket, database: &str| {
                invoke(json!({"op":"open","ticket":ticket,"connection":{
                    "engine":engine,"host":"127.0.0.1","port":port,"user":"pockettest",
                    "database":database,"tls":"disable","writable":true
                }}))
            };
            let ticket = prepare();
            assert_eq!(
                invoke(json!({"op":"stage","ticket":ticket})).unwrap()["database"],
                false
            );
            assert!(open(ticket, "missing_database").is_err());
            assert!(invoke(json!({"op":"stage","ticket":ticket})).is_err());

            let ticket = prepare();
            let id = response_id(&open(ticket, "pockettest").unwrap()).unwrap();
            assert!(invoke(json!({"op":"stage","ticket":ticket})).is_err());
            assert!(invoke(json!({"op":"objects","id":id})).unwrap()["rows"].is_array());

            thread::scope(|scope| {
                let query = scope.spawn(|| invoke(json!({"op":"query","id":id,"sql":sleep})));
                let mut cancelled = false;
                for _ in 0..100 {
                    thread::sleep(Duration::from_millis(20));
                    if invoke(json!({"op":"cancel","id":id})).is_ok() {
                        cancelled = true;
                        break;
                    }
                }
                assert!(cancelled);
                let error = query.join().unwrap().unwrap_err();
                assert!(error.starts_with(expected), "{engine}: {error}");
            });
            assert_eq!(
                invoke(json!({"op":"query","id":id,"sql":"SELECT 42"})).unwrap()["rows"],
                json!([["42"]])
            );

            invoke(json!({"op":"query","id":id,"sql":
                "CREATE TABLE preview_sample (id int PRIMARY KEY, label varchar(32))"
            }))
            .unwrap();
            invoke(json!({"op":"query","id":id,"sql":
                "INSERT INTO preview_sample VALUES (1, 'first'), (2, 'second')"
            }))
            .unwrap();
            let schema = if engine == "postgres" {
                "public"
            } else {
                "pockettest"
            };
            let page = invoke(
                json!({"op":"preview","id":id,"schema":schema,"table":"preview_sample",
                    "selection":{"mode":"page","filter_column":"label","filter_value":"second"}
                }),
            )
            .unwrap();
            assert_eq!(page["rows"], json!([["2", "second"]]));
            let detail = invoke(json!({"op":"preview","id":id,"schema":schema,"table":"preview_sample",
                "selection":{"mode":"detail","detail_column":"label","locator":page["locators"][0]}
            })).unwrap();
            assert_eq!(detail, json!({"value":"second","limited":false}));
            invoke(json!({"op":"query","id":id,"sql":
                "INSERT INTO preview_sample VALUES (10, 'second'), (20, 'second')"
            }))
            .unwrap();
            let sorted = invoke(
                json!({"op":"preview","id":id,"schema":schema,"table":"preview_sample",
                    "selection":{"mode":"page","sort_column":"id","descending":true,
                        "filter_column":"label","filter_value":"second","offset":1}
                }),
            )
            .unwrap();
            assert_eq!(sorted["rows"], json!([["10", "second"], ["2", "second"]]));
            let ties = invoke(
                json!({"op":"preview","id":id,"schema":schema,"table":"preview_sample",
                    "selection":{"mode":"page","sort_column":"label",
                        "filter_column":"label","filter_value":"second","offset":1}
                }),
            )
            .unwrap();
            assert_eq!(ties["rows"], json!([["10", "second"], ["20", "second"]]));
            invoke(json!({"op":"close","id":id})).unwrap();
            assert!(invoke(json!({"op":"objects","id":id})).is_err());
            let id = response_id(&open(prepare(), "pockettest").unwrap()).unwrap();
            let ticket = prepare();
            service.suspend();
            assert!(invoke(json!({"op":"prepare"})).is_err());
            service.resume();
            assert!(invoke(json!({"op":"stage","ticket":ticket})).is_err());
            assert!(invoke(json!({"op":"objects","id":id})).is_err());
            assert!(core_handle("pg_objects", id).is_err());
            assert!(core_handle("pg_stage", ticket).is_err());
        }
    }
}
