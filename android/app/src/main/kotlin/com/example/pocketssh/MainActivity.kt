package com.example.pocketssh

import android.app.Activity
import android.app.AlertDialog
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.widget.*
import android.view.ViewGroup
import android.view.View
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors

class MainActivity : Activity() {
    companion object { init { System.loadLibrary("pocketssh_core") } }
    private external fun coreCall(request:String):String
    private fun core(request:JSONObject):JSONObject {
        val result = JSONObject(coreCall(request.toString()))
        check(result.optBoolean("ok")) { result.optString("error",L("核心操作失败")) }
        return result.optJSONObject("data") ?: JSONObject()
    }
    private fun request(op:String,id:Long=0) = JSONObject().put("op",op).put("id",id)
    private lateinit var oneDrive:OneDrive
    private lateinit var zmodem:ZmodemTransfers
    private lateinit var vault:Vault
    private var hosts = JSONArray()
    private var trusted = JSONObject()
    private lateinit var root:LinearLayout
    private lateinit var content:LinearLayout
    private lateinit var toolbar:LinearLayout
    private lateinit var tabsRow:LinearLayout
    private var displayedSession:Session? = null
    private lateinit var hostPane:LinearLayout
    private lateinit var footer:TextView
    private val collapsedGroups = mutableSetOf<String>()
    private var hostQuery = ""
    private val wide get() = resources.configuration.screenWidthDp >= 720
    private val preferences by lazy { getSharedPreferences("appearance",MODE_PRIVATE) }
    private val primary = Color.WHITE
    private val interfaceScale get() = preferences.getFloat("interfaceScale",1f)
    private val chromeBackground = Color.rgb(18,25,32)
    private val sidebar = Color.rgb(28,37,46)
    private val panel = Color.rgb(35,46,54)
    private val mint = Color.rgb(120,217,184)
    private val secondary = Color.rgb(138,150,166)
    private fun dp(value:Int) = (value * resources.displayMetrics.density).toInt()
    private fun surface(color:Int,radius:Int=8) = GradientDrawable().apply { setColor(color);cornerRadius=dp(radius).toFloat() }
    private fun label(value:String,size:Float=14f,color:Int=primary) = TextView(this).apply { text=value;setTag(R.id.preference_base_size,size);textSize=size*interfaceScale;setTextColor(color);setPadding(dp(12),dp(10),dp(12),dp(10)) }
    private fun line(parent:LinearLayout) { parent.addView(View(this).apply { setBackgroundColor(0x20FFFFFF) },LinearLayout.LayoutParams(-1,dp(1))) }

