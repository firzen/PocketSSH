use futures_util::TryStreamExt;
use serde_json::{json, Value};
use sqlx::postgres::{PgConnectOptions, PgSslMode};
use sqlx::{Column, ConnectOptions, Connection, PgConnection, Row, TypeInfo, ValueRef};
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

mod mysql;
use sqlx::mysql::{MySqlConnectOptions, MySqlConnection};
enum Db {
    Pg(PgConnection),
    My(MySqlConnection),
}
enum Control {
    Pg(PgConnectOptions, i32),
    My(MySqlConnectOptions, u64),
}
type Session = Arc<DatabaseSession>;
struct DatabaseSession {
    connection: tokio::sync::Mutex<Db>,
    control: Control,
    cancel: tokio::sync::Notify,
    running: std::sync::atomic::AtomicBool,
    #[cfg(any(unix, windows))]
    _tunnel: Option<crate::database_tunnel::Tunnel>,
}
struct Running<'a>(&'a DatabaseSession);
impl Drop for Running<'_> {
    fn drop(&mut self) {
        self.0.running.store(false, Ordering::Release);
    }
}
static SESSIONS: OnceLock<Mutex<HashMap<u64, Session>>> = OnceLock::new();
static NEXT: AtomicU64 = AtomicU64::new(1);

fn sessions() -> &'static Mutex<HashMap<u64, Session>> {
    SESSIONS.get_or_init(Default::default)
}

fn runtime() -> &'static tokio::runtime::Runtime {
    static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .expect("database runtime")
    })
}

// Allocate before queuing work so a cancel can also win before pg_open starts.
// A ticket covers both attempts of the Android TLS fallback.
#[derive(Default)]
struct Opening {
    cancel: tokio::sync::Notify,
    database: std::sync::atomic::AtomicBool,
}

fn openings() -> &'static Mutex<HashMap<u64, Arc<Opening>>> {
    static OPENINGS: OnceLock<Mutex<HashMap<u64, Arc<Opening>>>> = OnceLock::new();
    OPENINGS.get_or_init(Default::default)
}

// UI hints only. PostgreSQL privileges remain the authority for writes.
// Unknown commands and batches require confirmation on writable connections.
fn review_sql(sql: &str) -> (bool, bool) {
    let mut rest = sql.trim();
    let mut depth = 0usize;
    let mut command = None;
    let mut confirm = false;
    let mut cte = false;
    let mut ended = false;
    while !rest.is_empty() {
        let bytes = rest.as_bytes();
        if rest.starts_with("--") {
            rest = rest.split_once(['\n', '\r']).map_or("", |(_, tail)| tail);
        } else if rest.starts_with("/*") {
            let mut level = 1;
            rest = &rest[2..];
            while level > 0 {
                let Some(i) = rest.find(['*', '/']) else {
                    return (true, false);
                };
                rest = &rest[i..];
                if rest.starts_with("/*") {
                    level += 1;
                    rest = &rest[2..];
                } else if rest.starts_with("*/") {
                    level -= 1;
                    rest = &rest[2..];
                } else {
                    rest = &rest[1..];
                }
            }
        } else if bytes[0] == b';' {
            ended = command.is_some();
            rest = &rest[1..];
        } else {
            if ended {
                confirm = true;
            }
            match bytes[0] {
                b'(' => {
                    depth += 1;
                    rest = &rest[1..];
                }
                b')' => {
                    depth = depth.saturating_sub(1);
                    rest = &rest[1..];
                }
                b'\'' | b'"' => {
                    let quote = bytes[0] as char;
                    rest = &rest[1..];
                    loop {
                        let Some(i) = rest.find(quote) else {
                            return (true, false);
                        };
                        if rest[..i].contains('\\') {
                            confirm = true;
                        }
                        rest = &rest[i + 1..];
                        if !rest.starts_with(quote) {
                            break;
                        }
                        rest = &rest[1..];
                    }
                }
                b'$' => {
                    confirm = true;
                    rest = &rest[1..];
                }
                b if b.is_ascii_alphabetic() || b == b'_' => {
                    let n = bytes
                        .iter()
                        .take_while(|c| c.is_ascii_alphanumeric() || **c == b'_')
                        .count();
                    let word = rest[..n].to_ascii_uppercase();
                    rest = &rest[n..];
                    if matches!(
                        word.as_str(),
                        "INSERT"
                            | "UPDATE"
                            | "DELETE"
                            | "MERGE"
                            | "INTO"
                            | "DROP"
                            | "TRUNCATE"
                            | "ALTER"
                            | "CREATE"
                            | "COPY"
                            | "CALL"
                            | "DO"
                            | "COMMIT"
                            | "GRANT"
                            | "REVOKE"
                    ) {
                        confirm = true;
                    }
                    if command.is_none() && word == "WITH" {
                        cte = true;
                    }
                    if command.is_none()
                        && !ended
                        && (depth == 0 || !cte)
                        && (!cte
                            || matches!(
                                word.as_str(),
                                "SELECT"
                                    | "INSERT"
                                    | "UPDATE"
                                    | "DELETE"
                                    | "MERGE"
                                    | "TABLE"
                                    | "VALUES"
                            ))
                    {
                        command = Some(word);
                    }
                }
                _ => rest = &rest[rest.chars().next().unwrap().len_utf8()..],
            }
        }
        rest = rest.trim_start();
    }
    let rows = matches!(
        command.as_deref(),
        Some("SELECT" | "TABLE" | "VALUES" | "SHOW" | "EXPLAIN")
    );
    (confirm || !rows, rows)
}

