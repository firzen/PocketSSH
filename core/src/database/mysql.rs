use super::*;
pub(super) fn error(e: &sqlx::Error) -> String {
    if let Some(db) = e.as_database_error() {
        format_server_error(
            db.code().as_deref().unwrap_or("HY000"),
            db.try_downcast_ref::<sqlx::mysql::MySqlDatabaseError>()
                .map(|error| error.number())
                .unwrap_or(0),
            db.message(),
        )
    } else if matches!(e, sqlx::Error::Tls(reason) if reason.to_string()=="server does not support TLS")
    {
        "服务器不支持 TLS".into()
    } else if matches!(e, sqlx::Error::Tls(_)) {
        "MySQL TLS 验证失败".into()
    } else {
        "MySQL 连接失败".into()
    }
}
// Keep SQLSTATE first: callers use this prefix to distinguish query errors
// from broken connections. Never expose arbitrary server messages: syntax and
// constraint errors can echo SQL literals, passwords, or row values.
fn format_server_error(state: &str, number: u16, message: &str) -> String {
    let reason = match number {
        1146 => "表或视图不存在，请刷新对象列表并检查表名",
        1054 => "列不存在，请检查列名",
        1049 => "数据库不存在，请检查数据库名",
        1932 => "存储引擎找不到该表，请检查数据库表状态",
        1045 => "身份验证失败，请检查用户名、密码和登录来源权限",
        1044 => "没有访问该数据库的权限",
        1142 | 1143 | 1227 => "权限不足，请检查账号权限",
        1064 => "SQL 语法错误，请检查语句及服务器版本兼容性",
        1062 => "唯一键冲突，写入值与现有数据重复",
        1048 => "非空列不能写入 NULL",
        1364 => "必填列缺少值且没有默认值",
        1451 | 1452 => "外键约束冲突，请检查关联记录",
        1290 | 1792 | 1836 => "服务器或事务限制了写入，请检查只读设置",
        1205 => "等待锁超时，请稍后重试",
        1213 => "事务发生死锁，请重试事务",
        1317 => "查询已取消或中断",
        3024 => "查询执行超时",
        _ => match state {
            "42S02" => "表或视图不存在",
            "25006" => "当前事务为只读",
            _ if state.starts_with("08") => "数据库连接中断，请重新连接",
            _ => "数据库执行失败，请根据错误编号检查服务器错误说明",
        },
    };
    let mut result = format!("MySQL SQLSTATE {state} · 错误 {number} · {reason}");
    // These server errors contain object identifiers, not SQL or row values.
    if matches!(number, 1146 | 1054 | 1049 | 1932) {
        let detail: String = message
            .chars()
            .filter(|c| !c.is_control())
            .take(512)
            .collect();
        if !detail.is_empty() {
            result.push_str(" · ");
            result.push_str(&detail);
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::format_server_error;

    #[test]
    fn missing_table_includes_reason_and_server_object() {
        let result = format_server_error(
            "42S02",
            1146,
            "Table 'inoerp.ext_test_case_line' doesn't exist",
        );
        assert!(result.starts_with("MySQL SQLSTATE 42S02 "));
        assert!(result.contains("表或视图不存在"));
        assert!(result.contains("inoerp.ext_test_case_line"));
        assert!(result.contains("1146"));
    }

    #[test]
    fn sensitive_server_messages_are_not_exposed() {
        for number in [1045, 1064, 1062, 9999] {
            let result = format_server_error("HY000", number, "sensitive SQL literal");
            assert!(!result.contains("sensitive SQL literal"));
        }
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
        // Qualify sort keys so ORDER BY uses the original column type.
        if key == "PRI" {
            order.push(format!("t.{col}"));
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
            "SELECT LEFT(CAST({} AS CHAR),65537) FROM {relation} AS t WHERE {hash}=? LIMIT 1",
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
    cols.push(hash.clone());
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
        let col = format!("t.{}", quote(name));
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
    if !fields.iter().any(|field| field.2 == "PRI") {
        order.push(hash.clone());
    }
    clauses.push_str(&format!(" ORDER BY {}", order.join(",")));
    let offset = r["offset"].as_u64().unwrap_or(0).min(1000000);
    let mut result = mysql_query(
        c,
        &format!(
            "SELECT {} FROM {relation} AS t{clauses} LIMIT 21 OFFSET {offset}",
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
