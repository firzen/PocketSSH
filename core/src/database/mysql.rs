use super::*;
pub(super) fn error(e: &sqlx::Error) -> String {
    if let Some(db) = e.as_database_error() {
        format!("MySQL SQLSTATE {}", db.code().as_deref().unwrap_or("HY000"))
    } else if matches!(e, sqlx::Error::Tls(reason) if reason.to_string()=="server does not support TLS")
    {
        "服务器不支持 TLS".into()
    } else if matches!(e, sqlx::Error::Tls(_)) {
        "MySQL TLS 验证失败".into()
    } else {
        "MySQL 连接失败".into()
    }
}
pub(super) async fn connect(
    opts: MySqlConnectOptions,
    writable: bool,
) -> Result<(Db, Control), String> {
    let mut c = MySqlConnection::connect_with(&opts)
        .await
        .map_err(|e| error(&e))?;
    if !writable {
        sqlx::query("SET SESSION TRANSACTION READ ONLY")
            .execute(&mut c)
            .await
            .map_err(|e| error(&e))?;
    }
    let id = sqlx::query_scalar::<_, String>("SELECT CAST(CONNECTION_ID() AS CHAR)")
        .fetch_one(&mut c)
        .await
        .map_err(|e| error(&e))?
        .parse()
        .map_err(|_| "MySQL 连接失败")?;
    Ok((Db::My(c), Control::My(opts, id)))
}
fn quote(s: &str) -> String {
    format!("`{}`", s.replace('`', "``"))
}
pub(super) async fn run(
    c: &mut MySqlConnection,
    op: &str,
    r: &Value,
    sql: &str,
) -> Result<Value, String> {
    match op {
        "pg_objects" => {
            return mysql_query(
                c,
                "SELECT table_schema, table_name, table_type FROM information_schema.tables
             WHERE table_schema NOT IN ('information_schema','mysql','performance_schema','sys')
             ORDER BY table_schema, table_name",
                10000,
            )
            .await
        }
        "pg_query" => return mysql_query(c, sql, 500).await,
        _ => {}
    }
    let schema = r["schema"].as_str().ok_or("Schema 无效")?;
    let table = r["table"].as_str().ok_or("表名无效")?;
    let relation = format!("{}.{}", quote(schema), quote(table));
    let fields = sqlx::query_as::<_, (String, String, String)>(
        "SELECT COLUMN_NAME, DATA_TYPE, COLUMN_KEY FROM information_schema.columns
         WHERE TABLE_SCHEMA=? AND TABLE_NAME=? ORDER BY ORDINAL_POSITION LIMIT 101",
    )
    .bind(schema)
    .bind(table)
    .fetch_all(&mut *c)
    .await
    .map_err(|e| error(&e))?;
    if fields.is_empty() || fields.len() > 100 {
        return Err("表不存在、没有可读列或列数超过 100".into());
    }
    let valid = |name: &str| fields.iter().any(|f| f.0 == name);
    let mut cols = Vec::new();
    let mut order = Vec::new();
    let mut hashes = Vec::new();
    for (name, kind, key) in &fields {
        let col = quote(name);
        if key == "PRI" {
            order.push(col.clone());
        }
        hashes.push(format!("COALESCE(SHA2(CAST({col} AS BINARY),256),'-')"));
        if kind.ends_with("blob") || kind.ends_with("binary") {
            cols.push(format!("CONCAT(OCTET_LENGTH({col}),' bytes') AS {col}"));
        } else {
            cols.push(format!("LEFT(CAST({col} AS CHAR),128) AS {col}"));
        }
    }
    let hash = format!("SHA2(CONCAT_WS(',',{}),256)", hashes.join(","));
    if let Some(name) = r["detail_column"].as_str() {
        if !valid(name) {
            return Err("筛选列无效".into());
        }
        let sql = format!(
            "SELECT LEFT(CAST({} AS CHAR),65537) FROM {relation} WHERE {hash}=? LIMIT 1",
            quote(name)
        );
        let value = sqlx::query_scalar::<_, Option<String>>(&sql)
            .bind(r["locator"].as_str().unwrap_or(""))
            .fetch_optional(c)
            .await
            .map_err(|e| error(&e))?
            .ok_or("数据行已变化，请刷新预览")?;
        let limited = value.as_ref().is_some_and(|s| s.chars().count() > 65536);
        return Ok(
            json!({"value":value.map(|s|s.chars().take(65536).collect::<String>()),"limited":limited}),
        );
    }
    cols.push(hash);
    let mut clauses = String::new();
    if let Some(name) = r["filter_column"].as_str().filter(|s| !s.is_empty()) {
        if !valid(name) {
            return Err("筛选列无效".into());
        }
        let value = r["filter_value"].as_str().unwrap_or("");
        if value.len() > 1024 || value.contains('\0') {
            return Err("筛选值无效".into());
        }
        let hex: String = value.bytes().map(|b| format!("{b:02x}")).collect();
        clauses = format!(" WHERE BINARY CAST({} AS CHAR)=X'{hex}'", quote(name));
    }
    if let Some(name) = r["sort_column"].as_str().filter(|s| !s.is_empty()) {
        if !valid(name) {
            return Err("排序列无效".into());
        }
        let col = quote(name);
        order.retain(|v| v != &col);
        order.insert(
            0,
            format!(
                "{col} {}",
                if r["descending"] == true {
                    "DESC"
                } else {
                    "ASC"
                }
            ),
        );
    }
    if !order.is_empty() {
        clauses.push_str(&format!(" ORDER BY {}", order.join(",")));
    }
    let offset = r["offset"].as_u64().unwrap_or(0).min(1000000);
    let mut result = mysql_query(
        c,
        &format!(
            "SELECT {} FROM {relation}{clauses} LIMIT 21 OFFSET {offset}",
            cols.join(",")
        ),
        20,
    )
    .await?;
    result["columns"] = json!(fields
        .iter()
        .map(|f| json!({"name":f.0,"type":f.1}))
        .collect::<Vec<_>>());
    let mut ids = Vec::new();
    for row in result["rows"].as_array_mut().unwrap() {
        ids.push(row.as_array_mut().unwrap().pop());
    }
    result["locators"] = json!(ids);
    Ok(result)
}