#[test]
fn review_statements() {
    for s in [
        "SELECT 1; DROP TABLE t",
        "TRUNCATE t",
        "DELETE FROM t",
        "update t set i=2",
        "WITH a AS (DELETE FROM t RETURNING *) SELECT * FROM a",
        "DO $$ BEGIN END $$",
    ] {
        assert!(review_sql(s).0);
    }
    for s in [
        "SELECT 'DROP; TABLE'; -- fine",
        "/* a /* b */ c */ SELECT 1 WHERE false",
        "WITH a AS (SELECT 1) SELECT * FROM a",
    ] {
        assert_eq!(review_sql(s), (false, true));
    }
}

pub fn dispatch(op: &str, request: &Value) -> Result<Value, String> {
    let id = request["id"].as_u64().unwrap_or_default();
    match op {
        "pg_review" => Ok(json!({"confirm": review_sql(request["sql"].as_str().unwrap_or("")).0})),
        "pg_prepare" => {
            let ticket = NEXT.fetch_add(1, Ordering::Relaxed);
            openings().lock().unwrap().insert(ticket, Arc::default());
            Ok(json!({"id":ticket}))
        }
        "pg_stage" => {
            let pending = openings().lock().unwrap();
            let attempt = pending.get(&id).ok_or("连接已取消")?;
            Ok(json!({"database":attempt.database.load(Ordering::Acquire)}))
        }
        "pg_abort" => {
            if let Some(attempt) = openings().lock().unwrap().remove(&id) {
                attempt.cancel.notify_one();
            }
            Ok(json!({}))
        }
        "pg_open" => {
            let Some(ticket) = request["ticket"].as_u64() else {
                return runtime().block_on(open(request, &Opening::default()));
            };
            let attempt = openings()
                .lock()
                .unwrap()
                .get(&ticket)
                .cloned()
                .ok_or("连接已取消")?;
            attempt.database.store(false, Ordering::Release);
            runtime().block_on(async {
                tokio::select! {
                    biased;
                    _ = attempt.cancel.notified() => Err("连接已取消".into()),
                    result = open(request, &attempt) => result,
                }
            })
        }
        "pg_close" => {
            if let Some(session) = sessions().lock().unwrap().remove(&id) {
                session.cancel.notify_one();
            }
            Ok(json!({}))
        }
        "pg_cancel" => {
            let session = sessions()
                .lock()
                .unwrap()
                .get(&id)
                .cloned()
                .ok_or("数据库会话已关闭")?;
            if !session.running.load(Ordering::Acquire) {
                return Err("没有正在执行的查询".into());
            }
            session.cancel.notify_one();
            Ok(json!({}))
        }
        "pg_query" | "pg_objects" | "pg_preview" => {
            let session = sessions()
                .lock()
                .unwrap()
                .get(&id)
                .cloned()
                .ok_or("数据库会话已关闭")?;
            let sql = if op == "pg_objects" {
                "SELECT table_schema, table_name, table_type
                 FROM information_schema.tables
                 WHERE table_schema NOT IN ('pg_catalog', 'information_schema')
                 ORDER BY table_schema, table_name"
            } else if op == "pg_preview" {
                ""
            } else {
                request["sql"]
                    .as_str()
                    .filter(|s| !s.trim().is_empty())
                    .ok_or("请输入 SQL")?
            };
            let mut connection = session
                .connection
                .try_lock()
                .map_err(|_| "此会话正在执行查询")?;
            let running = Running(&session);
            let result = runtime().block_on(cancellable_query(&session, async {
                match &mut *connection {
                    Db::My(c) => mysql::run(c, op, request, sql).await,
                    Db::Pg(c) if op == "pg_preview" => preview(c, request).await,
                    Db::Pg(c) => query(c, sql, if op == "pg_objects" { 10000 } else { 500 }).await,
                }
            }));
            drop(running);
            match result {
                Ok(result) => Ok(result),
                Err(error)
                    if error.starts_with("MySQL SQLSTATE ")
                        && !error.starts_with("MySQL SQLSTATE 08")
                        || error.starts_with("PostgreSQL SQLSTATE ")
                            && !error.starts_with("PostgreSQL SQLSTATE 08") =>
                {
                    Err(error)
                }
                Err(error)
                    if op == "pg_preview"
                        && matches!(
                            error.as_str(),
                            "Schema 无效"
                                | "表名无效"
                                | "表不存在、没有可读列或列数超过 100"
                                | "排序列无效"
                                | "筛选列无效"
                                | "筛选值无效"
                                | "数据行已变化，请刷新预览"
                        ) =>
                {
                    Err(error)
                }
                Err(error) => {
                    // Early return can leave unread server responses. Retire this connection
                    // before another caller can execute work on it.
                    sessions().lock().unwrap().remove(&id);
                    Err(error)
                }
            }
        }
        _ => unreachable!(),
    }
}