    private lateinit var status:TextView
    private lateinit var terminal:TerminalView
    private val handler = Handler(Looper.getMainLooper())
    private val workers = Executors.newFixedThreadPool(2)
    private val polling = Executors.newSingleThreadExecutor()
    private var destroyed = false
    private var vaultReady = true
    private var syncBusy = false
    private var exitRequested = false
    private var quitProgress:AlertDialog? = null
    private fun showQuitProgress() {
        if(quitProgress!=null || destroyed) return
        val body=LinearLayout(this).apply {
            orientation=LinearLayout.VERTICAL;gravity=android.view.Gravity.CENTER;setPadding(dp(24),dp(24),dp(24),dp(24))
            addView(ProgressBar(this@MainActivity),LinearLayout.LayoutParams(dp(48),dp(48)))
            addView(label(L("正在同步，即将退出"),20f).apply {gravity=android.view.Gravity.CENTER;setTypeface(null,Typeface.BOLD)})
            addView(label(L("同步完成后将自动退出，请稍候。"),14f,secondary).apply {gravity=android.view.Gravity.CENTER})
        }
        quitProgress=AlertDialog.Builder(this).setView(body).setCancelable(false).create().also {it.show()}
    }
    private fun hideQuitProgress() {quitProgress?.dismiss();quitProgress=null}
    private var exitReady = false
    private var pollRunning = false
    private var selected:Session? = null
    private var lastSession:Session? = null
    private var keyImportTarget:EditText? = null
    private val sessions = mutableListOf<Session>()
    private data class Session(val host:JSONObject,val handle:Long,var revision:Long=0,var frame:JSONObject=JSONObject(),var trustShown:Boolean=false,var closed:Boolean=false,var fontSizeSp:Float?=null)
    override fun onCreate(savedInstanceState:Bundle?) {
        setTheme(R.style.PocketSSHTheme)
        super.onCreate(savedInstanceState)
        Localization.language=preferences.getString("language","system") ?: "system"
        if(preferences.getString("terminalFont",null) in listOf(null,"monospace","serif-monospace")) {
            preferences.edit().putString("terminalFont",TerminalFonts.DEFAULT).apply()
        }
        if(android.os.Build.VERSION.SDK_INT>=33) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT) { navigateBack() }
        }
        window.setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        vault = Vault(this)
        oneDrive = OneDrive(vault) { core(it) }
        zmodem = ZmodemTransfers(this,{core(it)},{notice(it)})
        try { hosts = JSONArray(vault.read("hosts.v1") ?: "[]");trusted = JSONObject(vault.read("trust.v1") ?: "{}") }
        catch (_:Exception) { vaultReady = false;notice(L("安全存储读取失败，禁止覆盖已有资料；仍可取消保存后临时连接。")) }
        buildWorkspace()
        handler.post(poller)
        if(intent?.data?.scheme=="msauth") handleOneDriveCallback(intent.data.toString()) else automaticSync(false)
    }
    private fun buildWorkspace() {
        val active=selected
        window.statusBarColor=chromeBackground;window.navigationBarColor=chromeBackground
        root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL;setBackgroundColor(chromeBackground) }
        toolbar = LinearLayout(this).apply { gravity=android.view.Gravity.CENTER_VERTICAL;setPadding(dp(4),0,dp(4),0) }
        toolbar.addView(label("PocketSSH",20f).apply { setTypeface(null,Typeface.BOLD) },LinearLayout.LayoutParams(0,dp(56),1f))
        toolbar.addView(iconButton(L("设置"),R.drawable.ic_settings) { settingsDialog() })
        root.addView(toolbar);line(root)
        val workspace=LinearLayout(this)
        hostPane=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;setBackgroundColor(sidebar) }
        workspace.addView(hostPane,LinearLayout.LayoutParams(if(wide) dp(280) else -1,-1))
        val sessionPane=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
        tabsRow=LinearLayout(this)
        sessionPane.addView(HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled=false;setBackgroundColor(sidebar);addView(tabsRow) })
        content=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
        sessionPane.addView(content,LinearLayout.LayoutParams(-1,0,1f))
        workspace.addView(sessionPane,LinearLayout.LayoutParams(0,-1,1f))
        root.addView(workspace,LinearLayout.LayoutParams(-1,0,1f))
        line(root)
        val navigation=LinearLayout(this).apply { gravity=android.view.Gravity.CENTER_VERTICAL }
        navigation.addView(iconButton(L("主机"),R.drawable.ic_hosts) { showHosts() })
        navigation.addView(iconButton(L("会话"),R.drawable.ic_terminal) { (lastSession?.takeIf { it in sessions } ?: sessions.lastOrNull())?.let { showSession(it) } ?: showEmptySession() })
        footer=label(L("SSH · UTF-8   0 个会话"),11f,secondary).apply { setOnClickListener { syncDialog() };contentDescription=L("同步设置") }
        navigation.addView(footer,LinearLayout.LayoutParams(0,-2,1f));root.addView(navigation)
        root.setOnApplyWindowInsetsListener { view,insets ->
            if(android.os.Build.VERSION.SDK_INT>=30) {
                navigation.visibility=if(!wide && insets.isVisible(android.view.WindowInsets.Type.ime())) View.GONE else View.VISIBLE
                val bars=insets.getInsets(android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.ime())
                view.setPadding(bars.left,bars.top,bars.right,bars.bottom)
            } else { @Suppress("DEPRECATION") view.setPadding(insets.systemWindowInsetLeft,insets.systemWindowInsetTop,insets.systemWindowInsetRight,insets.systemWindowInsetBottom) }
            insets
        }
        setContentView(root);applyAppearance();root.requestApplyInsets();if(active!=null) showSession(active) else showHosts()
    }
    private fun notice(text:String) { if(!destroyed) Toast.makeText(this,Localization.message(text),Toast.LENGTH_LONG).show() }
    private fun button(label:String,action:()->Unit) = Button(this).apply {
        text=label;setTag(R.id.preference_base_size,12f);textSize=12f*interfaceScale;isAllCaps=false;setTextColor(mint);minWidth=0;minimumWidth=0
        background=surface(panel);setPadding(dp(12),dp(6),dp(12),dp(6))
        layoutParams=LinearLayout.LayoutParams(-2,dp(44)).apply { setMargins(dp(3),dp(3),dp(3),dp(3)) }
        setOnClickListener { action() }
    }
    private fun iconButton(title:String,icon:Int,action:()->Unit) = button(title,action).apply {
        setCompoundDrawablesRelativeWithIntrinsicBounds(icon,0,0,0);compoundDrawablePadding=dp(6)
    }
    private fun setFormEnabled(view:View,enabled:Boolean) {
        view.isEnabled=enabled
        if(view is ViewGroup) for(i in 0 until view.childCount) setFormEnabled(view.getChildAt(i),enabled)
    }
    private fun field(parent:LinearLayout,label:String,value:String="",secret:Boolean=false,multi:Boolean=false):EditText {
        val edit = EditText(this).apply {
            hint = label;setText(value)
            inputType = if(secret) InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD else InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            if(multi) { inputType = inputType or InputType.TYPE_TEXT_FLAG_MULTI_LINE; minLines=3;maxLines=5 }
            isSingleLine = !multi
            // setSingleLine can replace the transformation; restore masking last.
            if(secret) transformationMethod=android.text.method.PasswordTransformationMethod.getInstance()
            setTextColor(primary);setHintTextColor(secondary);setTag(R.id.preference_base_size,14f);textSize=14f*interfaceScale
            background=surface(chromeBackground)
            setPadding(dp(12),dp(10),dp(12),dp(10))
        }
        val group=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
        group.addView(label(label,11f,secondary));group.addView(edit);parent.addView(group);return edit
    }
    private fun form():Pair<LinearLayout,ScrollView> {
        val layout = LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;setPadding(dp(20),dp(12),dp(20),dp(12));setBackgroundColor(sidebar) }
        return layout to ScrollView(this).apply { addView(layout) }
    }
    private fun saveHosts(next:JSONArray,fromSync:Boolean=false) { check(!syncBusy || fromSync) { L("同步进行中，请稍后保存主机") };check(vaultReady) { L("安全存储尚未成功读取，禁止覆盖已有资料") };vault.write("hosts.v1",next.toString());hosts=next }
    private fun showHosts() {
        toolbar.visibility=View.VISIBLE
        hostPane.visibility=View.VISIBLE;renderHosts()
        if(wide) {
            val current=selected ?: lastSession?.takeIf { it in sessions } ?: sessions.lastOrNull()
            if(current!=null) showSession(current) else showEmptySession()
        } else {
            if(::terminal.isInitialized) terminal.clearFocus()
            (getSystemService(INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager).hideSoftInputFromWindow(root.windowToken,0)
            selected=null;rebuildTabs();(content.parent as View).visibility=View.GONE
        }
    }
    private fun renderHosts() {
        hostPane.removeAllViews()
        val heading=LinearLayout(this).apply { gravity=android.view.Gravity.CENTER_VERTICAL }
        heading.addView(label(L("主机"),17f).apply { setTypeface(null,Typeface.BOLD) },LinearLayout.LayoutParams(0,-2,1f))
        heading.addView(button("＋") { connectDialog(null,null) });hostPane.addView(heading)
        val search=EditText(this).apply {
            hint=L("搜索主机或分组");setText(hostQuery);setTextColor(primary);setHintTextColor(secondary);setTag(R.id.preference_base_size,14f);textSize=14f*interfaceScale;isSingleLine=true
            setPadding(dp(12),dp(10),dp(12),dp(10));background=surface(chromeBackground)
        }
        hostPane.addView(search,LinearLayout.LayoutParams(-1,dp(48)).apply { setMargins(dp(10),0,dp(10),dp(10)) })
        line(hostPane)
        val list=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;setPadding(dp(8),dp(8),dp(8),dp(8)) }
        fun render(query:String) {
            list.removeAllViews()
            val filtered=(0 until hosts.length()).map { it to hosts.getJSONObject(it) }.filter { (_,h)->
                query.isBlank() || listOf("name","address","user","group").any { h.optString(it).contains(query,true) }
            }
            for((group,items) in filtered.groupBy { it.second.optString("group").ifBlank { "未分组" } }.toSortedMap()) {
                val collapsed=query.isBlank() && group in collapsedGroups
                list.addView(label("${if(collapsed) "▸" else "▾"}  ${if(group=="未分组") L("未分组") else group}   ${items.size}",13f,secondary).apply {
                    isClickable=true;setOnClickListener { if(!collapsedGroups.add(group)) collapsedGroups.remove(group);render(search.text.toString()) }
                })
                if(!collapsed) for((index,host) in items.sortedBy { it.second.optString("name").lowercase() }) {
                    val row=LinearLayout(this).apply { gravity=android.view.Gravity.CENTER_VERTICAL;setPadding(dp(8),dp(4),dp(4),dp(4));background=surface(panel) }
                    row.addView(ImageView(this).apply { setImageResource(R.drawable.ic_terminal);importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO },LinearLayout.LayoutParams(dp(40),dp(40)).apply { rightMargin=dp(8) })
                    val details=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
                    details.addView(label(host.optString("name"),15f).apply { setPadding(0,dp(4),0,0) })
                    details.addView(label("${host.optString("user")}@${host.optString("address")}:${host.optInt("port",22)}",11f,secondary).apply { setPadding(0,dp(4),0,dp(8));maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END })
                    row.addView(details,LinearLayout.LayoutParams(0,-2,1f))
                    row.addView(label("›",18f,secondary))
                    row.setOnClickListener { openHost(host,index) }
                    row.setOnLongClickListener { connectDialog(host,index);true }
                    list.addView(row,LinearLayout.LayoutParams(-1,-2).apply { bottomMargin=dp(6) })
                }
            }
            if(filtered.isEmpty()) {
                list.addView(label(if(query.isBlank()) L("还没有保存的主机") else L("没有匹配的主机"),16f))
                list.addView(label(if(query.isBlank()) L("新建连接开始使用。主机凭据由系统安全存储保护。") else L("尝试主机名称、地址、用户名或分组。"),12f,secondary))
                if(query.isBlank()) list.addView(button(L("＋ 新建连接")) { connectDialog(null,null) })
                else list.addView(button(L("清除搜索")) { search.setText("") })
            }
        }
        search.addTextChangedListener(object:android.text.TextWatcher {
            override fun beforeTextChanged(s:CharSequence?,start:Int,count:Int,after:Int) {}
            override fun onTextChanged(s:CharSequence?,start:Int,before:Int,count:Int) { hostQuery=s?.toString() ?: "";render(hostQuery) }
            override fun afterTextChanged(s:android.text.Editable?) {}
        })
        hostPane.addView(ScrollView(this).apply { addView(list) },LinearLayout.LayoutParams(-1,0,1f))
        line(hostPane);hostPane.addView(label(L("点击连接 · 长按编辑"),11f,secondary));render(hostQuery)
    }
    private fun showEmptySession() {
        toolbar.visibility=View.VISIBLE
        selected=null;content.removeAllViews()
        if(!wide) hostPane.visibility=View.GONE
        (content.parent as View).visibility=View.VISIBLE
        val empty=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;gravity=android.view.Gravity.CENTER }
        empty.addView(label("›_",40f,mint).apply { typeface=Typeface.MONOSPACE })
        empty.addView(label(L("没有打开的会话"),20f));empty.addView(label(L("选择主机连接，或新建连接。"),13f,secondary))
        if(hosts.length()==0) empty.addView(button(L("＋ 新建连接")) { connectDialog(null,null) })
        else empty.addView(button(L("选择主机")) { showHosts() })
        content.addView(empty,LinearLayout.LayoutParams(-1,-1));rebuildTabs()
    }
    private fun openHost(host:JSONObject,index:Int?) {
        val secret=host.optJSONObject("credential")
        if(secret==null) { connectDialog(host,index);return }
        startSession(host,secret)
    }
    private fun startSession(host:JSONObject,secret:JSONObject) {
        try {
            val connection=JSONObject(host.toString()).apply { remove("credential") }
            for(key in listOf("password","pem","passphrase")) connection.put(key,secret.optString(key))
            connection.put("trusted",trusted.optString("${host.optString("address")}:${host.optInt("port",22)}"))
            val response=core(request("connect").put("connection",connection))
            val session=Session(JSONObject(host.toString()).apply { remove("credential") },response.getLong("id"))
            sessions.add(session);showSession(session)
        } catch(e:Exception) { notice(e.message ?: L("连接失败")) }
    }
    private fun connectDialog(existing:JSONObject?,index:Int?) {
        val (form,scroll)=form();val credential=existing?.optJSONObject("credential")
        form.setPadding(dp(16),dp(6),dp(16),dp(8))
        fun compactField(parent:LinearLayout,title:String,value:String="",secret:Boolean=false,multi:Boolean=false):EditText {
            val edit=field(parent,title,value,secret,multi)
            val container=edit.parent as LinearLayout
            container.getChildAt(0).setPadding(dp(4),dp(5),dp(4),dp(3))
            edit.setPadding(dp(10),dp(6),dp(10),dp(6))
            edit.minimumHeight=dp(40)
            return edit
        }
        val name=compactField(form,L("名称"),existing?.optString("name") ?: "")
        val address=compactField(form,L("主机地址"),existing?.optString("address") ?: "")
        val identity=LinearLayout(this).apply { orientation=LinearLayout.HORIZONTAL };form.addView(identity)
        val user=compactField(identity,L("用户名"),existing?.optString("user") ?: "")
        val port=compactField(identity,L("端口"),(existing?.optInt("port",22) ?: 22).toString()).apply { inputType=InputType.TYPE_CLASS_NUMBER }
        (user.parent as View).layoutParams=LinearLayout.LayoutParams(0,-2,1f).apply {marginEnd=dp(8)}
        (port.parent as View).layoutParams=LinearLayout.LayoutParams(dp(80),-2)
        val group=compactField(form,L("分组"),existing?.optString("group","")?.takeUnless { it=="未分组" } ?: "")
        val keyMode=CheckBox(this).apply { text=L("使用 SSH 私钥");isChecked=!credential?.optString("pem").isNullOrEmpty() };form.addView(keyMode)
        val password=compactField(form,L("SSH 密码"),credential?.optString("password") ?: "",true)
        var passwordVisible=false
        lateinit var revealPassword:Button
        fun setPasswordVisible(visible:Boolean) {
            val start=password.selectionStart;val end=password.selectionEnd
            passwordVisible=visible
            password.transformationMethod=if(visible) null else android.text.method.PasswordTransformationMethod.getInstance()
            if(start>=0 && end>=0) password.setSelection(start,end)
            revealPassword.text=L(if(visible) "隐藏密码" else "显示 SSH 密码")
            revealPassword.contentDescription=L(if(visible) "隐藏 SSH 密码" else "显示 SSH 密码")
        }
        revealPassword=button(L("显示 SSH 密码")) {
            if(passwordVisible) {setPasswordVisible(false);return@button}
            val saved=try {globalSyncPassword()} catch(_:Exception) {notice(L("无法读取全局加密密码"));return@button}
            if(saved.isEmpty()) {setPasswordVisible(true);return@button}
            val (verification,verificationScroll)=form()
            verification.addView(label(L("输入本机与同步共用的加密密码后，显示此连接的 SSH 密码。"),12f,secondary))
            val candidate=field(verification,L("统一加密密码"),secret=true)
            val verificationDialog=AlertDialog.Builder(this).setTitle(L("验证统一加密密码")).setView(verificationScroll)
                .setNegativeButton(L("取消"),null).setPositiveButton(L("验证并显示"),null).create()
            verificationDialog.setOnDismissListener {candidate.text.clear()}
            verificationDialog.setOnShowListener {verificationDialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                if(candidate.text.toString()==saved) {setPasswordVisible(true);verificationDialog.dismiss()}
                else candidate.error=L("加密密码验证失败，SSH 密码保持隐藏")
            }}
            verificationDialog.show()
        }
        val passwordGroup=password.parent as LinearLayout
        val passwordCaption=passwordGroup.getChildAt(0)
        passwordGroup.removeView(passwordCaption)
        val passwordHeader=LinearLayout(this).apply {orientation=LinearLayout.HORIZONTAL;gravity=android.view.Gravity.CENTER_VERTICAL}
        passwordHeader.addView(passwordCaption,LinearLayout.LayoutParams(0,-2,1f))
        revealPassword.layoutParams=LinearLayout.LayoutParams(-2,dp(36))
        revealPassword.setPadding(dp(8),0,dp(8),0)
        revealPassword.background=null
        passwordHeader.addView(revealPassword)
        passwordGroup.addView(passwordHeader,0)
        val pem=compactField(form,L("私钥内容（粘贴）"),credential?.optString("pem") ?: "",false,true)
        val importKey=button(L("导入私钥文件")) {
            keyImportTarget=pem
            startActivityForResult(android.content.Intent(android.content.Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(android.content.Intent.CATEGORY_OPENABLE);type="*/*"
            },41)
        };form.addView(importKey)
        val passphrase=compactField(form,L("私钥口令（可留空）"),credential?.optString("passphrase") ?: "",true)
        fun authMode() { (password.parent as View).visibility=if(keyMode.isChecked) android.view.View.GONE else android.view.View.VISIBLE;(pem.parent as View).visibility=if(keyMode.isChecked) android.view.View.VISIBLE else android.view.View.GONE;(passphrase.parent as View).visibility=(pem.parent as View).visibility;importKey.visibility=(pem.parent as View).visibility }
        keyMode.setOnCheckedChangeListener { _,_->setPasswordVisible(false);authMode() };authMode()
        val save=CheckBox(this).apply { text=L("保存主机");isChecked=true };form.addView(save)
        val remember=CheckBox(this).apply { text=L("在系统安全存储中记住凭据");isChecked=credential!=null };form.addView(remember)
        remember.isEnabled=save.isChecked
        save.setOnCheckedChangeListener { _,checked-> remember.isEnabled=checked }
        val dialog=AlertDialog.Builder(this).setTitle(L("SSH 连接")).setView(scroll).setNegativeButton(L("取消"),null).setPositiveButton(L("连接"),null).create()
        dialog.setOnDismissListener { keyImportTarget=null;password.text.clear();pem.text.clear();passphrase.text.clear() }
        dialog.setOnShowListener { dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            val number=port.text.toString().toIntOrNull()
            if(address.text.isBlank()||user.text.isBlank()||number==null||number !in 1..65535||(keyMode.isChecked&&pem.text.isBlank())) { notice(L("请输入主机、用户名、有效端口及认证资料"));return@setOnClickListener }
            val host=JSONObject().put("name",name.text.toString().trim().ifBlank { address.text.toString().trim() }).put("address",address.text.toString().trim()).put("user",user.text.toString().trim()).put("port",number).put("group",group.text.toString().trim().ifBlank { "未分组" })
            val secret=JSONObject().put("password",if(keyMode.isChecked) "" else password.text.toString()).put("pem",if(keyMode.isChecked) pem.text.toString() else "").put("passphrase",if(keyMode.isChecked) passphrase.text.toString() else "")
            try {
                if(save.isChecked) {
                    val saved=JSONObject(host.toString());if(remember.isChecked) saved.put("credential",secret)
                    val next=JSONArray(hosts.toString());if(index!=null&&index<next.length()) next.put(index,saved) else next.put(saved);saveHosts(next)
                }
                renderHosts();startSession(host,secret);dialog.dismiss()
            } catch(e:Exception) { notice(e.message ?: L("连接失败")) }
        }};dialog.show()
    }
    private fun sessionMark(session: Session):String {
        val state=session.frame.optString("status")
        return when {
            session.closed || state=="已断开" -> "○"
            state=="已连接" -> "●"
            session.frame.optBoolean("ended") -> "⚠"
            else -> "◌"
        }
    }
    private lateinit var sessionAction:Button
    private fun updateConnectionBar(session:Session) {
        val state=if(session.closed) "已断开" else session.frame.optString("status","连接中")
        status.text="${sessionMark(session)}  ${Localization.message(state)}"
        status.setTextColor(if(state=="已连接") mint else secondary)
        val ended=session.closed || session.frame.optBoolean("ended")
        sessionAction.text=if(ended) L("重连") else "⋮"
        sessionAction.contentDescription=if(ended) L("重新连接") else L("会话操作")
    }
    private fun reconnect(session:Session) {
        disconnect(session)
        val index=(0 until hosts.length()).firstOrNull {
            val host=hosts.getJSONObject(it)
            listOf("name","address","user","port","group").all { field -> host.opt(field)==session.host.opt(field) }
        }
        connectDialog(if(index==null) session.host else hosts.getJSONObject(index),index)
    }
    private fun rebuildTabs() {
        tabsRow.removeAllViews();footer.text=L("SSH · UTF-8   {0} 个会话" ,sessions.size)
        for(session in sessions) {
            val tab=LinearLayout(this).apply { gravity=android.view.Gravity.CENTER_VERTICAL;background=surface(if(selected===session) panel else sidebar).apply { if(selected===session) setStroke(dp(1),mint) } }
            tab.addView(button("${sessionMark(session)} ${session.host.optString("name")}") { showSession(session) }.apply { setTextColor(if(selected===session) mint else secondary) })
            tab.addView(button("×") { AlertDialog.Builder(this).setTitle(L("关闭会话？")).setMessage(L("连接将断开，远端任务可能中断。")).setNegativeButton(L("取消"),null).setPositiveButton(L("关闭")) { _,_->
                try { core(request("close",session.handle)) } catch(_:Exception) {}
                session.closed=true;sessions.remove(session)
                if(selected===session) { sessions.lastOrNull()?.let { showSession(it) } ?: showHosts() } else rebuildTabs()
            }.show() }.apply { contentDescription=L("关闭 {0} 会话" ,session.host.optString("name")) })
            tabsRow.addView(tab)
            if(selected===session && displayedSession!==session) tab.post { tab.requestRectangleOnScreen(android.graphics.Rect(0,0,tab.width,tab.height),true) }
        }
        displayedSession=selected
    }
    private fun showSession(session:Session) {
        toolbar.visibility=if(wide) View.VISIBLE else View.GONE
        selected=session;lastSession=session;hostPane.visibility=if(wide) View.VISIBLE else View.GONE
        (content.parent as View).visibility=View.VISIBLE;content.removeAllViews();rebuildTabs()
        val connectionBar=LinearLayout(this).apply { gravity=android.view.Gravity.CENTER_VERTICAL }
        connectionBar.addView(label("${session.host.optString("user")}@${session.host.optString("address")}:${session.host.optInt("port",22)}",12f,secondary).apply {
            typeface=Typeface.MONOSPACE;maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.MIDDLE
        },LinearLayout.LayoutParams(0,-2,1f))
        status=label(Localization.message(if(session.closed) "已断开" else session.frame.optString("status","连接中")),12f,mint).apply { maxLines=2 }
        connectionBar.addView(status,LinearLayout.LayoutParams(-2,-2))
        sessionAction=button("⋮") {
            if(session.closed || session.frame.optBoolean("ended")) reconnect(session)
            else android.widget.PopupMenu(this,sessionAction).apply {
                menu.add(L("断开")).setOnMenuItemClickListener { disconnect(session);true }
            }.show()
        }
        status.maxWidth=dp(140)
        connectionBar.addView(sessionAction)
        updateConnectionBar(session)
        content.addView(connectionBar)
        terminal=TerminalView(this).apply {
            fontSizeSp=session.fontSizeSp ?: preferences.getFloat("terminalSize",if(resources.configuration.smallestScreenWidthDp<600) 11f else 14f)
            configureStyle(preferences.getString("terminalFont",TerminalFonts.DEFAULT) ?: TerminalFonts.DEFAULT)
            fontSizeChanged={ session.fontSizeSp=it }
            snapshot=session.frame
            input={ text,key,paste-> try { core(request("input",session.handle).put("text",text).put("key",key).put("paste",paste)) } catch(e:Exception) { notice(e.message ?: L("输入失败")) } }
            scroll={ lines->try { core(request("scroll",session.handle).put("lines",lines)) } catch(_:Exception) {} }
            resize={ rows,cols->if(!session.closed) { try { core(request("resize",session.handle).put("rows",rows).put("cols",cols)) } catch (_:Exception) {} } }
        }
        content.addView(terminal,LinearLayout.LayoutParams(-1,0,1f));terminal.requestFocus()
        val controls=LinearLayout(this)
        for((label,text) in listOf("Esc" to "\u001b","Tab" to "\t","Ctrl-C" to "\u0003","Ctrl-D" to "\u0004")) controls.addView(button(label) { terminal.input(text,false,false) })
        for((label,key) in listOf("↑" to "up","↓" to "down","←" to "left","→" to "right")) controls.addView(button(label) { terminal.input(key,true,false) })
        content.addView(HorizontalScrollView(this).apply { addView(controls) })
    }
    private fun disconnect(session:Session) {
        zmodem.close(session.handle)
        try { core(request("close",session.handle)) } catch(e:Exception) { notice(e.message ?: L("断开失败")) }
        session.closed=true;session.frame.put("status","已断开")
        if(selected===session) updateConnectionBar(session)
        rebuildTabs()
    }
    private val poller=object:Runnable {
        override fun run() {
            if(destroyed) return
            if(!pollRunning) {
                pollRunning=true;val active=sessions.filter { !it.closed }.toList()
                polling.execute {
                    val frames=active.mapNotNull { session->try { session to core(request("frame",session.handle).put("revision",session.revision)) } catch(_:Exception) { null } }
                    runOnUiThread {
                        if(!destroyed) for((session,frame) in frames) if(!session.closed&&!frame.optBoolean("unchanged")) {
                            val statusChanged=session.frame.optString("status")!=frame.optString("status")
                            session.frame=frame;session.revision=frame.optLong("revision")
                            if(statusChanged) rebuildTabs()
                            if(selected===session) { terminal.snapshot=frame;updateConnectionBar(session) }
                            if(frame.optBoolean("needsTrust")&&!session.trustShown) { session.trustShown=true;verify(session,frame.optString("fingerprint")) }
                        }
                        if(!destroyed) for(session in active) if(!session.closed) zmodem.update(session.handle,session.frame)
                        pollRunning=false
                    }
                }
            }
            handler.postDelayed(this,80)
        }
    }
    private fun verify(session:Session,fingerprint:String) {
        AlertDialog.Builder(this).setTitle(L("验证主机指纹")).setMessage(L("{0}:{1}\n{2}\n请通过可信渠道核对。保存后如指纹变化将阻止连接。" ,session.host.optString("address"),session.host.optInt("port"),fingerprint))
            .setCancelable(false).setNegativeButton(L("拒绝")) { _,_->try { core(request("trust",session.handle).put("accept",false)) } catch(_:Exception) {} }
            .setPositiveButton(L("信任并继续")) { _,_->
                try {
                    val next=JSONObject(trusted.toString()).put("${session.host.optString("address")}:${session.host.optInt("port")}",fingerprint)
                    vault.write("trust.v1",next.toString());trusted=next
                    core(request("trust",session.handle).put("accept",true))
                } catch(_:Exception) { try { core(request("trust",session.handle).put("accept",false)) } catch(_:Exception) {};notice(L("无法保存指纹，已拒绝本次连接")) }
            }.show()
    }
    private fun settingsDialog() {
        AlertDialog.Builder(this).setTitle(L("设置")).setItems(arrayOf(L("外观"),L("终端"),L("同步"),L("语言"))) { _,which ->
            when(which) { 0 -> appearanceDialog();1 -> terminalSettings();2 -> syncDialog();3 -> languageDialog() }
        }.setNegativeButton(L("关闭"),null).show()
    }
    private fun languageDialog() {
        val values=arrayOf("system","en","zh")
        AlertDialog.Builder(this).setTitle(L("语言"))
            .setSingleChoiceItems(arrayOf(L("跟随系统"),"English","简体中文"),values.indexOf(Localization.language)) { dialog,index ->
                Localization.language=values[index]
                preferences.edit().putString("language",values[index]).apply()
                dialog.dismiss()
                buildWorkspace()
                settingsDialog()
            }.setNegativeButton(L("返回")) { _,_ -> settingsDialog() }.show()
    }
    private fun choice(title:String,names:Array<String>,values:Array<String>,key:String,refresh:()->Unit) {
        AlertDialog.Builder(this).setTitle(title).setSingleChoiceItems(names,values.indexOf(preferences.getString(key,values[0]))) { dialog,index ->
            preferences.edit().putString(key,values[index]).apply();dialog.dismiss();applyAppearance();refresh()
        }.setNegativeButton(L("取消"),null).show()
    }
    private fun appearanceDialog() {
        val (body,scroll)=form()
        fun options(title:String, labels:List<String>, selected:Int, choose:(Int)->Unit) {
            body.addView(label(title,13f,secondary))
            val strip=LinearLayout(this)
            labels.forEachIndexed { index,name ->
                val option=button(if(index==selected) "✓ $name" else name) { choose(index) }
                option.isSelected=index==selected
                option.setPadding(0,0,0,0)
                strip.addView(option,LinearLayout.LayoutParams(0,dp(48),1f))
            }
            body.addView(strip)
        }
        lateinit var dialog:AlertDialog
        fun reload() { dialog.dismiss();applyAppearance();appearanceDialog() }
        val sizes=listOf(0.9f,1f,1.15f)
        options(L("界面字号"),listOf(L("小"),L("标准"),L("大")),sizes.indexOf(interfaceScale)) {
            preferences.edit().putFloat("interfaceScale",sizes[it]).apply();reload()
        }
        body.addView(button(L("恢复默认")) {
            preferences.edit().remove("interfaceScale").apply();reload()
        })
        dialog=AlertDialog.Builder(this).setTitle(L("外观")).setView(scroll).setNegativeButton(L("返回")) { _,_ -> settingsDialog() }.create()
        dialog.show()
    }
    private fun applyAppearance() {
        setTheme(R.style.PocketSSHTheme)
        fun update(view:View) {
            if(view is TerminalView) return
            if(view is TextView) {
                val base=view.getTag(R.id.preference_base_size) as? Float ?: (view.textSize/resources.displayMetrics.scaledDensity).also { view.setTag(R.id.preference_base_size,it) }
                view.textSize=base*interfaceScale
                view.setTextColor(if(view is Button) mint else primary)
                if(view is EditText) view.setHintTextColor(secondary)
                if(view is Button) view.background=surface(panel)
            }
            if(view is ViewGroup) for(i in 0 until view.childCount) update(view.getChildAt(i))
        }
        update(root);root.setBackgroundColor(chromeBackground);hostPane.setBackgroundColor(sidebar)
        (tabsRow.parent as View).setBackgroundColor(sidebar)
        renderHosts(); rebuildTabs();selected?.let { updateConnectionBar(it) }
        window.statusBarColor=chromeBackground;window.navigationBarColor=chromeBackground
        val flags=android.view.View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or android.view.View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility=window.decorView.systemUiVisibility and flags.inv()
    }
    private fun terminalSettings() {
        val form=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;setPadding(dp(20),dp(10),dp(20),dp(10)) }
        val preview=TextView(this)
        val sizeLabel=label(L("终端字号"))
        lateinit var fontButton:Button
        var sizeBar:SeekBar?=null
        fun refresh(apply:Boolean=true) {
            val family=preferences.getString("terminalFont",TerminalFonts.DEFAULT) ?: TerminalFonts.DEFAULT
            fontButton.text=L("等宽字体　　")+if(family==TerminalFonts.DEFAULT) L("中英统一等宽（Noto）") else L("系统等宽")
            preview.text=L("user@server ~ % ls -la\nDocuments  Downloads  README.md\n连接成功 · UTF-8")
            preview.textSize=preferences.getFloat("terminalSize",if(resources.configuration.smallestScreenWidthDp<600) 11f else 14f)
            preview.typeface=TerminalFonts.face(this,family)
            preview.setPadding(dp(12),dp(16),dp(12),dp(16))
            preview.setTextColor(Color.BLACK or 0xe5e5e5)
            preview.setBackgroundColor(Color.BLACK or 0x12151c)
            sizeLabel.text=L("终端字号：{0} sp" ,Math.round(preview.textSize/resources.displayMetrics.scaledDensity))
            sizeBar?.progress=(preview.textSize/resources.displayMetrics.scaledDensity).toInt()-7
            if(apply) for(session in sessions) session.fontSizeSp=null
            if(apply && ::terminal.isInitialized) { terminal.fontSizeSp=preview.textSize/resources.displayMetrics.scaledDensity;terminal.configureStyle(family) }
        }
        fontButton=button(L("等宽字体")) { choice(L("等宽字体"),arrayOf(L("中英统一等宽（Noto）"),L("系统等宽")),arrayOf(TerminalFonts.DEFAULT,"system-monospace"),"terminalFont") { refresh() } }
        form.addView(fontButton)
        form.addView(sizeLabel)
        form.addView(SeekBar(this).apply {
            sizeBar=this
            max=21;progress=preferences.getFloat("terminalSize",if(resources.configuration.smallestScreenWidthDp<600) 11f else 14f).toInt()-7
            setOnSeekBarChangeListener(object:SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(bar:SeekBar?,value:Int,fromUser:Boolean) { if(fromUser) { preferences.edit().putFloat("terminalSize",(value+7).toFloat()).apply();sizeLabel.text=L("终端字号：{0} sp" ,value+7);refresh() } }
                override fun onStartTrackingTouch(bar:SeekBar?) {}
                override fun onStopTrackingTouch(bar:SeekBar?) {}
            })
        })
        form.addView(label(L("字体预览"),13f,secondary));form.addView(preview);form.addView(button(L("恢复默认")) { preferences.edit().remove("terminalSize").remove("terminalFont").apply();refresh() })
        form.addView(label(L("更改即时生效，仅保存在本机。"),12f,secondary));refresh(false)
        AlertDialog.Builder(this).setTitle(L("终端")).setView(ScrollView(this).apply { addView(form) }).setNegativeButton(L("返回")) { _,_ -> settingsDialog() }.show()
    }
    private fun globalSyncPassword():String {
        vault.read("sync-password.v1")?.let {return it}
        val active=if(vault.read("sync-provider.v1")=="onedrive") "onedrive-auto.v1" else "autosync.v1"
        for(key in listOf(active,"autosync.v1","onedrive-auto.v1").distinct()) {
            val password=JSONObject(vault.read(key) ?: "{}").optString("password")
            if(password.isNotEmpty()) {vault.write("sync-password.v1",password);return password}
        }
        return ""
    }
    private fun syncField(parent:LinearLayout,title:String,value:String,masked:Boolean=false):EditText {
        val edit=field(parent,title,value,masked)
        val group=edit.parent as LinearLayout
        group.orientation=LinearLayout.HORIZONTAL
        group.gravity=android.view.Gravity.CENTER_VERTICAL
        group.getChildAt(0).layoutParams=LinearLayout.LayoutParams(dp(112),-2)
        edit.layoutParams=LinearLayout.LayoutParams(0,-2,1f)
        group.setPadding(0,dp(2),0,dp(2))
        return edit
    }
    private fun syncDialog(preferred:String?=null) {
        if(!vaultReady || syncBusy) {notice(L("安全存储不可用或同步正在进行"));return}
        val saved=try {globalSyncPassword()} catch(_:Exception) {notice(L("无法读取全局加密密码"));return}
        val (body,scroll)=form()
        body.setPadding(dp(12),dp(6),dp(12),dp(6))
        body.isFocusableInTouchMode=true
        val security=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
        body.addView(button(L("加密与自动解锁　⌄")) {
            security.visibility=if(security.visibility==View.VISIBLE) View.GONE else View.VISIBLE
        })
        body.addView(security)
        val password=syncField(security,L("加密密码"),saved,true)
        val confirm=syncField(security,L("确认密码"),saved,true)
        security.addView(label(L("密码由 Android 安全存储保存，启动时自动读取。"),12f,secondary))
        fun validatedPassword():String? {
            val value=password.text.toString()
            if(value.codePointCount(0,value.length)<6 || value!=confirm.text.toString()) {
                security.visibility=View.VISIBLE
                confirm.error=L("密码至少 6 个字符，且两次一致");return null
            }
            return value
        }
        val tabs=LinearLayout(this)
        body.addView(tabs)
        fun pane()=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;body.addView(this) }
        val s3=pane()
        val drive=pane()
        val dialog=AlertDialog.Builder(this).setTitle(L("同步设置")).setView(scroll).setNegativeButton(L("关闭"),null)
            .setNeutralButton(L("测试连接"),null).setPositiveButton(L("立即同步"),null).create()
        dialog.show()
        val s3Action=s3SyncPane(s3,body,dialog,::validatedPassword)
        val connected=try {oneDrive.connected()} catch(_:Exception) {false}
        val driveAction=oneDrivePane(drive,body,dialog,connected,::validatedPassword)
        fun select(useDrive:Boolean) {
            drive.visibility=if(useDrive) View.VISIBLE else View.GONE
            s3.visibility=if(useDrive) View.GONE else View.VISIBLE
            for(i in 0 until tabs.childCount) {
                val tab=tabs.getChildAt(i) as Button
                val active=(i==1)==useDrive
                tab.isSelected=active
                tab.background=surface(if(active) mint else panel)
                tab.setTextColor(if(active) chromeBackground else primary)
            }
            val action=if(useDrive) driveAction else s3Action
            for(which in listOf(AlertDialog.BUTTON_NEUTRAL,AlertDialog.BUTTON_POSITIVE)) {
                dialog.getButton(which).apply {
                    isEnabled=action!=null && (!useDrive || connected)
                    setOnClickListener { action?.invoke(which==AlertDialog.BUTTON_NEUTRAL) }
                }
            }
        }
        for((i,title) in listOf("S3 / R2","OneDrive").withIndex()) {
            tabs.addView(button(title) { select(i==1) },LinearLayout.LayoutParams(0,dp(44),1f))
        }
        select((preferred ?: runCatching { vault.read("sync-provider.v1") }.getOrNull())=="onedrive")
        dialog.setOnDismissListener {
            password.text.clear();confirm.text.clear()
            fun clearInputs(view:View) {
                if(view is EditText) view.text.clear()
                if(view is ViewGroup) for(i in 0 until view.childCount) clearInputs(view.getChildAt(i))
            }
            clearInputs(s3)
        }
    }
    private fun oneDrivePane(form:LinearLayout,body:LinearLayout,dialog:AlertDialog,connected:Boolean,password:()->String?):(Boolean)->Unit {
        form.addView(label(if(connected) L("已连接 OneDrive · Microsoft 个人账户") else L("尚未登录 OneDrive"),13f))
        form.addView(label(L("资料在本机加密后上传，仅访问 PocketSSH 应用目录。"),12f,secondary))
        val progress=label("",12f,secondary)
        form.addView(progress)
        form.addView(button(if(connected) L("切换账号") else L("登录 OneDrive")) {
            if(syncBusy) return@button
            try {
                val url=oneDrive.begin()
                startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW,android.net.Uri.parse(url)).addCategory(android.content.Intent.CATEGORY_BROWSABLE))
                dialog.dismiss()
            } catch(_:Exception) {progress.text=L("无法打开系统浏览器，请检查浏览器与安全存储")}
        })
        if(connected) form.addView(button(L("断开 OneDrive")) {
            if(!syncBusy) try {oneDrive.disconnect();dialog.dismiss();notice(L("已断开，本机与云端资料保留"))} catch(_:Exception) {progress.text=L("断开失败")}
        })
        fun run(test:Boolean,rebuild:Boolean=false) {
            if(syncBusy) {progress.text=L("同步正在进行，请稍后重试");return}
            val secret=password() ?: return
            syncBusy=true;setFormEnabled(body,false);dialog.setCancelable(false)
            for(which in listOf(AlertDialog.BUTTON_NEGATIVE,AlertDialog.BUTTON_NEUTRAL,AlertDialog.BUTTON_POSITIVE)) dialog.getButton(which).isEnabled=false
            val action=request(if(test) "onedrive_test" else if(rebuild) "onedrive_rebuild" else "onedrive_sync")
                .put("password",secret).put("confirmed",rebuild).put("hosts",JSONArray(hosts.toString()))
            progress.text=if(test) L("验证应用目录…") else L("读取、解密并合并资料…")
            workers.execute {
                val result=try {oneDrive.sync(action)} catch(e:Exception) {JSONObject().put("failure",e.message ?: L("OneDrive 同步失败"))}
                runOnUiThread {
                    if(!destroyed) {
                        try {
                            if(result.has("failure")) {
                                progress.text=Localization.message(result.optString("failure"))
                                if(!test && !rebuild && result.optString("failure") in listOf("加密密码错误或资料已损坏","加密格式无效","不支持的加密格式","云端资料格式无效","不支持的资料版本","远端版本摘要不匹配","同步空间索引损坏，普通同步已停止","同步空间索引无效")) {
                                    AlertDialog.Builder(this).setTitle(L("OneDrive 同步资料不兼容"))
                                        .setMessage(L("用本机资料覆盖云端加密文件？仅存在于云端的资料不会合并，当前云端文件会被替换。其他设备需使用新版客户端和相同密码。"))
                                        .setNegativeButton(L("取消"),null).setPositiveButton(L("用本机资料重建")) { _,_->run(false,true) }.show()
                                }
                            } else if(!test) {
                                check(vaultReady);oneDrive.saveSuccess(result,secret);vault.write("sync-password.v1",secret);hosts=result.getJSONArray("hosts");renderHosts()
                                progress.text=L("加密同步完成，已启用自动同步。");Toast.makeText(this,L("同步成功"),Toast.LENGTH_SHORT).show()
                            } else progress.text=L("连接成功；上传权限将在完整同步时验证。")
                        } catch(_:Exception) {progress.text=L("本机保存失败，请重试")}
                        syncBusy=false;setFormEnabled(body,true);dialog.setCancelable(true)
                        for(which in listOf(AlertDialog.BUTTON_NEGATIVE,AlertDialog.BUTTON_NEUTRAL,AlertDialog.BUTTON_POSITIVE)) dialog.getButton(which).isEnabled=true
                        if(exitRequested) {exitRequested=false;finish()}
                    }
                }
            }
        }
        return { test -> run(test) }
    }
    override fun onNewIntent(intent:android.content.Intent) {
        super.onNewIntent(intent);setIntent(intent)
        if(intent.data?.scheme=="msauth") handleOneDriveCallback(intent.data.toString())
    }
    private fun handleOneDriveCallback(callback:String) {
        if(!vaultReady) {notice(L("安全存储读取失败，请恢复后重新登录"));return}
        if(syncBusy) {notice(L("同步正在进行，请结束后重新登录"));return}
        syncBusy=true
        // Clear the Activity's retained intent: authorization codes must not be replayed.
        intent.data=null
        notice(L("正在完成 OneDrive 登录…"))
        workers.execute {
            val error=try {oneDrive.complete(callback);null} catch(e:Exception) {e.message ?: L("登录失败")}
            runOnUiThread {
                syncBusy=false
                if(!destroyed) {
                    notice(error ?: L("OneDrive 登录成功，请手动同步以启用此账号的自动同步。"))
                    if(exitRequested) {exitRequested=false;finish()} else syncDialog("onedrive")
                }
            }
        }
    }
    private fun s3SyncPane(form:LinearLayout,body:LinearLayout,dialog:AlertDialog,password:()->String?):((Boolean)->Unit)? {
        val config=try { JSONObject(vault.read("s3.v1") ?: "{}") } catch(_:Exception) {
            form.addView(label(L("无法读取 S3 安全配置")));return null
        }
        val endpoint=syncField(form,L("服务地址"),config.optString("endpoint"))
        endpoint.hint=L("包含 Bucket 的 HTTPS 地址")
        val region=syncField(form,"Region",config.optString("region"))
        val prefix=syncField(form,L("目录前缀"),config.optString("prefix","PocketSSH"))
        val access=syncField(form,"Access Key",config.optString("accessKey"))
        val secret=syncField(form,"Secret Key",config.optString("secretKey"),true)
        val advanced=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
        form.addView(button(L("高级设置　⌄")) {
            advanced.visibility=if(advanced.visibility==View.VISIBLE) View.GONE else View.VISIBLE
        })
        form.addView(advanced)
        val bucket=syncField(advanced,"Bucket",config.optString("bucket"))
        advanced.visibility=if(bucket.text.isEmpty()) View.GONE else View.VISIBLE
        val savedAuto=try { JSONObject(vault.read("autosync.v1") ?: "{}") } catch(_:Exception) { JSONObject() }
        advanced.addView(button(L("使用 Cloudflare R2")) {
            region.setText("auto")
            notice(L("R2 地址：https://<账户 ID>.r2.cloudflarestorage.com/<桶名>。使用仅限该私有桶的对象读写密钥。"))
        })
        val progress=TextView(this);form.addView(progress)
        fun run(test:Boolean) {
            if(syncBusy) { progress.text=L("同步正在进行，请稍后重试");return }
            val globalPassword=password() ?: return
            val settings=JSONObject().put("endpoint",endpoint.text.toString().trim()).put("region",region.text.toString().trim()).put("accessKey",access.text.toString().trim()).put("secretKey",secret.text.toString()).put("prefix",prefix.text.toString().trim()).put("bucket",bucket.text.toString().trim())
            val action=request(if(test) "s3_test" else "sync").put("config",settings).put("password",globalPassword).put("hosts",JSONArray(hosts.toString()))
            if(savedAuto.optJSONObject("config")?.toString()==settings.toString()) savedAuto.optJSONArray("baseline")?.let { action.put("baseline",it) }
            for(which in listOf(AlertDialog.BUTTON_NEGATIVE,AlertDialog.BUTTON_NEUTRAL,AlertDialog.BUTTON_POSITIVE)) dialog.getButton(which).isEnabled=false
            setFormEnabled(body,false)
            dialog.setCancelable(false);progress.text=if(test) L("验证存储连接…") else L("读取、解密并合并资料…")
            syncBusy=true
            workers.execute {
                val result=try { core(action) } catch(e:Exception) { JSONObject().put("failure",e.message ?: L("同步失败")) }
                runOnUiThread {
                    if(!destroyed) {
                        try {
                            if(result.has("failure")) progress.text=Localization.message(result.optString("failure")) else {
                                if(!test) { saveHosts(result.getJSONArray("hosts"),true);renderHosts() }
                                vault.write("s3.v1",settings.toString())
                                if(!test) {
                                    vault.write("autosync.v1",JSONObject().put("config",settings).put("password",action.getString("password")).put("baseline",result.getJSONArray("hosts")).toString())
                                    vault.write("sync-provider.v1","s3")
                                    vault.write("sync-password.v1",globalPassword)
                                }
                                progress.text=if(test) L("连接成功，上传权限将在同步时验证") else L("加密同步完成，本机资料已保存")
                                if(!test) Toast.makeText(this,L("同步成功"),Toast.LENGTH_SHORT).show()
                            }
                        } catch(_:Exception) { progress.text=L("保存安全存储失败，已有资料保留，可重试") }
                        for(which in listOf(AlertDialog.BUTTON_NEGATIVE,AlertDialog.BUTTON_NEUTRAL,AlertDialog.BUTTON_POSITIVE)) dialog.getButton(which).isEnabled=true
                        setFormEnabled(body,true)
                        dialog.setCancelable(true)
                        syncBusy=false
                        if(exitRequested) { exitRequested=false;finish() }
                    }
                }
            }
        }
        return ::run
    }
    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode:Int,resultCode:Int,data:android.content.Intent?) {
        super.onActivityResult(requestCode,resultCode,data)
        if(zmodem.result(requestCode,resultCode,data)) return
        if(requestCode!=41 || resultCode!=RESULT_OK) return
        val target=keyImportTarget ?: return
        val uri=data?.data ?: return
        try {
            val bytes=contentResolver.openInputStream(uri)?.use { stream ->
                val output=java.io.ByteArrayOutputStream();val buffer=ByteArray(8192)
                while(true) { val count=stream.read(buffer);if(count<0) break
                    check(output.size()+count<=1024*1024) { L("请选择小于 1 MiB 的文本私钥") };output.write(buffer,0,count)
                };output.toByteArray()
            } ?: error(L("无法读取私钥文件"))
            target.setText(Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(bytes)).toString())
            bytes.fill(0)
        } catch(_:Exception) { notice(L("无法导入私钥，请选择小于 1 MiB 的 UTF-8 文本文件")) }
        finally { keyImportTarget=null }
    }
    override fun onConfigurationChanged(config:android.content.res.Configuration) {
        super.onConfigurationChanged(config)
        hostPane.layoutParams=LinearLayout.LayoutParams(if(wide) dp(280) else -1,-1)
        val current=selected
        if(current!=null) showSession(current) else showHosts()
    }
    // Android 13+ uses the dispatcher above; this override serves Android 8–12.
    @android.annotation.SuppressLint("GestureBackNavigation")
    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onBackPressed() { navigateBack() }
    private fun navigateBack() {
        if(selected!=null && !wide) showHosts()
        else if(sessions.any { !it.closed }) AlertDialog.Builder(this).setTitle(L("退出 PocketSSH？"))
            .setMessage(L("退出将断开所有 SSH 会话。")).setNegativeButton(L("取消"),null)
            .setPositiveButton(L("退出")) { _,_-> finish() }.show()
        else finish()
    }
    override fun finish() {
        if(exitReady || !vaultReady || destroyed) { super.finish();return }
        if(syncBusy) { exitRequested=true;showQuitProgress();return }
        automaticSync(true)
    }
    private fun automaticSync(onExit:Boolean) {
        if(!vaultReady || destroyed) { if(onExit) { exitReady=true;finish() };return }
        if(syncBusy) { if(onExit) exitRequested=true;return }
        val isOneDrive=try {
            if(vault.read("sync-provider.v1")=="none") {if(onExit) {exitReady=true;finish()};return}
            vault.read("sync-provider.v1")=="onedrive"
        } catch(_:Exception) {automaticFailure(L("同步存储读取失败"),onExit);return}
        val saved=try { if(isOneDrive) oneDrive.automaticConfig() else vault.read("autosync.v1")?.let { JSONObject(it) } } catch(_:Exception) {
            automaticFailure(L("自动同步配置读取失败，原资料已保留"),onExit);return
        }
        if(saved==null) { if(onExit) { exitReady=true;finish() };return }
        val action=try { request(if(isOneDrive) "onedrive_sync" else "sync").also {if(!isOneDrive) it.put("config",saved.getJSONObject("config"))}.put("password",saved.getString("password"))
            .put("hosts",JSONArray(hosts.toString())).also { saved.optJSONArray("baseline")?.let { baseline -> it.put("baseline",baseline) } } }
            catch(_:Exception) { automaticFailure(L("自动同步配置无效，原资料已保留"),onExit);return }
        syncBusy=true
        if(onExit) showQuitProgress() else notice(L("启动自动同步中…"))
        workers.execute {
            val result=try { if(isOneDrive) oneDrive.sync(action,true) else core(action) } catch(e:Exception) { JSONObject().put("failure",e.message ?: L("自动同步失败")) }
            runOnUiThread {
                if(!destroyed) {
                    var failure:String?=null
                    try {
                        if(result.has("failure")) failure=result.optString("failure")
                        else {
                            if(isOneDrive) {check(vaultReady);oneDrive.saveSuccess(result,saved.getString("password"));hosts=result.getJSONArray("hosts")}
                            else {saveHosts(result.getJSONArray("hosts"),true);vault.write("autosync.v1",saved.put("baseline",result.getJSONArray("hosts")).toString())}
                            renderHosts();Toast.makeText(this,L("同步成功"),Toast.LENGTH_SHORT).show() }
                    } catch(_:Exception) { failure=L("本机资料保存失败，原资料已保留") }
                    syncBusy=false
                    if(onExit) hideQuitProgress()
                    if(onExit && failure!=null) {
                        AlertDialog.Builder(this).setTitle(L("退出同步失败")).setMessage(Localization.message(failure ?: ""))
                            .setNegativeButton(L("取消退出"),null).setPositiveButton(L("仍然退出")) { _,_->exitReady=true;finish() }.show()
                    } else if(onExit) { exitReady=true;finish() }
                    else { if(failure!=null) notice(L("启动同步失败：")+Localization.message(failure));if(exitRequested) { exitRequested=false;finish() } }
                }
            }
        }
    }
    private fun automaticFailure(message:String,onExit:Boolean) {
        if(onExit) hideQuitProgress()
        if(onExit) AlertDialog.Builder(this).setTitle(L("退出同步失败")).setMessage(Localization.message(message))
            .setNegativeButton(L("取消退出"),null).setPositiveButton(L("仍然退出")) { _,_->exitReady=true;finish() }.show()
        else notice(message)
    }
    override fun onDestroy() {
        hideQuitProgress()
        zmodem.destroy()
        destroyed=true;handler.removeCallbacksAndMessages(null)
        for(session in sessions) try { core(request("close",session.handle)) } catch(_:Exception) {}
        polling.shutdownNow();workers.shutdownNow();super.onDestroy()
    }
}
