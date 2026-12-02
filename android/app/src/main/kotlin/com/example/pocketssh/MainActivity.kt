package com.example.pocketssh

import android.app.Activity
import android.app.AlertDialog
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.widget.*
import android.view.ViewGroup
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors

class MainActivity : Activity() {
    companion object { init { System.loadLibrary("pocketssh_core") } }
    private external fun coreCall(request:String):String
    private fun core(request:JSONObject):JSONObject {
        val result = JSONObject(coreCall(request.toString()))
        check(result.optBoolean("ok")) { result.optString("error","核心操作失败") }
        return result.optJSONObject("data") ?: JSONObject()
    }
    private fun request(op:String,id:Long=0) = JSONObject().put("op",op).put("id",id)
    private lateinit var vault:Vault
    private var hosts = JSONArray()
    private var trusted = JSONObject()
    private lateinit var root:LinearLayout
    private lateinit var content:LinearLayout
    private lateinit var tabsRow:LinearLayout
    private lateinit var status:TextView
    private lateinit var terminal:TerminalView
    private val handler = Handler(Looper.getMainLooper())
    private val workers = Executors.newFixedThreadPool(2)
    private val polling = Executors.newSingleThreadExecutor()
    private var destroyed = false
    private var vaultReady = true
    private var pollRunning = false
    private var selected:Session? = null
    private val sessions = mutableListOf<Session>()
    private data class Session(val host:JSONObject,val handle:Long,var revision:Long=0,var frame:JSONObject=JSONObject(),var trustShown:Boolean=false,var closed:Boolean=false)
    override fun onCreate(savedInstanceState:Bundle?) {
        super.onCreate(savedInstanceState)
        window.setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        vault = Vault(this)
        try { hosts = JSONArray(vault.read("hosts.v1") ?: "[]");trusted = JSONObject(vault.read("trust.v1") ?: "{}") }
        catch (_:Exception) { vaultReady = false;notice("安全存储读取失败，禁止覆盖已有资料；仍可取消保存后临时连接。") }
        root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(12,24,12,8) }
        val toolbar = LinearLayout(this)
        toolbar.addView(button("主机") { showHosts() });toolbar.addView(button("快速连接") { connectDialog(null,null) });toolbar.addView(button("S3 同步") { syncDialog() })
        root.addView(toolbar)
        tabsRow = LinearLayout(this);root.addView(HorizontalScrollView(this).apply { addView(tabsRow) })
        content = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL };root.addView(content,LinearLayout.LayoutParams(-1,0,1f))
        root.setOnApplyWindowInsetsListener { view,insets ->
            if(android.os.Build.VERSION.SDK_INT>=30) {
                val bars=insets.getInsets(android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.ime())
                view.setPadding(bars.left+12,bars.top+8,bars.right+12,bars.bottom+8)
            } else { @Suppress("DEPRECATION") view.setPadding(insets.systemWindowInsetLeft+12,insets.systemWindowInsetTop+8,insets.systemWindowInsetRight+12,insets.systemWindowInsetBottom+8) }
            insets
        }
        setContentView(root);root.requestApplyInsets();showHosts();handler.post(poller)
    }
    private fun notice(text:String) { if(!destroyed) Toast.makeText(this,text,Toast.LENGTH_LONG).show() }
    private fun button(label:String,action:()->Unit) = Button(this).apply { text = label;setOnClickListener { action() } }
    private fun field(parent:LinearLayout,label:String,value:String="",secret:Boolean=false,multi:Boolean=false):EditText {
        val edit = EditText(this).apply {
            hint = label;setText(value)
            inputType = if(secret) InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD else InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            if(multi) { inputType = inputType or InputType.TYPE_TEXT_FLAG_MULTI_LINE; minLines=3;maxLines=5 }
            isSingleLine = !multi
        };parent.addView(edit);return edit
    }
    private fun form():Pair<LinearLayout,ScrollView> {
        val layout = LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;setPadding(24,12,24,12) }
        return layout to ScrollView(this).apply { addView(layout) }
    }
    private fun saveHosts(next:JSONArray) { check(vaultReady) { "安全存储尚未成功读取，禁止覆盖已有资料" };vault.write("hosts.v1",next.toString());hosts=next }
    private fun showHosts() {
        selected=null;content.removeAllViews()
        val list = LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
        val search = EditText(this).apply { hint="搜索主机" };content.addView(search)
        fun render(query:String) {
            list.removeAllViews()
            for(i in 0 until hosts.length()) {
                val host=hosts.getJSONObject(i)
                if(query.isNotBlank() && !host.toString().contains(query,true)) continue
                list.addView(button("${host.optString("group","未分组")} · ${host.optString("name")}\n${host.optString("user")}@${host.optString("address")}") { connectDialog(host,i) })
            }
            if(hosts.length()==0) list.addView(TextView(this).apply { text="还没有主机，通过快速连接开始。" })
        }
        search.addTextChangedListener(object:android.text.TextWatcher {
            override fun beforeTextChanged(s:CharSequence?,start:Int,count:Int,after:Int) {}
            override fun onTextChanged(s:CharSequence?,start:Int,before:Int,count:Int) { render(s?.toString() ?: "") }
            override fun afterTextChanged(s:android.text.Editable?) {}
        })
        content.addView(ScrollView(this).apply { addView(list) });render("")
    }
    private fun connectDialog(existing:JSONObject?,index:Int?) {
        val (form,scroll)=form();val credential=existing?.optJSONObject("credential")
        val name=field(form,"名称",existing?.optString("name") ?: "")
        val address=field(form,"主机地址",existing?.optString("address") ?: "")
        val user=field(form,"用户名",existing?.optString("user") ?: "")
        val port=field(form,"端口",(existing?.optInt("port",22) ?: 22).toString()).apply { inputType=InputType.TYPE_CLASS_NUMBER }
        val group=field(form,"分组",existing?.optString("group","未分组") ?: "未分组")
        val keyMode=CheckBox(this).apply { text="使用 SSH 私钥";isChecked=!credential?.optString("pem").isNullOrEmpty() };form.addView(keyMode)
        val password=field(form,"SSH 密码",credential?.optString("password") ?: "",true)
        val pem=field(form,"私钥内容（粘贴）",credential?.optString("pem") ?: "",false,true)
        val passphrase=field(form,"私钥口令（可留空）",credential?.optString("passphrase") ?: "",true)
        fun authMode() { password.visibility=if(keyMode.isChecked) android.view.View.GONE else android.view.View.VISIBLE;pem.visibility=if(keyMode.isChecked) android.view.View.VISIBLE else android.view.View.GONE;passphrase.visibility=pem.visibility }
        keyMode.setOnCheckedChangeListener { _,_->authMode() };authMode()
        val save=CheckBox(this).apply { text="保存主机";isChecked=true };form.addView(save)
        val remember=CheckBox(this).apply { text="在系统安全存储中记住凭据";isChecked=credential!=null };form.addView(remember)
        val dialog=AlertDialog.Builder(this).setTitle("SSH 连接").setView(scroll).setNegativeButton("取消",null).setPositiveButton("连接",null).create()
        dialog.setOnDismissListener { password.text.clear();pem.text.clear();passphrase.text.clear() }
        dialog.setOnShowListener { dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            val number=port.text.toString().toIntOrNull()
            if(address.text.isBlank()||user.text.isBlank()||number==null||number !in 1..65535||(keyMode.isChecked&&pem.text.isBlank())) { notice("请输入主机、用户名、有效端口及认证资料");return@setOnClickListener }
            val host=JSONObject().put("name",name.text.toString().ifBlank { address.text.toString().trim() }).put("address",address.text.toString().trim()).put("user",user.text.toString().trim()).put("port",number).put("group",group.text.toString())
            val secret=JSONObject().put("password",if(keyMode.isChecked) "" else password.text.toString()).put("pem",if(keyMode.isChecked) pem.text.toString() else "").put("passphrase",if(keyMode.isChecked) passphrase.text.toString() else "")
            try {
                if(save.isChecked) {
                    val saved=JSONObject(host.toString());if(remember.isChecked) saved.put("credential",secret)
                    val next=JSONArray(hosts.toString());if(index!=null&&index<next.length()) next.put(index,saved) else next.put(saved);saveHosts(next)
                }
                val connection=JSONObject(host.toString());for(key in listOf("password","pem","passphrase")) connection.put(key,secret.optString(key))
                connection.put("trusted",trusted.optString("${host.optString("address")}:${host.optInt("port")}"))
                val response=core(request("connect").put("connection",connection))
                val session=Session(host,response.getLong("id"));sessions.add(session);rebuildTabs();showSession(session);dialog.dismiss()
            } catch(e:Exception) { notice(e.message ?: "连接失败") }
        }};dialog.show()
    }
    private fun rebuildTabs() {
        tabsRow.removeAllViews();for(session in sessions) {
            tabsRow.addView(button(session.host.optString("name")) { showSession(session) })
            tabsRow.addView(button("×") { AlertDialog.Builder(this).setTitle("关闭会话？").setMessage("连接将断开，远端任务可能中断。").setNegativeButton("取消",null).setPositiveButton("关闭") { _,_->
                core(request("close",session.handle));session.closed=true;sessions.remove(session);rebuildTabs();if(selected===session) showHosts()
            }.show() })
        }
    }
    private fun showSession(session:Session) {
        selected=session;content.removeAllViews()
        status=TextView(this).apply { text=session.frame.optString("status","连接中") };content.addView(status)
        terminal=TerminalView(this).apply {
            snapshot=session.frame
            input={ text,key,paste-> try { core(request("input",session.handle).put("text",text).put("key",key).put("paste",paste)) } catch(e:Exception) { notice(e.message ?: "输入失败") } }
            scroll={ lines->try { core(request("scroll",session.handle).put("lines",lines)) } catch(_:Exception) {} }
            resize={ rows,cols->if(!session.closed) { try { core(request("resize",session.handle).put("rows",rows).put("cols",cols)) } catch (_:Exception) {} } }
        }
        content.addView(terminal,LinearLayout.LayoutParams(-1,0,1f))
        val controls=LinearLayout(this)
        for((label,text) in listOf("Esc" to "\u001b","Tab" to "\t","Ctrl-C" to "\u0003","Ctrl-D" to "\u0004")) controls.addView(button(label) { terminal.input(text,false,false) })
        for((label,key) in listOf("↑" to "up","↓" to "down","←" to "left","→" to "right")) controls.addView(button(label) { terminal.input(key,true,false) })
        controls.addView(button("断开") { core(request("close",session.handle));session.closed=true;status.text="已断开" })
        controls.addView(button("重连") { core(request("close",session.handle));session.closed=true
            val index=(0 until hosts.length()).firstOrNull { val host=hosts.getJSONObject(it);listOf("name","address","user","port","group").all { field -> host.opt(field)==session.host.opt(field) } }
            connectDialog(if(index==null) session.host else hosts.getJSONObject(index),index) })
        content.addView(HorizontalScrollView(this).apply { addView(controls) })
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
                            session.frame=frame;session.revision=frame.optLong("revision")
                            if(selected===session) { terminal.snapshot=frame;status.text=frame.optString("status") }
                            if(frame.optBoolean("needsTrust")&&!session.trustShown) { session.trustShown=true;verify(session,frame.optString("fingerprint")) }
                        };pollRunning=false
                    }
                }
            }
            handler.postDelayed(this,80)
        }
    }
    private fun verify(session:Session,fingerprint:String) {
        AlertDialog.Builder(this).setTitle("验证主机指纹").setMessage("${session.host.optString("address")}:${session.host.optInt("port")}\n$fingerprint\n请通过可信渠道核对。保存后如指纹变化将阻止连接。")
            .setCancelable(false).setNegativeButton("拒绝") { _,_->try { core(request("trust",session.handle).put("accept",false)) } catch(_:Exception) {} }
            .setPositiveButton("信任并继续") { _,_->
                try {
                    val next=JSONObject(trusted.toString()).put("${session.host.optString("address")}:${session.host.optInt("port")}",fingerprint)
                    vault.write("trust.v1",next.toString());trusted=next
                    core(request("trust",session.handle).put("accept",true))
                } catch(_:Exception) { try { core(request("trust",session.handle).put("accept",false)) } catch(_:Exception) {};notice("无法保存指纹，已拒绝本次连接") }
            }.show()
    }
    private fun syncDialog() {
        val (form,scroll)=form()
        val config=try { JSONObject(vault.read("s3.v1") ?: "{}") } catch(_:Exception) { notice("无法读取 S3 安全配置");return }
        form.addView(TextView(this).apply { text="S3 兼容存储（含七牛）。填写含 Bucket 的 HTTPS S3 API 地址，不能使用 CDN 下载域名。" })
        val endpoint=field(form,"完整 Endpoint",config.optString("endpoint"));val region=field(form,"Region",config.optString("region"))
        val access=field(form,"Access Key",config.optString("accessKey"));val secret=field(form,"Secret Key",config.optString("secretKey"),true)
        val prefix=field(form,"目录前缀",config.optString("prefix","PocketSSH"));val bucket=field(form,"高级：Bucket（无法识别地址时填写）",config.optString("bucket"))
        val password=field(form,"你设置的加密密码（至少 12 个字符）",secret=true);val confirm=field(form,"再次输入加密密码",secret=true)
        val credentials=CheckBox(this).apply { text="上传已保存的 SSH 密码、私钥和口令" };form.addView(credentials)
        form.addView(TextView(this).apply { text="密码不保存，丢失无法恢复。关闭凭据上传不清除历史版本。当前不提供删除传播与密码更换。" })
        val progress=TextView(this);form.addView(progress)
        val dialog=AlertDialog.Builder(this).setTitle("S3 加密同步").setView(scroll).setNegativeButton("关闭",null).setNeutralButton("测试连接",null).setPositiveButton("立即同步",null).create()
        dialog.setOnDismissListener { password.text.clear();confirm.text.clear();secret.text.clear() }
        fun run(test:Boolean) {
            if(!test&&(password.text.length<12||password.text.toString()!=confirm.text.toString())) { progress.text="加密密码至少 12 个字符，且两次一致";return }
            val settings=JSONObject().put("endpoint",endpoint.text.toString().trim()).put("region",region.text.toString().trim()).put("accessKey",access.text.toString().trim()).put("secretKey",secret.text.toString()).put("prefix",prefix.text.toString().trim()).put("bucket",bucket.text.toString().trim())
            val action=request(if(test) "s3_test" else "sync").put("config",settings).put("password",password.text.toString()).put("hosts",JSONArray(hosts.toString())).put("credentials",credentials.isChecked)
            for(which in listOf(AlertDialog.BUTTON_NEGATIVE,AlertDialog.BUTTON_NEUTRAL,AlertDialog.BUTTON_POSITIVE)) dialog.getButton(which).isEnabled=false
            for(i in 0 until form.childCount) form.getChildAt(i).isEnabled=false
            dialog.setCancelable(false);progress.text=if(test) "验证列举权限…" else "读取、解密并合并版本…"
            workers.execute {
                val result=try { core(action) } catch(e:Exception) { JSONObject().put("failure",e.message ?: "同步失败") }
                runOnUiThread {
                    if(!destroyed) {
                        try {
                            if(result.has("failure")) progress.text=result.optString("failure") else {
                                if(!test) saveHosts(result.getJSONArray("hosts"))
                                vault.write("s3.v1",settings.toString())
                                progress.text=if(test) "列举成功，上传权限将在同步时验证" else "加密同步完成，本机资料已保存"
                            }
                        } catch(_:Exception) { progress.text="保存安全存储失败，已有资料保留，可重试" }
                        for(which in listOf(AlertDialog.BUTTON_NEGATIVE,AlertDialog.BUTTON_NEUTRAL,AlertDialog.BUTTON_POSITIVE)) dialog.getButton(which).isEnabled=true
                        for(i in 0 until form.childCount) form.getChildAt(i).isEnabled=true
                        dialog.setCancelable(true)
                    }
                }
            }
        }
        dialog.setOnShowListener { dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setOnClickListener { run(true) };dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener { run(false) } };dialog.show()
    }
    override fun onDestroy() {
        destroyed=true;handler.removeCallbacksAndMessages(null)
        for(session in sessions) try { core(request("close",session.handle)) } catch(_:Exception) {}
        polling.shutdownNow();workers.shutdownNow();super.onDestroy()
    }
}