fn quote_identifier(value: &str) -> String {
    format!("\"{}\"", value.replace('"', "\"\""))
}

const ROW_LOCATOR: &str = "t.tableoid::text || '/' || t.ctid::text || '/' || t.xmin::text";

async fn has_row_locator(
    connection: &mut PgConnection,
    schema: &str,
    table: &str,
) -> Result<bool, String> {
    sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_class c
         JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = $1 AND c.relname = $2 AND c.relkind IN ('r','p','m'))",
    )
    .bind(schema)
    .bind(table)
    .fetch_one(connection)
    .await
    .map_err(|error| database_error(&error))
}

async fn preview(connection: &mut PgConnection, request: &Value) -> Result<Value, String> {
    let schema = request["schema"]
        .as_str()
        .filter(|s| !s.is_empty())
        .ok_or("Schema 无效")?;
    let table = request["table"]
        .as_str()
        .filter(|s| !s.is_empty())
        .ok_or("表名无效")?;
    let offset = request["offset"].as_u64().unwrap_or(0).min(1_000_000);
    let relation = format!("{}.{}", quote_identifier(schema), quote_identifier(table));
    let fields = sqlx::query_as::<_, (String, String)>(
        "SELECT a.attname::text, t.typname::text
         FROM pg_catalog.pg_attribute a
         JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
         JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
         JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
         WHERE n.nspname = $1 AND c.relname = $2 AND a.attnum > 0 AND NOT a.attisdropped
           AND has_column_privilege(c.oid, a.attnum, 'SELECT')
         ORDER BY a.attnum LIMIT 101",
    )
    .bind(schema)
    .bind(table)
    .fetch_all(&mut *connection)
    .await
    .map_err(|e| database_error(&e))?;
    if fields.is_empty() || fields.len() > 100 {
        return Err("表不存在、没有可读列或列数超过 100".into());
    }
    if let Some(column) = request["detail_column"].as_str() {
        let locator = request["locator"]
            .as_str()
            .ok_or("数据行已变化，请刷新预览")?;
        if !fields.iter().any(|(name, _)| name == column) {
            return Err("筛选列无效".into());
        }
        let physical = has_row_locator(connection, schema, table).await?;
        if !physical {
            return Err("数据行已变化，请刷新预览".into());
        }
        let parts: Vec<_> = locator.split('/').collect();
        if parts.len() != 3 {
            return Err("数据行已变化，请刷新预览".into());
        }
        let column = quote_identifier(column);
        let sql = format!(
            "SELECT left({column}::text, 65537) FROM {relation} AS t
             WHERE t.ctid = $1::text::tid AND t.tableoid::text = $2 AND t.xmin::text = $3 LIMIT 1"
        );
        let value = sqlx::query_scalar::<_, Option<String>>(&sql)
            .bind(parts[1])
            .bind(parts[0])
            .bind(parts[2])
            .fetch_optional(&mut *connection)
            .await
            .map_err(|error| database_error(&error))?
            .ok_or("数据行已变化，请刷新预览")?;
        let limited = value
            .as_ref()
            .is_some_and(|text| text.chars().count() > 65_536);
        return Ok(
            json!({"value":value.map(|text| text.chars().take(65_536).collect::<String>()),"limited":limited}),
        );
    }
    let physical = has_row_locator(connection, schema, table).await?;
    let mut expressions: Vec<_> = fields.iter().map(|(name, kind)| {
        let quoted = quote_identifier(name);
        if kind == "bytea" {
            format!("CASE WHEN {quoted} IS NULL THEN NULL ELSE octet_length({quoted})::text || ' bytes' END AS {quoted}")
        } else {
            // At most 512 UTF-8 bytes per column, including four-byte characters.
            format!("left({quoted}::text, 128) AS {quoted}")
        }
    }).collect();
    if physical {
        expressions.push(ROW_LOCATOR.to_owned());
    }
    let mut clauses = String::new();
    if let Some(column) = request["filter_column"].as_str().filter(|c| !c.is_empty()) {
        if !fields.iter().any(|(name, _)| name == column) {
            return Err("筛选列无效".into());
        }
        let value = request["filter_value"].as_str().unwrap_or("");
        if value.contains('\0') || value.len() > 1024 {
            return Err("筛选值无效".into());
        }
        let escaped = value.replace('\\', "\\\\").replace('\'', "''");
        clauses.push_str(&format!(
            " WHERE {}::text = E'{}'",
            quote_identifier(column),
            escaped
        ));
    }
    // Constraint keys exclude INCLUDE columns without relying on PostgreSQL 11's
    // pg_index.indnkeyatts, which older servers reject with SQLSTATE 42703.
    let mut order = sqlx::query_scalar::<_, String>(
        "SELECT a.attname::text FROM pg_catalog.pg_constraint p
         JOIN pg_catalog.pg_class c ON c.oid = p.conrelid
         JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
         CROSS JOIN LATERAL unnest(p.conkey) WITH ORDINALITY AS k(num, position)
         JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid AND a.attnum = k.num
         WHERE p.contype = 'p' AND n.nspname = $1 AND c.relname = $2
           AND has_column_privilege(c.oid, a.attnum, 'SELECT')
         ORDER BY k.position",
    )
    .bind(schema)
    .bind(table)
    .fetch_all(&mut *connection)
    .await
    .map_err(|e| database_error(&e))?;
    let mut order_sql = Vec::new();
    if let Some(column) = request["sort_column"].as_str().filter(|c| !c.is_empty()) {
        if !fields.iter().any(|(name, _)| name == column) {
            return Err("排序列无效".into());
        }
        order.retain(|name| name != column);
        let direction = if request["descending"].as_bool() == Some(true) {
            "DESC"
        } else {
            "ASC"
        };
        order_sql.push(format!("t.{} {direction}", quote_identifier(column)));
    }
    order_sql.extend(
        order
            .iter()
            .map(|name| format!("t.{}", quote_identifier(name))),
    );
    if !order_sql.is_empty() {
        clauses.push_str(&format!(" ORDER BY {}", order_sql.join(",")));
    }
    let sql = format!(
        "SELECT {} FROM {relation} AS t{clauses} LIMIT 21 OFFSET {offset}",
        expressions.join(",")
    );
    let mut result = query(connection, &sql, 20).await?;
    if physical {
        if let Some(columns) = result["columns"].as_array_mut() {
            columns.pop();
        }
        let mut locators = Vec::new();
        if let Some(rows) = result["rows"].as_array_mut() {
            for row in rows {
                locators.push(row.as_array_mut().and_then(Vec::pop).unwrap_or(Value::Null));
            }
        }
        result["locators"] = json!(locators);
    }
    if result["columns"].as_array().is_some_and(Vec::is_empty) {
        result["columns"] = json!(fields
            .iter()
            .map(|(name, kind)| json!({"name":name,"type":kind}))
            .collect::<Vec<_>>());
    }
    Ok(result)
}

