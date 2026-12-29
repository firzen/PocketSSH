package com.example.pocketssh

import android.app.Activity
import android.app.AlertDialog
import android.text.InputType
import android.view.View
import android.widget.*
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.Executors

internal const val POSTGRES_ACCOUNT = "postgres-profiles.v1"

internal class PostgresWorkspace(
    private val activity: MainActivity,
    private val vault: Vault,
    private val syncer: WorkspaceSync,
    private val core: (JSONObject) -> JSONObject,
    private val hosts: () -> JSONArray,
    private val trusted: () -> JSONObject,
    private val theme: () -> Int,
    private val onProfilesChanged: () -> Unit,
    private val canSave: () -> Boolean,
) {
    private val database = Executors.newSingleThreadExecutor()
    private val control = Executors.newSingleThreadExecutor()
    private val sessions = mutableSetOf<Long>()
    private var pendingCsv: String? = null
    @Volatile private var closed = false

    private fun op(name: String, id: Long = 0) = JSONObject().put("op", name).put("id", id)
    private fun dp(value: Int) = (value * activity.resources.displayMetrics.density).toInt()
    private fun form() = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16), dp(8), dp(16), dp(8))
    }
    private fun scroll(view: View) = ScrollView(activity).apply { addView(view) }
    private fun text(value: String = "") = TextView(activity).apply { text = value; setTextIsSelectable(true) }
    private fun errorMessage(error: Throwable): String {
        val message = error.message ?: return L("核心操作失败")
        val reason = when (message) {
            "PostgreSQL SQLSTATE 57014" -> L("查询已取消或超时")
            "PostgreSQL SQLSTATE 42601" -> L("SQL 语法错误")
            "PostgreSQL SQLSTATE 25006" -> L("当前事务为只读")
            "PostgreSQL SQLSTATE 42501" -> L("权限不足")
            else -> return Localization.message(message)
        }
        return "$reason · ${message.takeLast(5)}"
    }
    private fun notify(message: String) = Toast.makeText(activity, message, Toast.LENGTH_LONG).show()
    private fun run(task: () -> JSONObject, completed: (Result<JSONObject>) -> Unit) {
        if (closed) return
        database.execute {
            val result = runCatching(task)
            activity.runOnUiThread { completed(result) }
        }
    }

    private fun profiles() = JSONArray(vault.read(POSTGRES_ACCOUNT) ?: "[]")
    private fun save(profile: JSONObject, remove: Boolean = false) {
        check(canSave()) { L("安全存储不可用或同步正在进行") }
        val saved = profiles()
        val next = JSONArray()
        for (i in 0 until saved.length()) {
            val item = saved.getJSONObject(i)
            if (item.getString("id") != profile.getString("id")) next.put(item)
        }
        if (!remove) next.put(profile.touch())
        if(remove) {
            val current=saved.records().single { it.getString("id")==profile.getString("id") }
            vault.writeAll(syncer.removeItem(POSTGRES_ACCOUNT,current,next))
        } else vault.write(POSTGRES_ACCOUNT, next.toString())
        onProfilesChanged()
    }

    fun connections(): List<JSONObject> = try {
        val records = profiles()
        (0 until records.length()).map { records.getJSONObject(it) }
    } catch (error: Exception) {
        notify(errorMessage(error))
        emptyList()
    }

    private fun connection(profile: JSONObject, writable: Boolean): JSONObject {
        val request = JSONObject(profile.toString()).put("op", "pg_open").put("writable", writable)
        val sshId = if (profile.isNull("sshHostID")) "" else profile.optString("sshHostID")
        if (sshId.isNotBlank()) {
            val candidates = hosts()
            val host = (0 until candidates.length()).map { candidates.getJSONObject(it) }
                .firstOrNull { it.optString("id").equals(sshId, ignoreCase = true) }
            val credential = host?.optJSONObject("credential")
            val fingerprint = host?.let { trusted().optString("${it.optString("address")}:${it.optInt("port", 22)}") }.orEmpty()
            check(host != null && credential != null && fingerprint.isNotEmpty()) {
                L("请先在 SSH 会话中验证此主机的指纹，并保存 SSH 凭据")
            }
            request.put("socket_directory", activity.cacheDir.absolutePath)
            request.put("ssh", JSONObject(credential.toString()).put("address", host.getString("address"))
                .put("port", host.optInt("port", 22)).put("user", host.getString("user")).put("trusted", fingerprint))
        }
        return request
    }

    private val pending = mutableSetOf<Long>()
    private fun abort(ticket: Long) {
        pending.remove(ticket)
        runCatching { core(op("pg_abort", ticket)) }
    }

    private fun openRequest(request: JSONObject, test: Boolean, completed: (Result<JSONObject>) -> Unit) {
        val ticket = try { core(op("pg_prepare")).getLong("id") }
        catch (error: Exception) { completed(Result.failure(error)); return }
        request.put("ticket", ticket)
        pending.add(ticket)
        // The database executor can still be occupied by an earlier query.
        // Restore the form immediately and discard any late result exactly once.
        fun cancel() {
            if (ticket !in pending) return
            abort(ticket)
            if (!closed && !activity.isDestroyed) completed(Result.failure(Exception(L("连接已取消"))))
        }
        val tunnel = request.has("ssh")
        val progress = AlertDialog.Builder(activity)
            .setMessage(if (tunnel) L("正在连接 SSH 隧道") else L("正在连接数据库"))
            .setNegativeButton(L("取消")) { _, _ -> cancel() }
            .setOnCancelListener { cancel() }.create()
        progress.setCanceledOnTouchOutside(false)
        val main = android.os.Handler(activity.mainLooper)
        val update = object : Runnable {
            override fun run() {
                if (ticket !in pending || activity.isFinishing || activity.isDestroyed) return
                if (!progress.isShowing) progress.show()
                if (tunnel) {
                    val connected = runCatching { core(op("pg_stage", ticket)).optBoolean("database") }.getOrDefault(false)
                    if (connected) progress.setMessage(L("正在连接数据库"))
                    else main.postDelayed(this, 250)
                }
            }
        }
        main.postDelayed(update, 250)
        run({
            try { core(request) } catch (error: Exception) {
                if (!test || request.optString("tls") != "verify-full" || request.has("ca") ||
                    error.message != "服务器不支持 TLS") throw error
                core(request.put("tls", "disable")).put("fallback", true)
            }
        }) { result ->
            main.removeCallbacks(update)
            if (progress.isShowing && !activity.isDestroyed) progress.dismiss()
            val cancelled = ticket !in pending || closed || activity.isFinishing || activity.isDestroyed
            if (ticket in pending) abort(ticket)
            if (cancelled) result.getOrNull()?.let { closeHandle(it.getLong("id")) }
            else completed(result)
        }
    }

    private var opening = false

    fun open(profile: JSONObject, row: View) {
        if (closed || opening) return
        fun connect(password: String?, prompt: AlertDialog? = null) {
            if (closed || opening) return
            val request = try {
                connection(profile, writable = false).apply {
                    if (password != null) put("password", password)
                }
            } catch (error: Exception) {
                notify(errorMessage(error))
                return
            }
            opening = true
            row.alpha = 0.55f
            prompt?.setCancelable(false)
            prompt?.getButton(-1)?.isEnabled = false
            prompt?.getButton(-2)?.isEnabled = false
            openRequest(request, false) { result ->
                prompt?.setCancelable(true)
                prompt?.getButton(-1)?.isEnabled = true
                prompt?.getButton(-2)?.isEnabled = true
                opening = false
                row.alpha = 1f
                result.onSuccess { reply ->
                    val handle = reply.getLong("id")
                    if (closed || activity.isFinishing || activity.isDestroyed) closeHandle(handle)
                    else { prompt?.dismiss(); workspace(handle, profile, writable = false) }
                }.onFailure { if (!closed) notify(errorMessage(it)) }
            }
        }
        if (!profile.isNull("password")) {
            connect(null)
            return
        }
        val password = EditText(activity).apply {
            hint = L("密码")
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            isSaveEnabled = false
        }
        val prompt = AlertDialog.Builder(activity).setTitle(profile.optString("name"))
            .setView(form().apply { addView(password) })
            .setNegativeButton(L("取消"), null)
            .setPositiveButton(L("连接"), null)
            .setOnDismissListener { password.text.clear() }
            .show()
        prompt.getButton(-1).setOnClickListener { connect(password.text.toString(), prompt) }
    }

    fun edit(existing: JSONObject?, initialGroup:String = "", mysql:Boolean = existing?.optString("engine") == "mysql") {
        val defaultPort = if (mysql) 3306 else 5432
        val dialog = android.app.Dialog(activity, theme())
        dialog.setCanceledOnTouchOutside(false)
        val body = form().apply {
            isFocusableInTouchMode = true
            setPadding(dp(16), 0, dp(16), dp(16))
        }
        fun section(title: String): LinearLayout {
            body.addView(activity.label(title, 14f, activity.secondary).apply {
                setPadding(dp(4), dp(8), dp(4), dp(8))
            })
            return form().apply {
                background = activity.surface(activity.panel, 12)
                body.addView(this, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(12) })
            }
        }
        val connectionInfo = section(L("连接信息"))
        val name = activity.syncField(connectionInfo, L("连接名称"), existing?.optString("name").orEmpty())
        val group = activity.syncField(connectionInfo, L("分组"), existing?.optString("group") ?: initialGroup)
        val address = activity.syncField(connectionInfo, L("主机地址"), existing?.optString("host").orEmpty())
        val db = activity.syncField(connectionInfo, L("数据库名"), existing?.optString("database").orEmpty())
        val auth = section(L("身份认证"))
        val user = activity.syncField(auth, L("用户名"), existing?.optString("user").orEmpty())
        val savedPassword = existing?.takeUnless { it.isNull("password") }?.optString("password").orEmpty()
        val password = activity.protectedKeyField(auth, L("密码"), savedPassword)
        fun check(parent: LinearLayout, title: String, initial: Boolean) = CheckBox(activity).apply {
            text = title
            textSize = 14f
            minHeight = dp(48)
            isChecked = initial
            parent.addView(this, LinearLayout.LayoutParams(-1, -2))
        }
        val remember = check(auth, L("加密保存数据库密码"), existing == null || !existing.isNull("password"))
        val writable = check(auth, L("以读写模式连接"), false)
        val advanced = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        val expandAdvanced = activity.syncDisclosure(body, L("高级设置"), advanced)
        val port = activity.syncField(advanced, L("端口"), existing?.optInt("port", defaultPort)?.toString() ?: defaultPort.toString())
        port.inputType = InputType.TYPE_CLASS_NUMBER
        val tls = check(advanced, L("验证证书和主机名"), existing?.optString("tls") != "disable")
        val ca = activity.syncField(advanced, "CA PEM", existing?.takeUnless { it.isNull("ca") }?.optString("ca").orEmpty())
        ca.isSingleLine = false
        ca.maxLines = 5
        val caGroup = ca.parent as View
        caGroup.visibility = if (tls.isChecked) View.VISIBLE else View.GONE
        tls.setOnCheckedChangeListener { _, enabled -> caGroup.visibility = if (enabled) View.VISIBLE else View.GONE }
        val sshHosts = hosts().let { list -> (0 until list.length()).map { list.getJSONObject(it) } }
            .filter { it.optString("id").isNotBlank() && it.has("credential") }
        val ids = listOf("") + sshHosts.map { it.getString("id") }
        val savedTunnel = existing?.takeUnless { it.isNull("sshHostID") }?.optString("sshHostID").orEmpty()
        val missingTunnel = savedTunnel.isNotBlank() && ids.none { it.equals(savedTunnel, true) }
        val choices = ids + if (missingTunnel) listOf(savedTunnel) else emptyList()
        advanced.addView(activity.label(L("SSH 隧道"), 13f))
        val tunnel = Spinner(activity).apply {
            val labels = listOf(L("直接连接")) + sshHosts.map { it.optString("name", it.optString("address")) } +
                if (missingTunnel) listOf(L("请先在 SSH 会话中验证此主机的指纹，并保存 SSH 凭据")) else emptyList()
            adapter = ArrayAdapter(activity, android.R.layout.simple_spinner_dropdown_item, labels)
            setSelection(choices.indexOfFirst { it.equals(savedTunnel, true) }.coerceAtLeast(0))
            minimumHeight = dp(48)
            advanced.addView(this)
        }
        expandAdvanced(!tls.isChecked || missingTunnel || savedTunnel.isNotBlank() ||
            ca.text.isNotBlank() || port.text.toString() != defaultPort.toString())
        val status = activity.syncProgress().apply {
            maxLines = 3
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        val actions = LinearLayout(activity)
        val footer = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(activity.panel)
            setPadding(dp(12), dp(8), dp(12), dp(8))
            addView(status)
            addView(actions)
        }
        var busy = false
        fun setBusy(value: Boolean) {
            busy = value
            dialog.setCancelable(!value)
            activity.setFormEnabled(body, !value)
            activity.setFormEnabled(actions, !value)
        }
        fun values(): JSONObject {
            val number = port.text.toString().toIntOrNull()
            require(number != null && number in 1..65535) {
                expandAdvanced(true)
                port.requestFocus()
                L("端口必须为 1–65535")
            }
            require(listOf(address, user, db).all { it.text.isNotBlank() }) { L("请输入主机、用户名和数据库名") }
            return JSONObject().put("id", existing?.getString("id") ?: UUID.randomUUID().toString().uppercase(java.util.Locale.ROOT))
                .put("name", name.text.toString().trim().ifBlank { address.text.toString().trim() })
                .put("group", group.text.toString().trim()).put("host", address.text.toString().trim())
                .put("port", number).put("user", user.text.toString().trim()).put("database", db.text.toString().trim())
                .put("password", password.text.toString()).put("tls", if (tls.isChecked) "verify-full" else "disable")
                .apply {
                    if (mysql) put("engine", "mysql")
                    if (tls.isChecked && ca.text.isNotBlank()) put("ca", ca.text.toString())
                    choices[tunnel.selectedItemPosition].takeIf(String::isNotBlank)?.let { put("sshHostID", it) }
                }
        }
        fun operation(test: Boolean) {
            try {
                val profile = values()
                val request = connection(profile, !test && writable.isChecked)
                val shouldSave = remember.isChecked || existing != null
                val persisted = JSONObject(profile.toString()).apply { if (!remember.isChecked) remove("password") }
                val saveAvailable = canSave()
                if (!test && shouldSave) check(saveAvailable) { L("安全存储不可用或同步正在进行") }
                setBusy(true)
                status.text = L("正在执行")
                openRequest(request, test) { result ->
                    setBusy(false)
                    result.onSuccess { reply ->
                        val handle = reply.getLong("id")
                        if (closed || test || !dialog.isShowing) closeHandle(handle)
                        if (!closed && dialog.isShowing) {
                            if (test) {
                                if (reply.optBoolean("fallback")) {
                                    expandAdvanced(true)
                                    tls.isChecked = false
                                }
                                status.text = L(if (reply.optBoolean("fallback")) "服务器不支持 TLS，关闭 TLS 后测试成功" else "数据库连接成功")
                            } else try {
                                if (shouldSave) save(persisted)
                                dialog.dismiss()
                                workspace(handle, profile, writable.isChecked)
                            } catch (error: Exception) {
                                closeHandle(handle)
                                status.text = errorMessage(error)
                            }
                        }
                    }.onFailure { status.text = errorMessage(it) }
                }
            } catch (error: Exception) { status.text = errorMessage(error) }
        }
        if (existing != null) {
            body.addView(activity.button(L("删除")) {
                AlertDialog.Builder(activity).setMessage(L("删除连接「{0}」？", existing.optString("name")))
                    .setNegativeButton(L("取消"), null).setPositiveButton(L("删除")) { _, _ ->
                        try { save(existing, remove = true); dialog.dismiss() }
                        catch (error: Exception) { status.text = errorMessage(error) }
                    }.show()
            })
        }
        fun action(title: String, weight: Float, click: () -> Unit): Button {
            val button = activity.button(title, click)
            button.setPadding(dp(3), 0, dp(3), 0)
            actions.addView(button, LinearLayout.LayoutParams(0, dp(48), weight).apply {
                setMargins(dp(3), 0, dp(3), 0)
            })
            return button
        }
        action(L("测试连接"), 1.4f) { operation(true) }
        action(L("保存"), 1f) {
            try {
                val profile = values()
                if (!remember.isChecked) profile.remove("password")
                save(profile)
                dialog.dismiss()
            } catch (error: Exception) { status.text = errorMessage(error) }
        }
        action(L("连接"), 1.1f) { operation(false) }.apply {
            background = activity.surface(activity.mint, 10)
            setTextColor(if (theme() == R.style.PocketSSHLightTheme) android.graphics.Color.WHITE else activity.chromeBackground)
        }
        dialog.setOnDismissListener { password.text.clear() }
        body.requestFocus()
        activity.showFormPage(dialog, if (mysql) "MySQL" else "PostgreSQL", scroll(body), footer) {
            if (!busy) dialog.dismiss()
        }
    }

    private fun workspace(handle: Long, profile: JSONObject, writable: Boolean) {
        sessions.add(handle)
        val body = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        lateinit var requestClose: () -> Unit
        var isOpen = true
        val light = theme() == R.style.PocketSSHLightTheme
        val accent = activity.mint
        val surface = if (light) 0xfff3f6f7.toInt() else 0xff19232b.toInt()
        val canvasColor = if (light) 0xffffffff.toInt() else 0xff11191f.toInt()
        val muted = if (light) 0xff596e7b.toInt() else 0xff92a6b3.toInt()
        body.setBackgroundColor(canvasColor)
        val compact = activity.resources.configuration.screenHeightDp < 480
        val mode = L(if (writable) "读写" else "只读")
        val heading = text("${profile.optString("name")} · ${profile.optString("database")}").apply {
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
            setTypeface(null, android.graphics.Typeface.BOLD)
            textSize = 15f
        }
        heading.setTextColor(if (light) 0xff202b32.toInt() else 0xffe6edf2.toInt())
        heading.compoundDrawablePadding = dp(6)
        val more = Button(activity, null, android.R.attr.borderlessButtonStyle).apply {
            text = "⋯"
            textSize = 22f
            contentDescription = L("更多操作")
            setPadding(0, 0, 0, 0)
        }
        val back = ImageButton(activity, null, android.R.attr.borderlessButtonStyle).apply {
            setImageResource(R.drawable.ic_back)
            setColorFilter(heading.currentTextColor)
            contentDescription = L("数据库对象")
        }
        val quickSql = Button(activity, null, android.R.attr.borderlessButtonStyle).apply {
            text = "SQL"
            setTextColor(accent)
            setPadding(0, 0, 0, 0)
        }
        body.addView(LinearLayout(activity).apply {
            addView(back, LinearLayout.LayoutParams(dp(44), dp(48)))
            gravity = android.view.Gravity.CENTER_VERTICAL
            addView(heading, LinearLayout.LayoutParams(0,-2,1f))
            addView(text(mode).apply {
                setTextColor(if (writable) (if (light) 0xff994900.toInt() else 0xffffb866.toInt()) else accent)
                textSize = 12f
                setPadding(dp(8),dp(4),dp(8),dp(4))
            })
            addView(quickSql, LinearLayout.LayoutParams(dp(48), dp(48)))
            addView(more, LinearLayout.LayoutParams(dp(48), dp(48)))
        })
        val context = text().apply {
            maxLines = 1
            setTypeface(null, android.graphics.Typeface.BOLD)
            setTextColor(heading.currentTextColor)
            setAutoSizeTextTypeUniformWithConfiguration(13, 17, 1, android.util.TypedValue.COMPLEX_UNIT_SP)
            ellipsize = android.text.TextUtils.TruncateAt.MIDDLE
            setPadding(dp(16), 0, dp(16), 0)
            gravity = android.view.Gravity.CENTER_VERTICAL
            setOnClickListener {
                AlertDialog.Builder(activity).setMessage(text).setPositiveButton(L("关闭"), null).show()
            }
        }
        fun rounded(color: Int) = android.graphics.drawable.GradientDrawable().apply {
            setColor(color)
            cornerRadius = dp(10).toFloat()
        }
        val editor = object : EditText(activity) {
            private val gutter = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                color = if (light) 0xff737b86.toInt() else 0xffa4acb5.toInt()
                textAlign = android.graphics.Paint.Align.RIGHT
            }
            override fun onDraw(canvas: android.graphics.Canvas) {
                super.onDraw(canvas)
                val lines = layout ?: return
                gutter.textSize = textSize * 0.8f
                val first = lines.getLineForVertical(scrollY)
                val last = lines.getLineForVertical(scrollY + height)
                for (line in first..last) {
                    canvas.drawText((line+1).toString(), dp(30).toFloat(),
                        (totalPaddingTop + lines.getLineBaseline(line)).toFloat(), gutter)
                }
            }
        }.apply {
            isSaveEnabled = false
            hint = L("请输入 SQL")
            gravity = android.view.Gravity.TOP or android.view.Gravity.START
            background = rounded(surface)
            textSize = 15f
            setPadding(dp(42),dp(12),dp(12),dp(12))
            isVerticalScrollBarEnabled = true
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            typeface = android.graphics.Typeface.MONOSPACE
        }
        val keywords = Regex("""(?i)\b(select|from|where|with|join|on|as|order|by|group|having|limit|offset|insert|update|delete|returning|into|values|and|or|null)\b""")
        val paintSQL = Runnable {
            val value = editor.text
            value.getSpans(0,value.length,android.text.style.ForegroundColorSpan::class.java).forEach { value.removeSpan(it) }
            if (value.length < 64000) for (match in keywords.findAll(value)) {
                value.setSpan(android.text.style.ForegroundColorSpan(if (light) 0xff6951ad.toInt() else 0xffc7a6ff.toInt()),
                    match.range.first,match.range.last+1,android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
        }
        editor.addTextChangedListener(object: android.text.TextWatcher {
            override fun beforeTextChanged(s:CharSequence?, start:Int, count:Int, after:Int) {}
            override fun onTextChanged(s:CharSequence?, start:Int, before:Int, count:Int) {}
            override fun afterTextChanged(s:android.text.Editable?) {
                editor.removeCallbacks(paintSQL)
                editor.postDelayed(paintSQL,100)
            }
        })
        var showResults = false
        val status = text().apply {
            setPadding(dp(8),dp(5),dp(8),dp(5))
            maxLines = 3
            textSize = 12f
            setTextColor(muted)
            setBackgroundColor(surface)
            fontFeatureSettings = "tnum"
        }
        status.accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        status.addTextChangedListener(object : android.text.TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                status.visibility = if (s.isNullOrEmpty()) View.GONE else View.VISIBLE
            }
            override fun afterTextChanged(s: android.text.Editable?) {}
        })
        status.visibility = View.GONE
        val pageRange = text().apply { gravity = android.view.Gravity.CENTER }
        var elapsed = ""
        var resultNotice = ""
        val resultView = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        var busy = false
        fun closeTab() {
            if (!isOpen) return
            isOpen = false
            editor.text.clear()
            editor.removeCallbacks(paintSQL)
            activity.removePage(body)
            sessions.remove(handle)
            closeHandle(handle)
        }
        requestClose = {
            val warnings = mutableListOf<String>()
            if (busy) warnings.add(L("正在执行的 SQL 会请求取消，已生效的更改不会撤销。"))
            if (editor.text.isNotBlank()) warnings.add(L("关闭后无法恢复编辑器内容。"))
            if (warnings.isEmpty()) closeTab()
            else AlertDialog.Builder(activity).setTitle(L("关闭会话？"))
                .setMessage(warnings.joinToString("\n"))
                .setNegativeButton(L("取消"), null)
                .setPositiveButton(L("放弃并关闭")) { _, _ -> closeTab() }.show()
        }
        var rows = JSONArray()
        var columns = JSONArray()
        var selected: JSONObject? = null
        var offset = 0
        var nextPage = false
        var sortColumn = ""
        var descending = false
        var filterColumn = ""
        var filterValue = ""
        var previewAvailable = false
        val controls = mutableListOf<Button>()
        var refreshControls: () -> Unit = {}
        val results = resultView
        var resultMode = "SQL"
        var previewColumns = JSONArray()
        var operationId = 0
        var sqlPage = 0
        var lastData: JSONObject? = null
        fun render(data: JSONObject, preview: Boolean) {
            rows = data.optJSONArray("rows") ?: JSONArray()
            columns = data.optJSONArray("columns") ?: JSONArray()
            resultView.removeAllViews()
            showResults = true
            editor.clearFocus()
            val keyboard = activity.getSystemService(android.content.Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager
            keyboard.hideSoftInputFromWindow(editor.windowToken,0)
            lastData = data
            if (preview) previewColumns = columns
            val first = if (preview) 0 else sqlPage * 50
            val emptyResult = rows.length() == 0 && !data.optBoolean("limited")
            if (columns.length() > 0) {
                val table = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
                val header = LinearLayout(activity)
                val frozen = mutableListOf<TextView>()
                val measure = TextView(activity).apply { textSize = 14f }
                val widths = IntArray(columns.length()) { index ->
                    measure.setTypeface(null, android.graphics.Typeface.BOLD)
                    var width = measure.paint.measureText(columns.getJSONObject(index).optString("name"))
                    measure.typeface = if (index == 0) android.graphics.Typeface.MONOSPACE else android.graphics.Typeface.DEFAULT
                    for (i in first until minOf(rows.length(), first + 50)) {
                        val value = rows.getJSONArray(i).optString(index)
                        width = maxOf(width, measure.paint.measureText(value.take(64)))
                        if (width >= dp(220)) break
                    }
                    (width.toInt() + dp(22)).coerceIn(dp(72), dp(240))
                }
                val available = resultView.width - dp(40)
                val spare = available - widths.sum()
                if (spare > 0) {
                    for (index in widths.indices) widths[index] += spare / widths.size
                    widths[widths.lastIndex] += spare % widths.size
                }
                val locators = data.optJSONArray("locators")
                fun row(values: List<String>, rowIndex: Int? = null) {
                    val line = if (rowIndex == null) header else LinearLayout(activity)
                    if (rowIndex != null) table.addView(line)
                    line.apply {
                        addView(text(if (rowIndex == null) "#" else ((if (preview) offset else 0) + rowIndex + 1).toString()).apply {
                            width = dp(40)
                            setTextIsSelectable(false)
                            height = dp(44)
                            gravity = android.view.Gravity.CENTER
                            setTextColor(muted)
                            setBackgroundColor(0x16888888)
                        })
                        values.forEachIndexed { column, value -> addView(text(value).apply {
                            setTextIsSelectable(false)
                            textSize = 14f
                            width = widths[column]
                            height = dp(44)
                            gravity = android.view.Gravity.CENTER_VERTICAL
                            maxLines = 1
                            val color = if (rowIndex == null) surface else canvasColor
                            setBackgroundColor(color)
                            if (column == 0) {
                                frozen.add(this)
                                translationZ = dp(1).toFloat()
                                typeface = android.graphics.Typeface.MONOSPACE
                            }
                            setTextColor(if (rowIndex == null) muted else if (column == 0) accent else editor.currentTextColor)
                            ellipsize = android.text.TextUtils.TruncateAt.END
                            setPadding(dp(10), 0, dp(10), 0)
                            if (rowIndex == null) setTypeface(null, android.graphics.Typeface.BOLD)
                            else setOnLongClickListener {
                                if (busy) return@setOnLongClickListener true
                                val name = columns.getJSONObject(column).optString("name")
                                val locator = locators?.optString(rowIndex).orEmpty()
                                val objectName = selected
                                fun showValue(full: String) {
                                    AlertDialog.Builder(activity).setTitle(name).setView(scroll(text(full).apply {
                                        setPadding(dp(16),dp(8),dp(16),dp(8))
                                    })).setPositiveButton(L("关闭"),null).show()
                                }
                                if (!preview || locator.isBlank() || objectName == null) showValue(value)
                                else {
                                    val detail = op("pg_preview",handle).put("schema",objectName.getString("schema"))
                                        .put("table",objectName.getString("table")).put("detail_column",name).put("locator",locator)
                                    busy = true
                                    operationId++
                                    refreshControls()
                                    run({ core(detail) }) { reply ->
                                        busy = false
                                        if (isOpen && !closed) {
                                            reply.onSuccess {
                                                val full = if (it.isNull("value")) "NULL" else it.optString("value")
                                                showValue(if (it.optBoolean("limited")) full + "\n\n" + L("长文本详情已达到显示上限") else full)
                                            }.onFailure { status.text = errorMessage(it) }
                                            refreshControls()
                                        }
                                    }
                                }
                                true
                            }
                        }) }
                    }
                    if (rowIndex != null) table.addView(View(activity).apply { setBackgroundColor(0x24888888) }, -1, dp(1))
                }
                row((0 until columns.length()).map { columns.getJSONObject(it).optString("name") })
                for (index in first until minOf(rows.length(), first + 50)) {
                    val values = rows.getJSONArray(index)
                    row((0 until values.length()).map { if (values.isNull(it)) "NULL" else values.optString(it) }, index)
                }
                val grid = LinearLayout(activity).apply {
                    orientation = LinearLayout.VERTICAL
                    addView(header)
                    if (!emptyResult) addView(scroll(table), LinearLayout.LayoutParams(-1,0,1f))
                }
                resultView.addView(HorizontalScrollView(activity).apply {
                    addView(grid, FrameLayout.LayoutParams(-2, if (emptyResult) -2 else -1))
                    post { scrollTo(0, 0) }
                    setOnScrollChangeListener { _, x, _, _, _ ->
                        val shift = (x - dp(40)).coerceAtLeast(0).toFloat()
                        frozen.forEach { it.translationX = if (width > widths[0] + dp(100)) shift else 0f }
                    }
                }, if (emptyResult) LinearLayout.LayoutParams(-1, -2) else LinearLayout.LayoutParams(-1, 0, 1f))
            }
            val returnsRows = columns.length() > 0 || data.optBoolean("row_result")
            if (returnsRows && emptyResult) {
                resultView.addView(text(L("没有结果")).apply { gravity = android.view.Gravity.CENTER; setTextColor(muted) },
                    LinearLayout.LayoutParams(-1,0,1f))
            }
            val range = when {
                rows.length() == 0 -> "0"
                preview -> "${offset + 1}–${offset + rows.length()}"
                else -> "${first + 1}–${minOf(first + 50, rows.length())}"
            }
            pageRange.text = range
            resultNotice = buildList {
                if (!returnsRows) add(L("影响 {0} 行", data.optInt("affected")))
                else if (!preview && rows.length() in 1..50) add(L("{0} 行", rows.length()))
                if (preview && rows.length() > 0) add(L("预览值可能已截断"))
                if (!preview && data.optBoolean("limited")) add(L("达到结果显示上限"))
                if (data.optBoolean("mixed")) add(L("仅显示首个结果集，请分别执行"))
            }.joinToString(" · ")
            status.text = resultNotice
            nextPage = if (preview) data.optBoolean("limited") else first + 50 < rows.length()
            previewAvailable = preview
        }
        fun operation(request: JSONObject, keepResults: Boolean = false, completed: (JSONObject) -> Unit) {
            if (busy) return
            busy = true
            operationId++
            val previousStatus = status.text.toString()
            if (!keepResults) {
                sqlPage = 0
                lastData = null
                elapsed = ""
                resultNotice = ""
                rows = JSONArray()
                columns = JSONArray()
                resultView.removeAllViews()
                previewAvailable = request.optString("op") == "pg_preview"
                showResults = resultMode != "SQL"
            }
            refreshControls()
            status.text = L("正在执行")
            val start = android.os.SystemClock.elapsedRealtime()
            run({ core(request) }) { reply ->
                busy = false
                if (isOpen && !closed) {
                    if (keepResults) status.text = previousStatus
                    reply.mapCatching(completed).onSuccess {
                        if (!keepResults) elapsed = "${android.os.SystemClock.elapsedRealtime() - start} ms"
                    }.onFailure { status.text = errorMessage(it) }
                    refreshControls()
                }
            }
        }
        fun previewRequest(objectName: JSONObject) = op("pg_preview", handle)
            .put("schema", objectName.getString("schema")).put("table", objectName.getString("table"))
            .put("offset", offset).put("sort_column", sortColumn).put("descending", descending)
            .put("filter_column", filterColumn).put("filter_value", filterValue)
        fun preview() {
            val objectName = selected ?: return
            resultMode = "数据"
            context.text = "${objectName.optString("schema")}.${objectName.optString("table")}"
            operation(previewRequest(objectName)) { render(it, true) }
        }
        fun action(title: String, click: () -> Unit) = Button(activity).apply {
            text = title
            setOnClickListener { click() }
            controls.add(this)
        }
        fun toolbar(vararg buttons: Button): LinearLayout {
            val strip = LinearLayout(activity).apply { gravity = android.view.Gravity.CENTER_VERTICAL }
            buttons.forEach { button ->
                button.stateListAnimator = null
                button.elevation = 0f
                button.translationZ = 0f
                button.isAllCaps = false
                button.minWidth = 0
                button.minimumWidth = 0
                button.setPadding(dp(3),0,dp(3),0)
                button.textSize = 13f
                button.maxLines = 1
                button.ellipsize = android.text.TextUtils.TruncateAt.END
                button.background = android.graphics.drawable.RippleDrawable(
                    android.content.res.ColorStateList.valueOf(0x22999999),rounded(canvasColor),null)
                strip.addView(button, LinearLayout.LayoutParams(0,dp(if (compact) 44 else 48),1f).apply { setMargins(dp(2),0,dp(2),0) })
            }
            strip.setBackgroundColor(canvasColor)
            return strip
        }
        fun stop() {
            if (!busy || closed) return
            val current = operationId
            status.text = L("正在请求取消")
            control.execute {
                runCatching { core(op("pg_cancel", handle)) }.onFailure { error ->
                    activity.runOnUiThread {
                        if (isOpen && !closed && busy && operationId == current)
                            status.text = L("取消失败") + " · " + errorMessage(error)
                    }
                }
            }
        }
        fun runSql(all: Boolean) {
            val source = editor.text.toString()
            val query = if (all) source else currentSql(source, editor.selectionStart, editor.selectionEnd)
            if (query.isNullOrBlank()) {
                status.text = if (source.isBlank()) L("请输入 SQL") else L("请选择 SQL，或点击运行全部")
                return
            }
            fun executeQuery() {
                resultMode = "SQL"
                context.text = L("查询结果")
                nextPage = false
                operation(op("pg_query", handle).put("sql", query)) { render(it, false) }
            }
            val confirm = try { writable && core(op("pg_review").put("sql",query)).optBoolean("confirm",true) }
                catch (error: Exception) { status.text = errorMessage(error); return }
            if (!confirm) executeQuery()
            else {
                val scope = when {
                    all -> L("运行全部")
                    editor.hasSelection() -> L("选中语句")
                    else -> L("当前语句")
                }
                AlertDialog.Builder(activity).setTitle(L("确认执行 SQL？"))
                    .setMessage(listOf(heading.text,scope,L("此操作可能更改数据，执行后无法保证撤销。")).joinToString("\n"))
                    .setNegativeButton(L("取消"),null)
                    .setPositiveButton(L("确认执行")) { _, _ -> if (isOpen && !closed && !busy) executeQuery() }.show()
            }
        }
        val execute = Button(activity).apply { setOnClickListener { if (busy) stop() else runSql(false) } }
        val objectPanel = form()
        val search = EditText(activity).apply {
            hint = L("搜索表或视图")
            isSingleLine = true
        }
        val empty = text().apply { gravity = android.view.Gravity.CENTER }
        val limit = text(L("对象列表已达到上限")).apply { visibility = View.GONE }
        val options = ListView(activity)
        val objectAdapter = ArrayAdapter<String>(activity, android.R.layout.simple_list_item_1)
        options.adapter = objectAdapter
        objectPanel.addView(search)
        objectPanel.addView(limit)
        objectPanel.addView(empty)
        objectPanel.addView(options, LinearLayout.LayoutParams(-1, 0, 1f))
        options.emptyView = empty
        var objectsVisible = true
        var objectRows: List<JSONArray>? = null
        var matchingObjects = emptyList<JSONArray>()
        fun filterObjects() {
            val value = search.text.toString()
            matchingObjects = objectRows.orEmpty().filter {
                "${it.optString(0)}.${it.optString(1)}".contains(value, ignoreCase = true)
            }
            empty.text = when {
                objectRows == null -> ""
                value.isBlank() -> L("没有可用的表或视图")
                else -> L("没有匹配的表或视图")
            }
            objectAdapter.clear()
            objectAdapter.addAll(matchingObjects.map { "${it.optString(0)}.${it.optString(1)}" })
        }
        search.addTextChangedListener(object : android.text.TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = filterObjects()
            override fun afterTextChanged(s: android.text.Editable?) {}
        })
        options.setOnItemClickListener { _, _, index, _ ->
            if (!busy) {
                val item = matchingObjects[index]
                selected = JSONObject().put("schema", item.getString(0)).put("table", item.getString(1))
                offset = 0
                sortColumn = ""
                descending = false
                filterColumn = ""
                filterValue = ""
                previewColumns = JSONArray()
                objectsVisible = false
                search.clearFocus()
                val keyboard = activity.getSystemService(android.content.Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager
                keyboard.hideSoftInputFromWindow(search.windowToken, 0)
                preview()
            }
        }
        fun objects() {
            objectsVisible = true
            status.text = ""
            editor.clearFocus()
            val keyboard = activity.getSystemService(android.content.Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager
            keyboard.hideSoftInputFromWindow(editor.windowToken, 0)
            refreshControls()
            if (objectRows == null) {
                operation(op("pg_objects", handle), keepResults = true) { data ->
                    val rows = data.optJSONArray("rows") ?: JSONArray()
                    objectRows = (0 until rows.length()).map { rows.getJSONArray(it) }
                    limit.visibility = if (data.optBoolean("limited")) View.VISIBLE else View.GONE
                    filterObjects()
                }
            }
        }
        fun changePage(direction:Int) {
            if (previewAvailable) {
                offset += direction * 20
                preview()
            } else lastData?.let {
                sqlPage += direction
                render(it,false)
                refreshControls()
            }
        }
        val previous = action("‹") { changePage(-1) }
        val next = action("›") { changePage(1) }
        val filter = action(L("筛选")) {
            if (previewAvailable) {
                val options = listOf("") + (0 until previewColumns.length()).map { previewColumns.getJSONObject(it).getString("name") }
                val panel = form()
                fun picker(title: String, current: String): Spinner {
                    panel.addView(text(title))
                    return Spinner(activity).apply {
                        adapter = ArrayAdapter(activity, android.R.layout.simple_spinner_dropdown_item,
                            options.map { it.ifBlank { L("默认") } })
                        setSelection(options.indexOf(current).coerceAtLeast(0))
                        panel.addView(this)
                    }
                }
                val sort = picker(L("排序"), sortColumn)
                val reverse = CheckBox(activity).apply { text = L("降序"); isChecked = descending; panel.addView(this) }
                val filterBy = picker(L("筛选"), filterColumn)
                val value = EditText(activity).apply { hint = L("筛选值"); setText(filterValue); panel.addView(this) }
                AlertDialog.Builder(activity).setTitle(L("筛选")).setView(scroll(panel)).setNegativeButton(L("取消"),null)
                    .setNeutralButton(L("清除")) { _, _ ->
                        sortColumn = ""; descending = false; filterColumn = ""; filterValue = ""; offset = 0
                        preview()
                    }
                    .setPositiveButton(L("应用")) { _, _ ->
                        sortColumn = options[sort.selectedItemPosition]
                        descending = reverse.isChecked
                        filterColumn = options[filterBy.selectedItemPosition]
                        filterValue = value.text.toString()
                        offset = 0
                        preview()
                    }.show()
            }
        }
        fun objectMetadata(indexes: Boolean) {
            val objectName = selected ?: return
            fun literal(value: String): String {
                if (profile.optString("engine") == "mysql") return "X'" + value.toByteArray().joinToString("") { "%02x".format(it) } + "'"
                val slash = 92.toChar().toString()
                return "E'" + value.replace(slash, slash + slash).replace("'", "''") + "'"
            }
            val schema = literal(objectName.getString("schema"))
            val table = literal(objectName.getString("table"))
            resultMode = if (indexes) "索引" else "结构"
            context.text = "${objectName.optString("schema")}.${objectName.optString("table")}"
            val sql = if (indexes && profile.optString("engine") == "mysql") {
                "SELECT INDEX_NAME, COLUMN_NAME, SEQ_IN_INDEX, NON_UNIQUE, INDEX_TYPE FROM information_schema.statistics WHERE table_schema = $schema AND table_name = $table ORDER BY INDEX_NAME, SEQ_IN_INDEX"
            } else if (indexes) {
                "SELECT indexname, indexdef FROM pg_catalog.pg_indexes WHERE schemaname = $schema AND tablename = $table ORDER BY indexname"
            } else {
                "SELECT column_name, data_type, is_nullable, column_default FROM information_schema.columns WHERE table_schema = $schema AND table_name = $table ORDER BY ordinal_position"
            }
            nextPage = false
            operation(op("pg_query", handle).put("sql", sql)) { render(it, false) }
        }
        fun delimited(separator: String, escape: (String) -> String): String = buildString {
            append((0 until columns.length()).joinToString(separator) { escape(columns.getJSONObject(it).optString("name")) })
            for (i in 0 until rows.length()) {
                val row = rows.getJSONArray(i)
                append(if (separator == ",") "\r\n" else "\n")
                append((0 until row.length()).joinToString(separator) { if (row.isNull(it)) "" else escape(row.optString(it)) })
            }
        }
        fun copyResults() {
            if (columns.length() > 0) {
                val clipboard = activity.getSystemService(android.content.Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
                val clip = android.content.ClipData.newPlainText(profile.engineName(), delimited("\t") { it })
                if (android.os.Build.VERSION.SDK_INT >= 24) clip.description.extras = android.os.PersistableBundle().apply {
                    putBoolean("android.content.extra.IS_SENSITIVE", true)
                }
                clipboard.setPrimaryClip(clip)
            }
        }
        fun exportResults() {
            if (columns.length() > 0) {
                val csv = delimited(",") { value -> "\"" + value.replace("\"", "\"\"") + "\"" }
                val create = {
                    pendingCsv = csv
                    activity.startActivityForResult(android.content.Intent(android.content.Intent.ACTION_CREATE_DOCUMENT)
                        .addCategory(android.content.Intent.CATEGORY_OPENABLE).setType("text/csv")
                        .putExtra(android.content.Intent.EXTRA_TITLE, if (previewAvailable) "postgres-preview.csv" else "postgres-result.csv"), 42)
                }
                if (previewAvailable || lastData?.optBoolean("limited") == true || lastData?.optBoolean("mixed") == true)
                    AlertDialog.Builder(activity)
                    .setMessage(if (previewAvailable) L("仅导出当前页。长文本可能已截断，二进制字段显示字节数。")
                        else L("仅导出已显示的结果。") + " " + L("{0} 行", rows.length()))
                    .setNegativeButton(L("取消"),null).setPositiveButton(L("导出 CSV")) { _, _ -> create() }.show()
                else create()
            }
        }
        val objectButton = action(L("数据库对象")) { objects() }
        fun editConnection() {
            try {
                val current = connections().firstOrNull { it.optString("id") == profile.optString("id") }
                edit(current ?: JSONObject(profile.toString()).apply { remove("password") })
            } catch (error: Exception) { status.text = errorMessage(error) }
        }
        val sqlButton = action("SQL") {
            search.clearFocus()
            val keyboard = activity.getSystemService(android.content.Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager
            keyboard.hideSoftInputFromWindow(search.windowToken, 0)
            objectsVisible = false
            showResults = false
            status.text = ""
            refreshControls()
        }
        val returnResults = action(L("查询结果")) {
            showResults = true
            editor.clearFocus()
            val keyboard = activity.getSystemService(android.content.Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager
            keyboard.hideSoftInputFromWindow(editor.windowToken, 0)
            status.text = resultNotice
            refreshControls()
        }
        back.setOnClickListener { objects() }
        quickSql.setOnClickListener { sqlButton.performClick() }
        val navigation = toolbar(objectButton, sqlButton, returnResults)
        body.addView(navigation)
        body.addView(context, LinearLayout.LayoutParams(-1, dp(44)))
        val modes = listOf("数据", "结构", "索引")
        val tabs = modes.map { name ->
            action(L(name)) { if (name == "数据") preview() else objectMetadata(name == "索引") }
        }
        val tabBar = toolbar(*tabs.toTypedArray(), filter)
        filter.layoutParams = LinearLayout.LayoutParams(dp(72), dp(48))
        val runMore = Button(activity).apply {
            text = "⋯"
            contentDescription = L("运行全部")
        }
        runMore.setOnClickListener {
            PopupMenu(activity, runMore).apply {
                menu.add(L("运行全部")).setOnMenuItemClickListener { runSql(true); true }
                show()
            }
        }
        val runBar = toolbar(runMore, execute)
        runMore.layoutParams = LinearLayout.LayoutParams(dp(52), dp(48))
        runMore.textSize = 21f
        val stopResult = Button(activity).apply {
            text = L("停止")
            setOnClickListener { stop() }
        }
        more.setOnClickListener {
            val showing = !objectsVisible && showResults
            PopupMenu(activity, more).apply {
                fun item(title: String, click: () -> Unit) {
                    menu.add(title).setOnMenuItemClickListener { click(); true }
                }
                if (!busy) {
                    if (objectsVisible) item(L("刷新")) {
                        objectRows = null
                        limit.visibility = View.GONE
                        filterObjects()
                        objects()
                    }
                    if (showing && resultMode != "SQL") item(L("刷新")) {
                        if (resultMode == "数据") preview() else objectMetadata(resultMode == "索引")
                    }
                    if (showing && columns.length() > 0) {
                        item(L("复制结果及表头")) { copyResults() }
                        item(L("导出 CSV")) { exportResults() }
                    }
                    if (showing && lastData != null) item(L("结果详情")) {
                        val details = buildList {
                            if (previewAvailable || rows.length() > 50) add(L("{0} 行", rows.length()))
                            if (resultNotice.isNotBlank()) add(resultNotice)
                            if (elapsed.isNotBlank()) add(elapsed)
                        }
                        AlertDialog.Builder(activity).setTitle(L("结果详情"))
                            .setMessage(details.joinToString("\n"))
                            .setPositiveButton(L("关闭"), null).show()
                    }
                    item(L("编辑连接…")) { editConnection() }
                }
                item(L("关闭")) { requestClose() }
                show()
            }
        }
        body.addView(tabBar)
        body.addView(objectPanel, LinearLayout.LayoutParams(-1, 0, 1f))
        body.addView(editor, LinearLayout.LayoutParams(-1, 0, 1f))
        body.addView(results, LinearLayout.LayoutParams(-1, 0, 1f))
        body.addView(status)
        val footer = toolbar(previous, next, stopResult)
        footer.addView(pageRange, 1, LinearLayout.LayoutParams(0, -2, 1f))
        body.addView(footer)
        body.addView(runBar)
        for (button in listOf(previous, next)) {
            button.layoutParams = LinearLayout.LayoutParams(dp(48), dp(48))
            button.textSize = 21f
        }
        previous.contentDescription = L("上一页")
        next.contentDescription = L("下一页")
        heading.minimumHeight = dp(44)
        heading.gravity = android.view.Gravity.CENTER_VERTICAL
        refreshControls = {
            fun visible(yes: Boolean) = if (yes) View.VISIBLE else View.GONE
            val editing = !objectsVisible && !showResults
            val showingResult = !objectsVisible && showResults
            val browsing = showingResult && resultMode != "SQL"
            objectPanel.visibility = visible(objectsVisible)
            editor.visibility = visible(editing)
            results.visibility = visible(showingResult)
            runBar.visibility = visible(editing)
            navigation.visibility = visible(!browsing)
            back.visibility = visible(browsing)
            quickSql.visibility = visible(browsing)
            back.isEnabled = !busy
            quickSql.isEnabled = !busy
            heading.setPadding(if (browsing) 0 else dp(16), 0, 0, 0)
            heading.setCompoundDrawablesRelativeWithIntrinsicBounds(if (browsing) 0 else R.drawable.ic_database, 0, 0, 0)
            context.visibility = visible(browsing)
            tabBar.visibility = visible(browsing)
            runMore.visibility = visible(!busy)
            objectButton.isSelected = objectsVisible || browsing
            sqlButton.isSelected = editing
            returnResults.isSelected = showingResult && resultMode == "SQL"
            for (button in listOf(objectButton, sqlButton, returnResults)) {
                button.setTextColor(if (button.isSelected) accent else muted)
                button.setTypeface(null, if (button.isSelected) android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)
            }
            execute.text = if (busy) L("停止") else L("运行 SQL")
            execute.background = rounded(if (busy) surface else accent)
            execute.setTextColor(if (busy) accent else canvasColor)
            controls.forEach { it.isEnabled = !busy }
            returnResults.visibility = visible(!objectsVisible && lastData != null && resultMode == "SQL")
            tabs.forEachIndexed { index, button ->
                val current = modes[index] == resultMode
                button.background = android.graphics.drawable.LayerDrawable(arrayOf(
                    android.graphics.drawable.ColorDrawable(if (current) accent else canvasColor),
                    android.graphics.drawable.ColorDrawable(canvasColor)
                )).apply { setLayerInset(1,0,0,0,if (current) dp(2) else 0) }
                button.setTextColor(if (current) accent else muted)
                button.isSelected = current
            }
            filter.visibility = if (resultMode == "数据") View.VISIBLE else View.INVISIBLE
            filter.isEnabled = !busy && previewColumns.length() > 0
            val filtered = filterColumn.isNotEmpty() || sortColumn.isNotEmpty()
            filter.setTextColor(if (filtered) accent else muted)
            filter.text = L("筛选") + if (filtered) " •" else ""
            stopResult.visibility = visible(busy && !editing)
            val paging = showingResult && columns.length() > 0 && (if (previewAvailable) offset > 0 || nextPage else rows.length() > 50)
            pageRange.visibility = visible(paging)
            footer.visibility = visible(paging || stopResult.visibility == View.VISIBLE)
            previous.visibility = visible(paging)
            next.visibility = previous.visibility
            previous.isEnabled = !busy && (if (previewAvailable) offset >= 20 else sqlPage > 0)
            next.isEnabled = !busy && nextPage && lastData != null
        }
        body.isFocusableInTouchMode = true
        refreshControls()
        activity.openDatabasePage(profile, body, requestClose)
        objects()
    }

    fun exportResult(requestCode: Int, resultCode: Int, data: android.content.Intent?): Boolean {
        if (requestCode != 42) return false
        val csv = pendingCsv
        pendingCsv = null
        val uri = data?.data
        if (resultCode == Activity.RESULT_OK && uri != null && csv != null) {
            run({
                val stream = activity.contentResolver.openOutputStream(uri) ?: error(L("保存失败"))
                stream.bufferedWriter(Charsets.UTF_8).use { it.write(csv) }
                JSONObject()
            }) { result -> if (!closed) result.onFailure { notify(errorMessage(it)) } }
        }
        return true
    }

    private fun closeHandle(handle: Long) {
        val close = { runCatching { core(op("pg_close", handle)) }; Unit }
        if (control.isShutdown) Thread(close, "postgres-close").start() else control.execute(close)
    }

    fun destroy() {
        closed = true
        pending.toList().forEach(::abort)
        sessions.toList().forEach(::closeHandle)
        sessions.clear()
        database.shutdown()
        control.shutdown()
    }
}