async fn cancel_statement(control_config: &Control) -> Result<(), String> {
    match control_config {
        Control::My(options, id) => {
            let mut control = MySqlConnection::connect_with(options)
                .await
                .map_err(|_| "取消失败，连接已关闭")?;
            sqlx::query(&format!("KILL QUERY {id}"))
                .execute(&mut control)
                .await
                .map_err(|_| "取消失败，连接已关闭")?;
        }
        Control::Pg(options, pid) => {
            let mut control = PgConnection::connect_with(options)
                .await
                .map_err(|e| database_error(&e))?;
            let signaled: bool = sqlx::query_scalar("SELECT pg_cancel_backend($1)")
                .bind(*pid)
                .fetch_one(&mut control)
                .await
                .map_err(|e| database_error(&e))?;
            if !signaled {
                return Err("服务器拒绝取消请求，连接已关闭".into());
            }
        }
    }
    Ok(())
}

async fn cancellable_query(
    session: &DatabaseSession,
    work: impl std::future::Future<Output = Result<Value, String>>,
) -> Result<Value, String> {
    // Consume a notification sent just as the previous query completed.
    // Drop this waiter before arming the new query's waiter.
    {
        tokio::select! { biased; _ = session.cancel.notified() => {}, _ = std::future::ready(()) => {} }
    }
    session.running.store(true, Ordering::Release);
    tokio::pin!(work);
    tokio::time::timeout(Duration::from_secs(30), async {
        tokio::select! {
            result = &mut work => result,
            _ = session.cancel.notified() => {
                let cancel = cancel_statement(&session.control);
                #[cfg(windows)]
                if let Some(tunnel) = &session._tunnel { tunnel.route(cancel).await?; } else { cancel.await?; }
                #[cfg(not(windows))]
                cancel.await?;
                work.await
            }
        }
    })
    .await
    .map_err(|_| "查询超时，连接已关闭".to_string())?
}

async fn open(request: &Value, attempt: &Opening) -> Result<Value, String> {
    let field = |key: &str| request[key].as_str().unwrap_or("");
    if !matches!(field("engine"), "" | "postgres" | "mysql") {
        return Err("数据库连接资料无效".into());
    }
    let port = request["port"]
        .as_u64()
        .and_then(|n| u16::try_from(n).ok())
        .filter(|&n| n != 0)
        .ok_or("请输入有效端口")?;
    if ["host", "user", "database"]
        .iter()
        .any(|&key| field(key).trim().is_empty())
    {
        return Err("请输入主机、用户名和数据库名".into());
    }
    #[cfg(any(unix, windows))]
    let tunnel = if let Some(ssh) = request.get("ssh") {
        let config = serde_json::from_value(ssh.clone()).map_err(|_| "SSH 主机资料无效")?;
        #[cfg(target_os = "android")]
        let base = std::path::Path::new(field("socket_directory"));
        #[cfg(not(target_os = "android"))]
        let base = std::path::Path::new("/tmp");
        let tunnel = tokio::time::timeout(
            Duration::from_secs(25),
            crate::database_tunnel::Tunnel::open(config, field("host").to_owned(), port, base),
        )
        .await
        .map_err(|_| "SSH 隧道连接超时")??;

        Some(tunnel)
    } else {
        None
    };
    #[cfg(not(any(unix, windows)))]
    if request.get("ssh").is_some() {
        return Err("当前平台暂不支持数据库 SSH 隧道".into());
    }
    attempt.database.store(true, Ordering::Release);
    let connect = async {
        let pair = if field("engine") == "mysql" {
            let mut opts = MySqlConnectOptions::new()
                .host(field("host"))
                .port(port)
                .username(field("user"))
                .database(field("database"))
                .ssl_mode(match field("tls") {
                    "disable" => sqlx::mysql::MySqlSslMode::Disabled,
                    "" | "verify-full" => sqlx::mysql::MySqlSslMode::VerifyIdentity,
                    _ => return Err("不支持此 TLS 模式".into()),
                })
                .disable_statement_logging();
            if !field("ca").is_empty() {
                opts = opts.ssl_ca_from_pem(field("ca").as_bytes().to_vec());
            }
            // SQLx scrambles even an empty string. Passwordless accounts expect no response.
            if !field("password").is_empty() {
                opts = opts.password(field("password"));
            }
            #[cfg(unix)]
            if let Some(t) = &tunnel {
                opts = opts.socket(t.path().join(format!(".s.PGSQL.{port}")));
            }
            tokio::time::timeout(
                Duration::from_secs(15),
                mysql::connect(opts, request["writable"] == true),
            )
            .await
            .map_err(|_| "数据库连接超时")??
        } else {
            let tls = match field("tls") {
                "disable" => PgSslMode::Disable,
                "" | "verify-full" => PgSslMode::VerifyFull,
                _ => return Err("不支持此 TLS 模式".into()),
            };
            let mut options = PgConnectOptions::new_without_pgpass()
                .host(field("host"))
                .port(port)
                .username(field("user"))
                .database(field("database"))
                .password(field("password"))
                .ssl_mode(tls)
                .options([
                    ("statement_timeout", "25000"),
                    (
                        "default_transaction_read_only",
                        if request["writable"].as_bool() == Some(true) {
                            "off"
                        } else {
                            "on"
                        },
                    ),
                ])
                .disable_statement_logging();
            if !field("ca").is_empty() {
                options = options.ssl_root_cert_from_pem(field("ca").as_bytes().to_vec());
            }
            #[cfg(unix)]
            if let Some(t) = &tunnel {
                options = options.socket(t.path());
            }
            let mut connection = tokio::time::timeout(
        Duration::from_secs(15),
        PgConnection::connect_with(&options),
    )
    .await
    .map_err(|_| "数据库连接超时")?
    .map_err(|error| {
        if matches!(&error, sqlx::Error::Tls(reason) if reason.to_string() == "server does not support TLS") {
            "服务器不支持 TLS".into()
        } else {
            database_error(&error)
        }
    })?;
            let pid = sqlx::query_scalar("SELECT pg_backend_pid()")
                .fetch_one(&mut connection)
                .await
                .map_err(|e| database_error(&e))?;
            (Db::Pg(connection), Control::Pg(options, pid))
        };
        Ok::<_, String>(pair)
    };
    #[cfg(windows)]
    let (connection, control) = if let Some(t) = &tunnel {
        t.route(connect).await?
    } else {
        connect.await?
    };
    #[cfg(not(windows))]
    let (connection, control) = connect.await?;
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    sessions().lock().unwrap().insert(
        id,
        Arc::new(DatabaseSession {
            connection: tokio::sync::Mutex::new(connection),
            control,
            cancel: tokio::sync::Notify::new(),
            running: std::sync::atomic::AtomicBool::new(false),
            #[cfg(any(unix, windows))]
            _tunnel: tunnel,
        }),
    );
    Ok(json!({ "id": id }))
}

fn database_error(error: &sqlx::Error) -> String {
    // Server errors can include SQL literals or credentials. Return the SQLSTATE only.
    error
        .as_database_error()
        .and_then(|e| e.code())
        .map_or_else(
            || "PostgreSQL 连接或协议错误".into(),
            |code| format!("PostgreSQL SQLSTATE {code}"),
        )
}

macro_rules! result_reader {
($name:ident,$ty:ty,$err:path,$decode:expr)=>{async fn $name(
    connection: &mut $ty,
    sql: &str,
    row_limit: usize,
) -> Result<Value, String> {
    let mut stream = sqlx::raw_sql(sql).fetch_many(connection);
    let mut affected = 0u64;
    let mut columns = Vec::new();
    let mut rows = Vec::new();
    let mut bytes = 0;
    let mut limited = false;
    let mut mixed = false;
    while let Some(item) = stream.try_next().await.map_err(|e| $err(&e))? {
        let row = match item {
            sqlx::Either::Left(result) => {
                if columns.is_empty() {
                    affected = affected.saturating_add(result.rows_affected());
                }
                continue;
            }
            sqlx::Either::Right(row) => row,
        };
        if limited || mixed {
            continue;
        }
        let shape: Vec<_> = row
            .columns()
            .iter()
            .map(|column| json!({"name":column.name(),"type":column.type_info().name()}))
            .collect();
        if rows.is_empty() {
            columns = shape;
        } else if columns != shape {
            mixed = true;
            continue;
        }
        if rows.len() == row_limit {
            limited = true;
            continue;
        }
        let mut values = Vec::new();
        for index in 0..row.len() {
            let value = row.try_get_raw(index).map_err(|e| $err(&e))?;
            if value.is_null() {
                values.push(Value::Null);
            } else {
                let text = ($decode)(&row,index,value)?;
                bytes += text.len();
                if bytes > 1024 * 1024 {
                    limited = true;
                    break;
                }
                values.push(json!(text));
            }
        }
        if !limited {
            rows.push(values);
        }
    }
    let row_result = !columns.is_empty() || (affected == 0 && review_sql(sql).1);
    Ok(
        json!({"row_result":row_result,"columns":columns,"rows":rows,"affected":affected,"limited":limited,"mixed":mixed}),
    )
}};
}
result_reader!(
    query,
    PgConnection,
    database_error,
    |_row: &sqlx::postgres::PgRow, _index: usize, value: sqlx::postgres::PgValueRef<'_>| value
        .as_str()
        .map(str::to_owned)
        .map_err(|_| "数据编码无效".to_string())
);
result_reader!(
    mysql_query,
    MySqlConnection,
    mysql::error,
    |row: &sqlx::mysql::MySqlRow, index: usize, _value| row
        .try_get_unchecked::<Vec<u8>, _>(index)
        .map(|v| String::from_utf8_lossy(&v).into_owned())
        .map_err(|e| mysql::error(&e))
);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cancelled_open_does_not_start_or_retry() {
        let ticket = dispatch("pg_prepare", &json!({})).unwrap();
        dispatch("pg_abort", &ticket).unwrap();
        assert_eq!(
            dispatch("pg_open", &json!({"ticket":ticket["id"]})).unwrap_err(),
            "连接已取消"
        );
        assert!(dispatch("pg_stage", &ticket).is_err());
    }

    #[test]
    fn cancel_during_database_handshake() {
        let server = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        server.set_nonblocking(true).unwrap();
        let port = server.local_addr().unwrap().port();
        let ticket = dispatch("pg_prepare", &json!({})).unwrap();
        let request = json!({"ticket":ticket["id"],"host":"127.0.0.1","port":port,"user":"test","database":"test"});
        let worker = std::thread::spawn(move || dispatch("pg_open", &request));
        let start = std::time::Instant::now();
        let _socket = loop {
            if let Ok(socket) = server.accept() {
                break socket;
            }
            assert!(start.elapsed() < Duration::from_secs(5));
            std::thread::sleep(Duration::from_millis(10));
        };
        assert_eq!(dispatch("pg_stage", &ticket).unwrap()["database"], true);
        dispatch("pg_abort", &ticket).unwrap();
        assert_eq!(worker.join().unwrap().unwrap_err(), "连接已取消");
    }

    #[test]
    #[ignore = "requires an isolated local PostgreSQL instance"]
    fn postgres_roundtrip_and_result_limit() {
        let port: u16 = std::env::var("POCKETSSH_TEST_PG_PORT")
            .unwrap()
            .parse()
            .unwrap();
        if let Ok(path) = std::env::var("POCKETSSH_TEST_PG_CA") {
            let ca = std::fs::read_to_string(path).unwrap();
            let verified = dispatch("pg_open",&json!({
                "host":"localhost","port":port,"user":"p0","database":"postgres","tls":"verify-full","ca":ca
            })).unwrap();
            dispatch("pg_close", &verified).unwrap();
            assert!(dispatch("pg_open",&json!({
                "host":"127.0.0.1","port":port,"user":"p0","database":"postgres","tls":"verify-full","ca":ca
            })).is_err());
        }
        let connection = dispatch(
            "pg_open",
            &json!({
                "host":"127.0.0.1","port":port,"user":"p0","database":"postgres","tls":"disable"
            }),
        )
        .unwrap();
        let id = connection["id"].as_u64().unwrap();
        let result = dispatch("pg_query", &json!({
            "id":id, "sql":"select 9223372036854775807::bigint as n, null::text as missing, ''::text as empty"
        })).unwrap();
        assert_eq!(result["rows"], json!([["9223372036854775807", null, ""]]));
        assert_eq!(result["columns"][0]["type"], "INT8");
        let sleeping = std::thread::spawn(move || {
            dispatch("pg_query", &json!({"id":id,"sql":"SELECT pg_sleep(10)"}))
        });
        let start = std::time::Instant::now();
        let session = sessions().lock().unwrap()[&id].clone();
        while !session.running.load(Ordering::Acquire) {
            assert!(start.elapsed() < Duration::from_secs(2));
            std::thread::sleep(Duration::from_millis(5));
        }
        std::thread::sleep(Duration::from_millis(100));
        dispatch("pg_cancel", &json!({"id":id})).unwrap();
        assert_eq!(
            sleeping.join().unwrap().unwrap_err(),
            "PostgreSQL SQLSTATE 57014"
        );
        assert!(start.elapsed() < Duration::from_secs(3));
        assert_eq!(
            dispatch("pg_query", &json!({"id":id,"sql":"SELECT 42"})).unwrap()["rows"],
            json!([["42"]])
        );
        let readonly = dispatch(
            "pg_query",
            &json!({"id":id,"sql":"CREATE TABLE denied (id int)"}),
        )
        .unwrap_err();
        assert_eq!(readonly, "PostgreSQL SQLSTATE 25006");
        assert_eq!(
            dispatch("pg_query", &json!({"id":id,"sql":"SELECT 1 WHERE false"})).unwrap()
                ["row_result"],
            true
        );
        let writer = dispatch("pg_open",&json!({
            "host":"127.0.0.1","port":port,"user":"p0","database":"postgres","tls":"disable","writable":true
        })).unwrap()["id"].as_u64().unwrap();
        dispatch(
            "pg_query",
            &json!({"id":writer,"sql":
                "CREATE TABLE preview_test (id integer primary key, payload text);
                 INSERT INTO preview_test VALUES (1,repeat('中',100000)),(2,'other');"
            }),
        )
        .unwrap();
        assert_eq!(
            dispatch(
                "pg_query",
                &json!({"id":writer,"sql":"UPDATE preview_test SET id=1 WHERE false"})
            )
            .unwrap()["row_result"],
            false
        );
        let preview = dispatch("pg_preview",&json!({
            "id":id,"schema":"public","table":"preview_test","filter_column":"id","filter_value":"1"
        })).unwrap();
        assert_eq!(preview["rows"].as_array().unwrap().len(), 1);
        assert_eq!(preview["rows"][0][1].as_str().unwrap().chars().count(), 128);
        // Primary-key order can differ from table column order. INCLUDE columns
        // must not become ordering keys, and tables without a key still open.
        dispatch("pg_query", &json!({"id":writer,"sql":
            "CREATE TABLE preview_composite (a int, b int, payload text, PRIMARY KEY (b,a) INCLUDE (payload));
             INSERT INTO preview_composite VALUES (1,2,'last'),(2,1,'first'),(1,1,'start');
             CREATE TABLE preview_no_key (payload text);
             INSERT INTO preview_no_key VALUES ('plain');"
        })).unwrap();
        let composite = dispatch(
            "pg_preview",
            &json!({
                "id":id,"schema":"public","table":"preview_composite"
            }),
        )
        .unwrap();
        assert_eq!(
            composite["rows"],
            json!([["1", "1", "start"], ["2", "1", "first"], ["1", "2", "last"]])
        );
        let no_key = dispatch(
            "pg_preview",
            &json!({
                "id":id,"schema":"public","table":"preview_no_key"
            }),
        )
        .unwrap();
        assert_eq!(no_key["rows"], json!([["plain"]]));
        dispatch(
            "pg_query",
            &json!({"id":writer,"sql":
                "DROP TABLE preview_composite, preview_no_key"
            }),
        )
        .unwrap();
        dispatch(
            "pg_query",
            &json!({"id":writer,"sql":"DROP TABLE preview_test"}),
        )
        .unwrap();
        dispatch("pg_close", &json!({"id":writer})).unwrap();
        let exceeded = dispatch(
            "pg_query",
            &json!({
                "id":id, "sql":"select null::text from generate_series(1,501)"
            }),
        )
        .unwrap();
        assert_eq!(exceeded["limited"], true);
        assert_eq!(exceeded["rows"].as_array().unwrap().len(), 500);
        assert!(dispatch("pg_query", &json!({"id":id,"sql":"SELECT 42"})).is_ok());
        dispatch("pg_close", &json!({"id":id})).unwrap();
    }
}
