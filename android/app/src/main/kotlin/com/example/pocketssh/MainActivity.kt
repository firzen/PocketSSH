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
    companion object {
        init { System.loadLibrary("pocketssh_core") }
        @JvmStatic private external fun coreCall(request: String): String
        internal fun invokeCore(request: JSONObject): JSONObject {
            val result = JSONObject(coreCall(request.toString()))
            check(result.optBoolean("ok")) { result.optString("error", L("核心操作失败")) }
            return result.optJSONObject("data") ?: JSONObject()
        }
    }

    private fun core(request: JSONObject) = invokeCore(request)
    private fun request(op:String,id:Long=0) = JSONObject().put("op",op).put("id",id)
    private lateinit var oneDrive:OneDrive
    private lateinit var authenticators:AuthenticatorWorkspace
    private lateinit var postgres:PostgresWorkspace
    private lateinit var zmodem:ZmodemTransfers
    private lateinit var vault:Vault
    private var appLock: AppLock? = null
    private var locked = true
    private var workspaceStarted = false
    private var curtain: android.app.Dialog? = null
    private var securityPrompt: AlertDialog? = null
    private var pendingResult: (() -> Unit)? = null
    private var hosts = JSONArray()
    private var trusted = JSONObject()
    private lateinit var root:LinearLayout
    private lateinit var content:LinearLayout
    private lateinit var tabsRow:LinearLayout
    private lateinit var hostPane:LinearLayout
    private lateinit var hostNavigation:LinearLayout
    private lateinit var sessionNavigation:LinearLayout
    private val collapsedGroups = mutableSetOf<String>()
    private var hostQuery = ""
    private val wide get() = resources.configuration.screenWidthDp >= 600
    private var layoutWide=false
    private val preferences by lazy { getSharedPreferences("appearance",MODE_PRIVATE) }
    private val light get() = preferences.getString("appearance","dark") == "light"
    private val primary get() = if(light) Color.rgb(32,35,38) else Color.rgb(230,230,230)
    private val interfaceScale get() = preferences.getFloat("interfaceScale",1f)
    internal val chromeBackground get() = if(light) Color.rgb(243,243,247) else Color.rgb(18,25,32)
    private val sidebar get() = if(light) Color.rgb(248,248,251) else Color.rgb(28,37,46)
    internal val panel get() = if(light) Color.WHITE else Color.rgb(34,46,54)
    internal val mint get() = if(light) Color.rgb(77,125,45) else Color.rgb(120,217,184)
    internal val secondary get() = if(light) Color.rgb(104,107,124) else Color.rgb(138,150,166)
    private fun dp(value:Int) = (value * resources.displayMetrics.density).toInt()
    internal fun surface(color:Int,radius:Int=8) = GradientDrawable().apply { setColor(color);cornerRadius=dp(radius).toFloat();setStroke(dp(1),if(light) Color.rgb(228,229,234) else 0x19FFFFFF) }
    internal fun label(value:String,size:Float=14f,color:Int=primary) = TextView(this).apply { text=value;setTag(R.id.preference_base_size,size);textSize=size*interfaceScale;setTextColor(color);setPadding(dp(12),dp(10),dp(12),dp(10)) }
    private fun line(parent:LinearLayout) { parent.addView(View(this).apply { setBackgroundColor(if(light) Color.rgb(228,229,234) else 0x19FFFFFF) },LinearLayout.LayoutParams(-1,dp(1))) }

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
    private var keyImportTarget:EditText? = null
    private val sessions = mutableListOf<Session>()
    private data class Session(val host:JSONObject,val handle:Long,var revision:Long=0,var frame:JSONObject=JSONObject(),var trustShown:Boolean=false,var closed:Boolean=false,var fontSizeSp:Float?=null)
    override fun onCreate(savedInstanceState:Bundle?) {
        setTheme(if(light) R.style.PocketSSHLightTheme else R.style.PocketSSHTheme)
        super.onCreate(savedInstanceState)
        Localization.language=preferences.getString("language","system") ?: "system"
        val savedFont=preferences.getString("terminalFont",null)
        val migrateDefault=!preferences.getBoolean("sourceCodeProDefaultApplied",false) && savedFont==TerminalFonts.NOTO_CJK_MONO
        if(savedFont in listOf(null,"monospace","serif-monospace") || migrateDefault) {
            preferences.edit().putString("terminalFont",TerminalFonts.DEFAULT).apply()
        }
        preferences.edit().putBoolean("sourceCodeProDefaultApplied",true).apply()
        if(android.os.Build.VERSION.SDK_INT>=33) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT) { navigateBack() }
        }
        window.setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        vault = Vault(this)
        images=NoteImages(java.io.File(filesDir,"attachments"))
        syncer=WorkspaceSync(vault::read,images,::core)
        oneDrive = OneDrive(vault,syncer) { core(it) }
        // WebView requests images off the UI thread, only on first display.
        images.fetch={ id ->
            when(vault.read("sync-provider.v1")) {
                "onedrive" -> oneDrive.attachment(id)
                "s3" -> {
                    val config=JSONObject(requireNotNull(vault.read("autosync.v1"))).getJSONObject("config")
                    decode(core(request("s3_attachment").put("workspaceVersion",4).put("config",config)
                        .put("attachment",id)).getString("ciphertext"))
                }
                else -> error(L("附件缺失或损坏"))
            }
        }
        postgres = PostgresWorkspace(this,vault,syncer,::core,{ hosts },{ trusted },
            { if (light) R.style.PocketSSHLightTheme else R.style.PocketSSHTheme }, { refreshWorkspaceRows();changed() }) { vaultReady && !syncBusy }
        authenticators = AuthenticatorWorkspace(this,vault,syncer,::core,{ refreshWorkspaceRows();changed() },{ available() })
        zmodem = ZmodemTransfers(this,{core(it)},{notice(it)})
        appLock = runCatching { AppLock(vault) }.getOrNull()
        locked = appLock?.enabled != false
        updateRecentsPrivacy()
        if (!locked) startWorkspace()
    }

    private fun updateRecentsPrivacy() {
        val protect = appLock?.enabled != false
        if (android.os.Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(!protect)
    }

    private fun startWorkspace() {
        workspaceStarted = true
        try { readWorkspace();hosts = JSONArray(vault.read("hosts.v1") ?: "[]");trusted = JSONObject(vault.read("trust.v1") ?: "{}") }
        catch (_:Exception) { vaultReady = false;notice(L("安全存储读取失败，禁止覆盖已有资料；仍可取消保存后临时连接。")) }
        buildWorkspace()
        handler.post(poller)
        if(intent?.data?.scheme=="msauth") handleOneDriveCallback(intent.data.toString()) else automaticSync(false)
    }
    private fun buildWorkspace() {
        setTheme(if(light) R.style.PocketSSHLightTheme else R.style.PocketSSHTheme)
        val resumeTab=::hostPane.isInitialized && hostPane.visibility!=View.VISIBLE
        window.statusBarColor=chromeBackground;window.navigationBarColor=chromeBackground
        root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL;setBackgroundColor(chromeBackground) }
        layoutWide=wide
        val workspace=LinearLayout(this)
        hostPane=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;setBackgroundColor(chromeBackground) }
        workspace.addView(hostPane,LinearLayout.LayoutParams(if(wide) dp(248) else -1,-1))
        val sessionPane=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
        tabsRow=LinearLayout(this)
        val tabBar=LinearLayout(this).apply { setBackgroundColor(sidebar) }
        tabBar.addView(HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled=false
            addView(tabsRow)
        },LinearLayout.LayoutParams(0,dp(48),1f))
        tabBar.addView(label("×",21f,secondary).apply {
            gravity=android.view.Gravity.CENTER
            setPadding(0,0,0,0)
            contentDescription=L("关闭当前标签")
            isFocusable=true
            setOnClickListener {
                val page=pages.current ?: return@setOnClickListener
                page.ssh?.let(::closeSession) ?: page.close?.invoke()
            }
        },LinearLayout.LayoutParams(dp(48),dp(48)).apply { marginStart=dp(6) })
        sessionPane.addView(tabBar)
        content=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
        sessionPane.addView(content,LinearLayout.LayoutParams(-1,0,1f))
        workspace.addView(sessionPane,LinearLayout.LayoutParams(0,-1,1f))
        root.addView(workspace,LinearLayout.LayoutParams(-1,0,1f))
        val navigation=LinearLayout(this).apply {
            gravity=android.view.Gravity.CENTER
            // Keep the edge attached to the bar when the IME or split layout hides it.
            val divider=android.graphics.drawable.ColorDrawable(if(light) Color.rgb(220,221,228) else Color.rgb(61,74,83))
            background=android.graphics.drawable.LayerDrawable(arrayOf(
                android.graphics.drawable.ColorDrawable(panel),divider
            )).apply {
                setLayerHeight(1,dp(1))
                setLayerGravity(1,android.view.Gravity.TOP or android.view.Gravity.FILL_HORIZONTAL)
            }
            setPadding(0,dp(3),0,dp(2))
            visibility=if(wide) View.GONE else View.VISIBLE
        }
        fun item(title:String,icon:Int,action:()->Unit):LinearLayout {
            return LinearLayout(this).apply {
                orientation=LinearLayout.VERTICAL;gravity=android.view.Gravity.CENTER;minimumHeight=dp(60)
                contentDescription=title;isFocusable=true;setOnClickListener { action() }
                addView(ImageView(this@MainActivity).apply { setImageResource(icon);setColorFilter(secondary) },LinearLayout.LayoutParams(dp(24),dp(24)))
                addView(label(title,12f,secondary).apply {gravity=android.view.Gravity.CENTER;setPadding(0,dp(4),0,0)},LinearLayout.LayoutParams(-2,-2))
            }
        }
        hostNavigation=item(L("工作区"),R.drawable.ic_hosts) { showHosts() }
        sessionNavigation=item(L("已打开"),R.drawable.ic_terminal) { resumePage() }
        navigation.addView(hostNavigation,LinearLayout.LayoutParams(0,dp(60),1f))
        navigation.addView(sessionNavigation,LinearLayout.LayoutParams(0,dp(60),1f))
        root.addView(navigation)
        root.setOnApplyWindowInsetsListener { view,insets ->
            if(android.os.Build.VERSION.SDK_INT>=30) {
                navigation.visibility=if(wide || insets.isVisible(android.view.WindowInsets.Type.ime())) View.GONE else View.VISIBLE
                val bars=insets.getInsets(android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.ime())
                view.setPadding(bars.left,bars.top,bars.right,bars.bottom)
            } else { @Suppress("DEPRECATION") view.setPadding(insets.systemWindowInsetLeft,insets.systemWindowInsetTop,insets.systemWindowInsetRight,insets.systemWindowInsetBottom) }
            insets
        }
        setContentView(root);applyAppearance();root.requestApplyInsets();if(resumeTab) resumePage() else showHosts()
    }
    private fun notice(text:String) { if(!destroyed) Toast.makeText(this,Localization.message(text),Toast.LENGTH_LONG).show() }
    internal fun button(label:String,action:()->Unit) = Button(this).apply {
        text=label;setTag(R.id.preference_base_size,12f);textSize=12f*interfaceScale;isAllCaps=false;setTextColor(mint);minWidth=0;minimumWidth=0;stateListAnimator=null;elevation=0f
        background=android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf((mint and 0x00FFFFFF) or 0x33000000),surface(panel),null);setPadding(dp(12),dp(6),dp(12),dp(6))
        layoutParams=LinearLayout.LayoutParams(-2,dp(48)).apply { setMargins(dp(3),dp(3),dp(3),dp(3)) }
        setOnClickListener { action() }
    }
    private fun iconButton(title:String,icon:Int,action:()->Unit) = button(title,action).apply {
        setCompoundDrawablesRelativeWithIntrinsicBounds(icon,0,0,0);compoundDrawablePadding=dp(6)
        compoundDrawablesRelative.filterNotNull().forEach { it.mutate().setTint(mint) }
    }
    internal fun setFormEnabled(view:View,enabled:Boolean) {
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
    private fun leavePage() {
        pages.current?.editor?.save()
        if(pendingSync) changed()
        root.findFocus()?.clearFocus()
        (getSystemService(INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager)
            .hideSoftInputFromWindow(root.windowToken,0)
    }
    private fun showHosts() {
        hostPane.visibility=View.VISIBLE
        // Keep the existing ScrollView and search state when returning from a tab.
        refreshWorkspaceRows()
        if(wide) resumePage() else {
            leavePage()
            selected=null
            (content.parent as View).visibility=View.GONE
            updateNavigation()
        }
    }
    private lateinit var workspaceSearch:EditText
    private lateinit var syncer:WorkspaceSync
    private lateinit var images:NoteImages
    private class Page(val id:String, var title:String, val icon:Int, val view:View?=null,
                       val editor:NoteEditor?=null, var ssh:Session?=null, val close:(()->Unit)?=null)
    private val pages=WorkspaceTabs<Page>()
    private val editors get()=pages.items.mapNotNull { it.editor }
    private var imageRecipient:NoteEditor?=null
    private var notes=JSONArray()
    // Replace the validated index together with its records. Folder moves
    // only change metadata and leave the index intact.
    private var noteImageKeys:Map<String,String> = emptyMap()
    private var spareNotePage:NotePage?=null
    private val prepareNotePage=Runnable {
        if(!locked && !isFinishing && !isDestroyed && vaultReady && spareNotePage==null)
            spareNotePage=NotePage(this,light)
    }
    private fun scheduleNotePage() {
        handler.removeCallbacks(prepareNotePage)
        if(spareNotePage==null) handler.postDelayed(prepareNotePage,600)
    }
    private fun clearNotePage() {
        handler.removeCallbacks(prepareNotePage)
        spareNotePage?.destroy()
        spareNotePage=null
    }
    private var groups=setOf<String>()
    private var syncLabel:TextView?=null
    private var syncCaption=""
        set(value) { field=value;syncLabel?.text=value }
    private var pendingSync=false
    private val deferredSync=Runnable {
        if(pages.current?.editor!=null) return@Runnable
        if(editors.any { !it.canSync }) return@Runnable
        if(settingsWindow==null && !syncBusy) automaticSync(false)
        else if(pendingSync && !destroyed) changed()
    }
    private fun changed() {
        pendingSync=true
        handler.removeCallbacks(deferredSync)
        handler.postDelayed(deferredSync,1800)
    }
    private fun readWorkspace() {
        authenticators.validateStored()
        val records=JSONArray(vault.read(NOTES) ?: "[]")
        val folders=JSONArray(vault.read(GROUPS) ?: "[]").strings()
        val keys=imageKeys(records)
        val previous=notes.records().associateBy { it.getString("id") }
        notes=records
        noteImageKeys=keys
        groups=folders
        authenticators.refresh()
        // A cloud merge can replace a document while its tab is in the background.
        for(page in pages.items.toList()) {
            val editor=page.editor ?: continue
            val record=records.records().firstOrNull { it.getString("id")==page.id }
            if(record==null || record.getString("text")!=previous[page.id]?.getString("text")) {
                removePage(requireNotNull(page.view))
                editor.dispose()
            } else {
                page.title=record.getString("title")
                editor.rename(page.title)
            }
        }
        if(editors.isNotEmpty()) rebuildTabs()
        images.prune(keys.keys)
    }
    private fun available():Boolean {
        if(!vaultReady) notice(L("安全存储尚未成功读取，禁止覆盖已有资料"))
        else if(syncBusy) notice(L("同步正在进行，请稍后重试"))
        return vaultReady && !syncBusy
    }
    private fun storeNote(note:JSONObject,remove:Boolean=false) {
        check(vaultReady && !syncBusy)
        val open=pages.items.firstOrNull { it.editor?.id==note.getString("id") }
        if(remove && open!=null) { notice(L("请先关闭这条便签")); return }
        val next=JSONArray(notes.records().filter { it.getString("id")!=note.getString("id") })
        if(!remove) next.put(note)
        val keys=imageKeys(next)
        if(remove) vault.writeAll(syncer.removeItem(NOTES,notes.records().first { it.getString("id")==note.getString("id") },next))
        else vault.write(NOTES,next.toString())
        notes=next
        noteImageKeys=keys
        if(open!=null && open.title!=note.getString("title")) {
            open.title=note.getString("title")
            open.editor?.rename(open.title)
            rebuildTabs()
        }
        if(editors.isEmpty()) images.prune(keys.keys)
        refreshWorkspaceRows()
        changed()
    }
    private fun storeEditedNote(note:JSONObject) {
        val latest=notes.records().first { it.getString("id")==note.getString("id") }
        note.put("group",latest.folder()).put("title",latest.getString("title"))
        storeNote(note)
    }
    private fun openNote(note:JSONObject) {
        val id=note.getString("id")
        pages.items.firstOrNull { it.editor?.id==id }?.let { showPage(it); return }
        if(!available()) return
        lateinit var editor:NoteEditor
        lateinit var view:View
        val page=spareNotePage ?: NotePage(this,light)
        spareNotePage=null
        scheduleNotePage()
        editor=NoteEditor(this,JSONObject(note.toString()),images,page,noteImageKeys,light,::storeEditedNote,
            { imageRecipient=it }) {
            removePage(view)
            editor.dispose()
            if(imageRecipient===editor) imageRecipient=null
            if(editors.isEmpty()) {
                images.prune(noteImageKeys.keys)
                if(pendingSync) changed()
            }
        }
        view=editor.createPage()
        showPage(Page(id,note.getString("title"),R.drawable.ic_note,view,editor,close=editor::finish))
    }
    private fun noteDetails(group:String,existing:JSONObject?=null) {
        if(!available()) return
        val form=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;setPadding(dp(20),dp(8),dp(20),0) }
        val name=EditText(this).apply { hint=L("名称");isSingleLine=true;setText(existing?.optString("title").orEmpty()) }
        val folder=EditText(this).apply { hint=L("分组");isSingleLine=true;setText(group.takeUnless { it=="未分组" }.orEmpty()) }
        form.addView(name);form.addView(folder)
        val dialog=AlertDialog.Builder(this).setTitle(L("Markdown 便签")).setView(form)
            .setNegativeButton(L("取消"),null).setPositiveButton(L("保存"),null).show()
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            if(name.text.isBlank()) { name.error=L("名称");return@setOnClickListener }
            if(!available()) return@setOnClickListener
            val note=if(existing==null) JSONObject().put("id",newID()).put("text","") else JSONObject(existing.toString())
            note.put("title",name.text.toString().trim()).put("group",folder.text.toString().trim().ifBlank { "未分组" }).touch()
            try { storeNote(note);dialog.dismiss();if(existing==null) openNote(note) }
            catch(_:Exception) { notice(L("便签保存失败")) }
        }
    }
    private fun changeFolder(from:String?,to:String?) {
        if(!available()) return
        try {
            fun move(records:JSONArray):JSONArray {
                val copy=JSONArray(records.toString())
                if(from!=null) for(item in copy.records()) if(item.folder()==from) item.put("group",to ?: "未分组").touch()
                return copy
            }
            val ssh=move(hosts)
            val pg=move(JSONArray(vault.read(POSTGRES_ACCOUNT) ?: "[]"))
            val markdown=move(notes)
            val auth=move(JSONArray(vault.read(AUTHENTICATOR_ACCOUNT) ?: "[]"))
            val folders=groups.toMutableSet()
            if(from!=null) folders.remove(from)
            if(to!=null) folders.add(to)
            vault.writeAll(mapOf(GROUPS to JSONArray(folders).toString(),"hosts.v1" to ssh.toString(),
                POSTGRES_ACCOUNT to pg.toString(),AUTHENTICATOR_ACCOUNT to auth.toString(),NOTES to markdown.toString()))
            groups=folders;hosts=ssh;notes=markdown
            authenticators.refresh()
            refreshWorkspaceRows();changed()
        } catch(_:Exception) { notice(L("保存失败")) }
    }
    private fun folderDialog(from:String?=null) {
        val input=EditText(this).apply { isSingleLine=true;setText(from.orEmpty());selectAll() }
        val dialog=AlertDialog.Builder(this).setTitle(if(from==null) L("新建分组") else L("重命名分组"))
            .setView(input).setNegativeButton(L("取消"),null).setPositiveButton(L("保存"),null).show()
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            val name=input.text.toString().trim()
            val taken=groups + (hosts.records()+postgres.connections()+notes.records()+authenticators.connections()).map { it.folder() }
            if(name.isBlank() || name=="未分组" || (name!=from && name in taken)) { input.error=L("请输入新的分组名称");return@setOnClickListener }
            if(name!=from) changeFolder(from,name)
            dialog.dismiss()
        }
    }
    private fun newConnection(group:String="") {
        val initial=group.takeUnless { it=="未分组" }.orEmpty()
        AlertDialog.Builder(this).setTitle(L("新建项目")).setItems(arrayOf("SSH","PostgreSQL","MySQL",L("Markdown 便签"),L("验证器"),L("新建分组"))) { _, index ->
            when(index) {
                0 -> connectDialog(null,null,initialGroup=initial)
                1 -> postgres.edit(null,initial)
                2 -> postgres.edit(null,initial,true)
                3 -> noteDetails(initial)
                4 -> authenticators.edit(null,initial)
                else -> folderDialog()
            }
        }.show()
    }

    override fun dispatchKeyEvent(event:android.view.KeyEvent):Boolean {
        if(event.action==android.view.KeyEvent.ACTION_DOWN && event.keyCode==android.view.KeyEvent.KEYCODE_K &&
            (event.isCtrlPressed || event.isMetaPressed) && !event.isShiftPressed && ::workspaceSearch.isInitialized) {
            if(hostPane.visibility!=View.VISIBLE) showHosts()
            workspaceSearch.requestFocus();workspaceSearch.selectAll()
            return true
        }
        return super.dispatchKeyEvent(event)
    }
    // A note save and the subsequent sync both change the rows. Keep the same
    // ScrollView, search field and folded search groups across those updates.
    private lateinit var refreshWorkspaceRows:()->Unit
    private fun renderHosts() {
        hostPane.removeAllViews()
        fun currentProjects()=hosts.records().mapIndexed { i,h->Project(i,h) } +
            postgres.connections().map { Project(-1,it) } + notes.records().map { Project(-2,it) } + authenticators.connections().map { Project(-3,it) }
        var projects=currentProjects()
        val categoryView=preferences.getBoolean("categoryView",false)
        fun category(item:Project)=when(item.index) { -3 -> "验证器"; -2 -> "便签"; -1 -> "数据库"; else -> "SSH" }
        val foldKey=if(categoryView) "workspace.collapsedCategories" else "workspace.collapsedGroups"
        val viewCollapsed=preferences.getStringSet(foldKey,emptySet()).orEmpty().toMutableSet()
        fun saveFolded() { preferences.edit().putStringSet(foldKey,viewCollapsed.toSet()).apply() }
        fun currentFolders()=if(categoryView) listOf("SSH","数据库","便签","验证器").filter { key -> projects.any { category(it)==key } }
            else (groups + projects.map { it.folder }).sortedWith(folderOrder)
        var folders=currentFolders()
        val directory=preferences.getBoolean("directory",true)
        fun action(title:String,text:String,run:(View)->Unit)=label(text,20f,secondary).apply {
            contentDescription=title;gravity=android.view.Gravity.CENTER;setPadding(0,0,0,0)
            layoutParams=LinearLayout.LayoutParams(dp(48),dp(48));setOnClickListener(run)
        }
        val header=LinearLayout(this).apply { gravity=android.view.Gravity.CENTER_VERTICAL;setPadding(dp(6),0,dp(6),0) }
        header.addView(label(L("工作区"),18f).apply {setTypeface(null,Typeface.BOLD)},LinearLayout.LayoutParams(0,-2,1f))
        header.addView(action(L("新建项目"),"＋") { newConnection() })
        header.addView(action(L("工作区选项"),"⋯") { anchor ->
            PopupMenu(this,anchor).apply {
                menu.add(L("工作区显示详情")).apply { isCheckable=true;isChecked=!directory;setOnMenuItemClickListener {
                    preferences.edit().putBoolean("directory",!directory).apply();renderHosts();true
                } }
                for((flag,text) in listOf(false to L("分组视图"),true to L("分类视图"))) {
                    menu.add(text).apply { isCheckable=true;isChecked=categoryView==flag;setOnMenuItemClickListener {
                        preferences.edit().putBoolean("categoryView",flag).apply();renderHosts();true
                    } }
                }
                menu.add(L("全部展开")).setOnMenuItemClickListener { viewCollapsed.clear();saveFolded();renderHosts();true }
                menu.add(L("全部折叠")).setOnMenuItemClickListener { viewCollapsed.addAll(folders);saveFolded();renderHosts();true }
                if (!wide) {
                    val syncTitle = android.text.SpannableStringBuilder(L("同步"))
                    if (syncCaption.isNotBlank()) {
                        syncTitle.append("    ")
                        val start = syncTitle.length
                        syncTitle.append(syncCaption)
                        syncTitle.setSpan(android.text.style.RelativeSizeSpan(0.82f), start, syncTitle.length, 0)
                        syncTitle.setSpan(android.text.style.ForegroundColorSpan(secondary), start, syncTitle.length, 0)
                    }
                    menu.add(syncTitle).setOnMenuItemClickListener { syncDialog(); true }
                    menu.add(L("设置")).setOnMenuItemClickListener { settingsDialog(); true }
                }
            }.show()
        })
        hostPane.addView(header)
        val search=EditText(this).apply {
            hint=L("搜索项目、分组或便签正文");setText(hostQuery);setTextColor(primary);setHintTextColor(secondary)
            setTag(R.id.preference_base_size,14f);textSize=14f*interfaceScale;isSingleLine=true
            setPadding(dp(12),0,dp(12),0);background=surface(panel,8)
            val icon=getDrawable(R.drawable.ic_search)!!.mutate().apply {setTint(secondary);setBounds(0,0,dp(18),dp(18))}
            setCompoundDrawablesRelative(icon,null,null,null);compoundDrawablePadding=dp(8)
        }
        workspaceSearch=search
        hostPane.addView(search,LinearLayout.LayoutParams(-1,dp(44)).apply { setMargins(dp(12),dp(4),dp(12),dp(4)) })
        val list=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;setPadding(dp(8),0,dp(8),dp(16)) }
        val searchCollapsed=mutableSetOf<String>()
        fun render(query:String) {
            list.removeAllViews()
            val filtered=projects.filter { it.matches(query) || (categoryView && L(category(it)).contains(query,true)) }.groupBy { if(categoryView) category(it) else it.folder }
            val visible=folders.filter { query.isBlank() || it.contains(query,true) || it in filtered }
            for(group in visible) {
                val items=filtered[group].orEmpty()
                val folded=if(query.isBlank()) viewCollapsed else searchCollapsed
                val collapsed=group in folded
                val heading=LinearLayout(this).apply { gravity=android.view.Gravity.CENTER_VERTICAL }
                val title=if(categoryView || group=="未分组") L(group) else group
                heading.addView(label((if(collapsed) "▸  " else "▾  ")+title+"  "+items.size,14f).apply {
                    setTypeface(null,Typeface.BOLD);maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END
                },LinearLayout.LayoutParams(0,-2,1f))
                heading.setOnClickListener { if(!folded.add(group)) folded.remove(group);saveFolded();render(query) }
                heading.addView(action(L("新建项目"),"＋") { newConnection(if(categoryView) "" else group) })
                if(!categoryView && group!="未分组") heading.addView(action(L("分组操作"),"⋮") { anchor ->
                    PopupMenu(this,anchor).apply {
                        menu.add(L("重命名分组")).setOnMenuItemClickListener { folderDialog(group);true }
                        menu.add(L("删除分组")).setOnMenuItemClickListener {
                            AlertDialog.Builder(this@MainActivity).setTitle(title).setMessage(L("删除分组并将项目移至未分组？"))
                                .setNegativeButton(L("取消"),null).setPositiveButton(L("删除")) { _,_->changeFolder(group,null) }.show();true
                        }
                    }.show()
                })
                list.addView(heading)
                if(collapsed) continue
                for(item in items.sortedWith(projectOrder)) {
                    val index=item.index
                    val host=item.record
                    val row=LinearLayout(this).apply {
                        gravity=android.view.Gravity.CENTER_VERTICAL;setPadding(dp(24),0,0,0);minimumHeight=dp(if(directory) 48 else 62)
                        isFocusable=true
                    }
                    val icon=when(index) { -3->R.drawable.ic_authenticator; -2->R.drawable.ic_note; -1->R.drawable.ic_database;else->R.drawable.ic_hosts }
                    val tint=when(index) { -3->mint; -2->mint; -1->if(light) 0xff7959b5.toInt() else 0xffb49be4.toInt();else->if(light) 0xff3775bb.toInt() else 0xff82b9f1.toInt() }
                    row.addView(ImageView(this).apply { setImageResource(icon);setColorFilter(tint) },
                        LinearLayout.LayoutParams(dp(20),dp(20)).apply { rightMargin=dp(9) })
                    val info=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
                    fun lineText(text:String,size:Float,color:Int)=label(text,size,color).apply {
                        maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END;setPadding(0,0,0,0)
                    }
                    info.addView(lineText(item.title,15f,primary))
                    val detail=when(index) {
                        -3 -> "TOTP · "+host.optString("account")
                        -2 -> "Markdown · "+java.text.DateFormat.getDateTimeInstance(3,3).format(java.util.Date(((host.optDouble("modified",0.0)+978307200)*1000).toLong()))
                        -1 -> host.engineName()+" · "+host.optString("database")+" · "+host.optString("host")
                        else -> host.optString("user")+"@"+host.optString("address")+":"+host.optInt("port",22)
                    }
                    if (!directory) {
                        info.setPadding(0, dp(8), 0, dp(8))
                        info.addView(lineText(detail + (if(categoryView) " · " + (if(item.folder=="未分组") L("未分组") else item.folder) else ""), 12f, secondary).apply {
                            maxLines = if(index == -3) 1 else 2
                            setPadding(0, dp(3), 0, 0)
                            setLineSpacing(dp(2).toFloat(), 1f)
                        })
                    }
                    row.addView(info,LinearLayout.LayoutParams(0,-2,1f))
                    if(index == -3) {
                        val preview=label("",if(directory) 14f else 20f).apply {
                            typeface=Typeface.MONOSPACE
                            maxLines=1
                            importantForAutofill=View.IMPORTANT_FOR_AUTOFILL_NO
                            isSaveEnabled=false
                        }
                        authenticators.bindPreview(preview,host)
                        row.addView(preview,LinearLayout.LayoutParams(-2,-2))
                    }
                    if(index<0 && pages.items.any { it.id==host.optString("id") && it.icon==icon })
                        row.addView(View(this).apply { background=surface(mint,4); contentDescription=L("已打开") },LinearLayout.LayoutParams(dp(8),dp(8)))
                    if(index>=0 && sessions.any { !it.closed && !it.frame.optBoolean("ended") && it.frame.optString("status")=="已连接" && it.host.optString("id")==host.optString("id") })
                        row.addView(View(this).apply {background=surface(mint,4);contentDescription=L("已连接")},LinearLayout.LayoutParams(dp(8),dp(8)))
                    fun existingPage():Page? {
                        val id=host.optString("id")
                        if(id.isBlank()) return null
                        fun matches(page:Page):Boolean {
                            if(page.id!=id) return false
                            return when(index) {
                                -3 -> page.icon==R.drawable.ic_authenticator
                                -2 -> page.editor!=null
                                -1 -> page.icon==R.drawable.ic_database
                                else -> page.ssh?.let { !it.closed && !it.frame.optBoolean("ended") }==true
                            }
                        }
                        return pages.current?.takeIf(::matches) ?: pages.items.lastOrNull(::matches)
                    }
                    fun editItem() { when(index) { -3->authenticators.edit(host);-2->noteDetails(item.folder,host);-1->postgres.edit(host);else->connectDialog(host,index) } }
                    row.addView(action(if(index == -2) L("编辑便签") else L("编辑连接…"),"⋮") { anchor ->
                        PopupMenu(this,anchor).apply {
                            if(index>=0 && existingPage()!=null) menu.add(L("新建 SSH 会话")).setOnMenuItemClickListener {
                                openHost(host,index);true
                            }
                            menu.add(if(index == -2) L("编辑便签") else L("编辑连接…")).setOnMenuItemClickListener { editItem();true }
                            if(index == -3) menu.add(L("删除")).setOnMenuItemClickListener { authenticators.delete(host);true }
                            if(index>=0) menu.add(L("删除")).setOnMenuItemClickListener {
                                AlertDialog.Builder(this@MainActivity).setTitle(L("删除主机「{0}」？",item.title))
                                    .setNegativeButton(L("取消"),null).setPositiveButton(L("删除")) { _,_->
                                        if(available()) runCatching {
                                            val linked=JSONArray(vault.read(POSTGRES_ACCOUNT) ?: "[]").records()
                                                .any { it.optString("sshHostID").equals(host.getString("id"),true) }
                                            if(linked) notice(L("请先为这些数据库更改 SSH 隧道。"))
                                            else {
                                                val retained=hosts.records().filter { it !== host }
                                                if(retained.size!=hosts.length()) {
                                                    val next=JSONArray(retained)
                                                    vault.writeAll(syncer.removeItem("hosts.v1",host,next))
                                                    hosts=next
                                                    refreshWorkspaceRows();changed()
                                                }
                                            }
                                        }.onFailure { notice(L("保存失败")) }
                                    }.show();true
                            }
                            if(index == -2) menu.add(L("删除")).setOnMenuItemClickListener {
                                AlertDialog.Builder(this@MainActivity).setTitle(L("删除便签「{0}」？",item.title))
                                    .setNegativeButton(L("取消"),null).setPositiveButton(L("删除")) { _,_->
                                        if(available()) runCatching { storeNote(host,true) }.onFailure { notice(L("便签保存失败")) }
                                    }.show();true
                            }
                        }.show()
                    })
                    row.setOnClickListener {
                        val existing=existingPage()
                        when {
                            existing!=null -> showPage(existing)
                            index == -3 -> authenticators.open(host)
                            index == -2 -> openNote(host)
                            index == -1 -> postgres.open(host,row)
                            else -> openHost(host,index)
                        }
                    }
                    row.setOnLongClickListener { editItem();true }
                    list.addView(row)
                }
            }
            if(visible.isEmpty()) {
                list.addView(label(if(query.isBlank()) L("暂无项目，点击 + 添加") else L("没有匹配的项目"),14f,secondary))
                if(query.isNotBlank()) list.addView(button(L("清除搜索")) { search.setText("") })
            }
        }
        refreshWorkspaceRows={
            projects=currentProjects()
            folders=currentFolders()
            render(hostQuery)
        }
        search.addTextChangedListener(object:android.text.TextWatcher {
            override fun beforeTextChanged(s:CharSequence?,start:Int,count:Int,after:Int) {}
            override fun onTextChanged(s:CharSequence?,start:Int,before:Int,count:Int) { hostQuery=s?.toString() ?: "";render(hostQuery) }
            override fun afterTextChanged(s:android.text.Editable?) {}
        })
        hostPane.addView(ScrollView(this).apply { addView(list) },LinearLayout.LayoutParams(-1,0,1f))
        render(hostQuery)
        if (!wide) {
            syncLabel = null
            return
        }
        val bottom=LinearLayout(this).apply { gravity=android.view.Gravity.CENTER_VERTICAL }
        bottom.addView(label(L("设置"),13f,secondary).apply {
            setCompoundDrawablesRelativeWithIntrinsicBounds(R.drawable.ic_settings,0,0,0)
            compoundDrawablesRelative.filterNotNull().forEach { it.mutate().setTint(secondary) }
            compoundDrawablePadding=dp(6);gravity=android.view.Gravity.CENTER_VERTICAL
            setOnClickListener { settingsDialog() }
        },LinearLayout.LayoutParams(0,dp(48),1f))
        syncLabel=label(syncCaption.ifEmpty { L("同步") },13f,secondary).apply {
            setCompoundDrawablesRelativeWithIntrinsicBounds(R.drawable.ic_sync,0,0,0)
            compoundDrawablesRelative.filterNotNull().forEach { it.mutate().setTint(mint) }
            compoundDrawablePadding=dp(6);gravity=android.view.Gravity.CENTER_VERTICAL
            setOnClickListener { syncDialog() }
        }
        line(hostPane)
        bottom.addView(syncLabel,LinearLayout.LayoutParams(-2,dp(48)))
        hostPane.addView(bottom)
    }
    private fun showEmptySession() {
        selected=null;content.removeAllViews()
        hostPane.visibility=if(wide) View.VISIBLE else View.GONE
        (content.parent as View).visibility=View.VISIBLE
        val empty=LinearLayout(this).apply {
            orientation=LinearLayout.VERTICAL;gravity=android.view.Gravity.CENTER;setPadding(dp(20),dp(24),dp(20),dp(24))
        }
        empty.addView(ImageView(this).apply {
            setImageResource(R.drawable.ic_terminal);setColorFilter(mint);importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO
        },LinearLayout.LayoutParams(dp(48),dp(48)).apply {bottomMargin=dp(14)})
        empty.addView(label(L("没有打开的项目"),20f).apply {gravity=android.view.Gravity.CENTER;setTypeface(null,Typeface.BOLD);setPadding(0,dp(8),0,dp(8))})
        empty.addView(label(L("从工作区打开 SSH、数据库或便签。"),13f,secondary).apply {gravity=android.view.Gravity.CENTER;setPadding(0,dp(4),0,dp(20))})
        if(!wide) empty.addView(button(L("工作区")) { showHosts() })
        content.addView(ScrollView(this).apply {isFillViewport=true;addView(empty)},LinearLayout.LayoutParams(-1,-1));rebuildTabs()
    }
    private fun openHost(host:JSONObject,index:Int?) {
        val secret=host.optJSONObject("credential")
        if(secret==null) { connectDialog(host,index);return }
        startSession(host,secret)
    }
    private fun startSession(host:JSONObject,secret:JSONObject,replacing:Session?=null) {
        try {
            val connection=JSONObject(host.toString()).apply { remove("credential") }
            for(key in listOf("password","pem","passphrase")) connection.put(key,secret.optString(key))
            connection.put("trusted",trusted.optString("${host.optString("address")}:${host.optInt("port",22)}"))
            val response=core(request("connect").put("connection",connection))
            val session=Session(JSONObject(host.toString()).apply { remove("credential") },response.getLong("id"))
            val position=sessions.indexOfFirst { it===replacing }
            if(position>=0) {
                disconnect(sessions[position])
                sessions[position]=session
            } else sessions.add(session)
            val page=pages.items.firstOrNull { replacing!=null && it.ssh===replacing }
                ?: Page(host.optString("id"),host.optString("name"),R.drawable.ic_terminal)
            page.ssh=session
            page.title=host.optString("name")
            showPage(page)
        } catch(e:Exception) { notice(e.message ?: L("连接失败")) }
    }
    private fun connectDialog(existing:JSONObject?,index:Int?,replacing:Session?=null,initialGroup:String="") {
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
        val group=compactField(form,L("分组"),existing?.optString("group","")?.takeUnless { it=="未分组" } ?: initialGroup)
        val keyMode=CheckBox(this).apply { text=L("使用 SSH 私钥");isChecked=!credential?.optString("pem").isNullOrEmpty() };form.addView(keyMode)
        val password = protectedKeyField(form, L("SSH 密码"), credential?.optString("password").orEmpty())
        val pem = protectedKeyField(form, L("私钥内容（粘贴）"), credential?.optString("pem").orEmpty(), multiline = true)
        val importKey=button(L("导入私钥文件")) {
            keyImportTarget=pem
            startActivityForResult(android.content.Intent(android.content.Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(android.content.Intent.CATEGORY_OPENABLE);type="*/*"
            },41)
        };form.addView(importKey)
        val passphrase = protectedKeyField(form, L("私钥口令（可留空）"), credential?.optString("passphrase").orEmpty())
        fun authMode() { (password.parent as View).visibility=if(keyMode.isChecked) android.view.View.GONE else android.view.View.VISIBLE;(pem.parent as View).visibility=if(keyMode.isChecked) android.view.View.VISIBLE else android.view.View.GONE;(passphrase.parent as View).visibility=(pem.parent as View).visibility;importKey.visibility=(pem.parent as View).visibility }
        keyMode.setOnCheckedChangeListener { _,_->concealKey();authMode() };authMode()
        val save=CheckBox(this).apply { text=L("保存主机");isChecked=true };form.addView(save)
        val remember=CheckBox(this).apply { text=L("在系统安全存储中记住凭据");isChecked=existing==null || credential!=null };form.addView(remember)
        remember.isEnabled=save.isChecked
        save.setOnCheckedChangeListener { _,checked-> remember.isEnabled=checked }
        val dialog=AlertDialog.Builder(this).setTitle(L("SSH 连接")).setView(scroll).setNegativeButton(L("取消"),null).setPositiveButton(L("连接"),null).setNeutralButton(L("保存"),null).create()
        dialog.setOnDismissListener { keyImportTarget=null;password.text.clear();pem.text.clear();passphrase.text.clear() }
        dialog.setOnShowListener {
            val saveOnly=dialog.getButton(AlertDialog.BUTTON_NEUTRAL)
            saveOnly.isEnabled=save.isChecked
            save.setOnCheckedChangeListener { _,checked-> remember.isEnabled=checked;saveOnly.isEnabled=checked }
            val submit=View.OnClickListener { button ->
            val number=port.text.toString().toIntOrNull()
            listOf(address,user,port,pem).forEach { it.error=null }
            val invalid=when {
                address.text.isBlank() -> address to L("请输入主机地址")
                user.text.isBlank() -> user to L("请输入用户名")
                number==null || number !in 1..65535 -> port to L("端口必须为 1–65535")
                keyMode.isChecked && pem.text.isBlank() -> pem to L("请输入或导入私钥")
                else -> null
            }
            if(invalid!=null) {
                invalid.first.error=invalid.second;invalid.first.requestFocus()
                invalid.first.post { invalid.first.requestRectangleOnScreen(android.graphics.Rect(0,0,invalid.first.width,invalid.first.height),false) }
                return@OnClickListener
            }
            val host=JSONObject().put("name",name.text.toString().trim().ifBlank { address.text.toString().trim() }).put("address",address.text.toString().trim()).put("user",user.text.toString().trim()).put("port",number).put("group",group.text.toString().trim().ifBlank { "未分组" })
            host.put("id", existing?.optString("id")?.takeIf { it.isNotBlank() } ?: java.util.UUID.randomUUID().toString().uppercase(java.util.Locale.ROOT))
            val secret=JSONObject().put("password",if(keyMode.isChecked) "" else password.text.toString()).put("pem",if(keyMode.isChecked) pem.text.toString() else "").put("passphrase",if(keyMode.isChecked) passphrase.text.toString() else "")
            try {
                if(save.isChecked) {
                    val saved=JSONObject(host.toString()).touch();if(remember.isChecked) saved.put("credential",secret)
                    val next=JSONArray(hosts.toString())
                    if(index==null) next.put(saved) else {
                        val current=next.records().indexOfFirst { it.optString("id")==saved.optString("id") }
                        check(current>=0 && next.getJSONObject(current).toString()==existing?.toString()) { L("保存失败") }
                        next.put(current,saved)
                    }
                    saveHosts(next);changed()
                }
                refreshWorkspaceRows()
                if(button!==saveOnly) startSession(host,secret,replacing)
                dialog.dismiss()
            } catch(e:Exception) { notice(e.message ?: L("连接失败")) }
            }
            saveOnly.setOnClickListener(submit)
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(submit)
        }
        dialog.show()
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
    private lateinit var sessionFailure:TextView
    private lateinit var sessionAction:Button
    private fun updateConnectionBar(session:Session) {
        val state=if(session.closed) "已断开" else session.frame.optString("status","连接中")
        status.text="${sessionMark(session)}  ${Localization.message(state)}"
        status.setTextColor(if(state=="已连接") mint else secondary)
        val ended=session.closed || session.frame.optBoolean("ended")
        if(::sessionFailure.isInitialized) {
            sessionFailure.text=Localization.message(state)
            sessionFailure.visibility=if(ended && !session.closed && state!="已断开") View.VISIBLE else View.GONE
        }
        sessionAction.text=if(ended) L("重连") else "⋮"
        sessionAction.contentDescription=if(ended) L("重新连接") else L("会话操作")
    }
    private fun reconnect(session:Session) {
        val index=(0 until hosts.length()).firstOrNull {
            val host=hosts.getJSONObject(it)
            listOf("name","address","user","port","group").all { field -> host.opt(field)==session.host.opt(field) }
        }
        connectDialog(if(index==null) session.host else hosts.getJSONObject(index),index,session)
    }
    internal fun openAuthenticatorPage(profile:JSONObject,view:View,close:()->Unit) {
        pages.items.firstOrNull { it.view===view }?.let {showPage(it);return}
        showPage(Page(profile.getString("id"),profile.getString("name"),R.drawable.ic_authenticator,view,
            close={close();removePage(view)}))
    }
    internal fun updateAuthenticatorPage(view:View,name:String) {
        pages.items.firstOrNull { it.view===view }?.let { it.title=name };rebuildTabs()
    }

    internal fun openDatabasePage(profile:JSONObject, view:View, close:()->Unit) {
        val name=profile.optString("name").ifBlank { profile.optString("database") }
        showPage(Page(profile.optString("id"),name,R.drawable.ic_database,view,close=close))
    }

    internal fun removePage(view:View) {
        pages.items.firstOrNull { it.view===view }?.let(::removeTab)
    }

    private fun removeTab(page:Page) {
        val active=pages.current===page
        val inWorkspace=!wide && hostPane.visibility==View.VISIBLE
        pages.remove(page)
        if(active) {
            content.removeAllViews()
            selected=null
            if(!inWorkspace && pages.current!=null) resumePage() else showHosts()
        } else rebuildTabs()
        if(inWorkspace || pages.current==null) rebuildTabs()
        if(wide) refreshWorkspaceRows()
        if(pendingSync) changed()
    }

    private fun closeSession(session:Session) {
        val page=pages.items.firstOrNull { it.ssh===session } ?: return
        fun close() {
            if(!session.closed) disconnect(session)
            sessions.remove(session)
            removeTab(page)
        }
        if(session.closed || session.frame.optBoolean("ended")) close()
        else AlertDialog.Builder(this).setTitle(L("关闭会话？"))
            .setMessage(L("连接将断开，远端任务可能中断。"))
            .setNegativeButton(L("取消"),null)
            .setPositiveButton(L("关闭")) { _,_->close() }.show()
    }

    private fun resumePage() {
        pages.current?.let(::showPage) ?: showEmptySession()
    }

    private fun showPage(page:Page) {
        if(page.editor!=null && syncBusy && page!==pages.current) {
            notice(L("同步正在进行，请稍后重试"))
            return
        }
        if(page===pages.current && content.childCount>0 && (content.parent as View).visibility==View.VISIBLE &&
            (wide || hostPane.visibility==View.GONE) && (page.ssh==null || selected===page.ssh)) {
            if(wide) hostPane.visibility=View.VISIBLE
            return
        }
        if(pages.current!==page || hostPane.visibility==View.VISIBLE) leavePage()
        pages.select(page)
        if(pendingSync && page.editor==null) changed()
        selected=page.ssh
        hostPane.visibility=if(wide) View.VISIBLE else View.GONE
        (content.parent as View).visibility=View.VISIBLE
        content.removeAllViews()
        rebuildTabs()
        if(wide) refreshWorkspaceRows()
        val view=page.view
        if(view!=null) {
            (view.parent as? android.view.ViewGroup)?.removeView(view)
            content.addView(view,LinearLayout.LayoutParams(-1,-1))
            view.requestApplyInsets()
        } else showSession(requireNotNull(page.ssh))
    }

    private fun rebuildTabs() {
        tabsRow.removeAllViews()
        val strip=tabsRow.parent as HorizontalScrollView
        (strip.parent as View).visibility=if(pages.items.isEmpty()) View.GONE else View.VISIBLE
        updateNavigation()
        for(page in pages.items) {
            val active=page===pages.current
            val color=if(active) mint else secondary
            val tab=label(page.title,12f,color).apply {
                gravity=android.view.Gravity.CENTER
                maxLines=1
                ellipsize=android.text.TextUtils.TruncateAt.END
                maxWidth=dp(if(wide) 192 else 148)
                minWidth=dp(88)
                setPadding(dp(10),0,dp(10),0)
                val icon=this@MainActivity.getDrawable(page.icon)!!.mutate()
                icon.setTint(color)
                icon.setBounds(0,0,dp(16),dp(16))
                setCompoundDrawablesRelative(icon,null,null,null)
                compoundDrawablePadding=dp(5)
                isSelected=active
                isFocusable=true
                if(active) {
                    setTypeface(null,Typeface.BOLD)
                    background=android.graphics.drawable.GradientDrawable().apply {
                        setColor(panel)
                        val r=dp(10).toFloat()
                        cornerRadii=floatArrayOf(r,r,r,r,0f,0f,0f,0f)
                    }
                }
                setOnClickListener { if(!active) showPage(page) }
            }
            tabsRow.addView(tab,LinearLayout.LayoutParams(-2,dp(48)))
            if(active) tab.post {
                if(tab.parent===tabsRow) strip.scrollTo(tab.left-(strip.width-tab.width)/2,0)
            }
        }
    }
    private fun showSession(session:Session) {
        val connectionBar=LinearLayout(this).apply { gravity=android.view.Gravity.CENTER_VERTICAL }
        connectionBar.addView(label("${session.host.optString("user")}@${session.host.optString("address")}:${session.host.optInt("port",22)}",12f,secondary).apply {
            typeface=Typeface.MONOSPACE;maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.MIDDLE
        },LinearLayout.LayoutParams(0,-2,1f))
        status=label(Localization.message(if(session.closed) "已断开" else session.frame.optString("status","连接中")),12f,mint).apply { maxLines=2 }
        connectionBar.addView(status,LinearLayout.LayoutParams(-2,-2))
        sessionAction=button("⋮") {
            if(session.closed || session.frame.optBoolean("ended")) reconnect(session)
            else android.widget.PopupMenu(this,sessionAction).apply {
                menu.add(L("断开")).setOnMenuItemClickListener {
                    AlertDialog.Builder(this@MainActivity).setTitle(L("断开"))
                        .setMessage(L("连接将断开，远端任务可能中断。")).setNegativeButton(L("取消"),null)
                        .setPositiveButton(L("断开")) { _,_-> disconnect(session) }.show()
                    true
                }
            }.show()
        }
        status.maxWidth=dp(140)
        connectionBar.addView(sessionAction)
        updateConnectionBar(session)
        content.addView(connectionBar)
        sessionFailure=label("",14f,primary).apply {
            setPadding(dp(12),dp(10),dp(12),dp(10));background=surface(panel)
            setTextIsSelectable(true)
            accessibilityLiveRegion=View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        content.addView(sessionFailure,LinearLayout.LayoutParams(-1,-2))
        updateConnectionBar(session)
        terminal=TerminalView(this).apply {
            fontSizeSp=session.fontSizeSp ?: preferences.getFloat("terminalSize",if(resources.configuration.smallestScreenWidthDp<600) 11f else 14f)
            configureStyle(preferences.getString("terminalFont",TerminalFonts.DEFAULT) ?: TerminalFonts.DEFAULT,light)
            fontSizeChanged={ session.fontSizeSp=it }
            snapshot=session.frame
            input={ text,key,paste->
                fun send(value:String) {
                    if(session.closed || selected!==session || value.isEmpty()) return
                    try { core(request("input",session.handle).put("text",value).put("key",key).put("paste",paste)) }
                    catch(e:Exception) { notice(e.message ?: L("输入失败")) }
                }
                if(paste && text.any { it=='\r' || it=='\n' }) {
                    val trimmed=text.trimEnd('\r','\n')
                    val warning=AlertDialog.Builder(this@MainActivity).setTitle(L("粘贴内容包含换行，可能直接执行命令"))
                        .setMessage(text.take(400)).setNegativeButton(L("取消"),null)
                        .setPositiveButton(L("粘贴")) { _,_-> send(text) }
                    if(trimmed!=text) warning.setNeutralButton(L("移除末尾换行并粘贴")) { _,_-> send(trimmed) }
                    warning.show()
                } else send(text)
            }
            scroll={ lines->try { core(request("scroll",session.handle).put("lines",lines)) } catch(_:Exception) {} }
            resize={ rows,cols->if(!session.closed) { try { core(request("resize",session.handle).put("rows",rows).put("cols",cols)) } catch (_:Exception) {} } }
        }
        content.addView(terminal,LinearLayout.LayoutParams(-1,0,1f));terminal.requestFocus()
        val controls=LinearLayout(this)
        for((label,text) in listOf("Esc" to "\u001b","Tab" to "\t","Ctrl-C" to "\u0003","Ctrl-A,D" to "\u0001d")) controls.addView(button(label) { terminal.input(text,false,false) }.apply {
            contentDescription=when(label) { "Esc" -> L("发送 Escape"); "Tab" -> L("发送 Tab"); "Ctrl-C" -> L("发送 Ctrl-C，中断命令"); else -> L("发送 Ctrl-A 后发送 D") }
        })
        controls.addView(button("↵") { terminal.input("\r",false,false) }.apply { contentDescription=L("回车") })
        for((label,key) in listOf("↑" to "up","↓" to "down","←" to "left","→" to "right")) controls.addView(button(label) { terminal.input(key,true,false) }.apply {
            contentDescription=L(when(key) { "up" -> "向上方向键"; "down" -> "向下方向键"; "left" -> "向左方向键"; else -> "向右方向键" })
        })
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
    private fun roundIcon(title:String,icon:Int,accent:Boolean=false,action:()->Unit) = ImageButton(this).apply {
        contentDescription=title;setImageResource(icon);setColorFilter(if(accent) {if(light) Color.WHITE else chromeBackground} else secondary)
        stateListAnimator=null;elevation=0f;background=surface(if(accent) mint else panel,14);setPadding(dp(11),dp(11),dp(11),dp(11));setOnClickListener {action()}
    }
    private fun updateNavigation() {
        if(!::hostNavigation.isInitialized) return
        listOf(hostNavigation,sessionNavigation).forEachIndexed { index,item ->
            val active=(index==0)==(hostPane.visibility==View.VISIBLE)
            item.background=if(active) android.graphics.drawable.InsetDrawable(surface((mint and 0x00FFFFFF) or 0x24000000,18),dp(24),0,dp(24),0) else null
            // Drawable insets are visual only. Keep both labels centered in equal hit areas.
            item.setPadding(0,0,0,0)
            item.isSelected=active
            (item.getChildAt(0) as ImageView).setColorFilter(if(active) mint else secondary)
            (item.getChildAt(1) as TextView).apply {
                text=if(index==0) L("工作区") else L("已打开")+if(pages.items.isEmpty()) "" else " · "+pages.items.size
                item.contentDescription=text
                setTextColor(if(active) mint else secondary)
            }
        }
    }
    private var settingsWindow:android.app.Dialog?=null
    private var settingsPageCleanup:(()->Unit)?=null
    private var settingsBack:(()->Unit)?=null
    private var settingsCanClose:()->Boolean={true}
    private fun closeSettingsPage() {
        if(!settingsCanClose()) return
        val back=settingsBack
        if(back!=null) back() else settingsWindow?.dismiss()
    }
    private fun settingsPage(title:String,body:View,canClose:()->Boolean={true},onBack:(()->Unit)?=null):android.app.Dialog {
        settingsPageCleanup?.invoke();settingsPageCleanup=null
        settingsBack=onBack;settingsCanClose=canClose
        val dialog=settingsWindow?.takeIf {it.isShowing} ?: object:android.app.Dialog(this,if(light) R.style.PocketSSHLightTheme else R.style.PocketSSHTheme) {
            // Android 12 and earlier dispatch through this fallback. Android 13+ uses
            // onBackInvokedDispatcher below, including predictive back gestures.
            @android.annotation.SuppressLint("GestureBackNavigation")
            @Deprecated("Legacy back dispatch; Android 13 and later use the registered callback")
            override fun onBackPressed() {closeSettingsPage()}
            override fun onWindowFocusChanged(hasFocus: Boolean) {
                super.onWindowFocusChanged(hasFocus)
                if (hasFocus) SyncKeyClipboard.clearExpired(this@MainActivity)
            }
        }.also { window ->
            settingsWindow=window
            window.setCanceledOnTouchOutside(false)
            window.setOnDismissListener {
                settingsPageCleanup?.invoke();settingsPageCleanup=null
                settingsWindow=null;settingsBack=null
            }
        }
        showFormPage(dialog, title, body) { closeSettingsPage() }
        return dialog
    }

    internal fun showFormPage(dialog: android.app.Dialog, title: String, body: View,
                              footer: View? = null, back: () -> Unit) {
        dialog.window?.setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        val page=LinearLayout(this).apply {orientation=LinearLayout.VERTICAL;setBackgroundColor(chromeBackground)}
        val header=LinearLayout(this).apply {gravity=android.view.Gravity.CENTER_VERTICAL;setPadding(dp(20),dp(12),dp(20),dp(12))}
        header.addView(roundIcon(L("返回"),R.drawable.ic_back) {back()},LinearLayout.LayoutParams(dp(48),dp(48)))
        header.addView(label(title,22f).apply {setTypeface(null,Typeface.BOLD);setPadding(dp(14),0,0,0)},LinearLayout.LayoutParams(0,-2,1f))
        page.addView(header);page.addView(body,LinearLayout.LayoutParams(-1,0,1f))
        if (footer != null) page.addView(footer)
        page.setOnApplyWindowInsetsListener {view,insets ->
            if(android.os.Build.VERSION.SDK_INT>=30) {
                val bars=insets.getInsets(android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.ime())
                view.setPadding(bars.left,bars.top,bars.right,bars.bottom)
            } else {
                @Suppress("DEPRECATION")
                view.setPadding(insets.systemWindowInsetLeft,insets.systemWindowInsetTop,insets.systemWindowInsetRight,insets.systemWindowInsetBottom)
            }
            insets
        }
        dialog.setContentView(page)
        val firstShow=!dialog.isShowing
        dialog.show()
        if(dialog === settingsWindow && firstShow && android.os.Build.VERSION.SDK_INT>=33) {
            dialog.onBackInvokedDispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_OVERLAY) {closeSettingsPage()}
        }
        dialog.window?.apply {
            setWindowAnimations(0)
            setLayout(if(wide) dp(540) else -1,-1);setBackgroundDrawableResource(android.R.color.transparent)
            statusBarColor=chromeBackground;navigationBarColor=chromeBackground
            @Suppress("DEPRECATION")
            decorView.systemUiVisibility=(if(light) View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR else 0) or
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
            if(android.os.Build.VERSION.SDK_INT>=30) setDecorFitsSystemWindows(false)
            page.requestApplyInsets()
        }
    }
    private fun settingsDialog() {
        val body=LinearLayout(this).apply {orientation=LinearLayout.VERTICAL;setPadding(dp(20),0,dp(20),dp(24))}
        body.addView(label(L("更改即时生效，仅保存在本机。"),12f,secondary).apply {setPadding(0,dp(4),0,dp(16))})
        lateinit var page:android.app.Dialog
        fun row(title:String,detail:String,icon:Int,action:()->Unit) {
            val row=LinearLayout(this).apply {gravity=android.view.Gravity.CENTER_VERTICAL;setPadding(dp(16),dp(14),dp(16),dp(14));background=surface(panel,14);isFocusable=true;setOnClickListener {action()}}
            row.addView(ImageView(this).apply {setImageResource(icon);setColorFilter(mint);background=surface((mint and 0x00FFFFFF) or 0x18000000,10);setPadding(dp(9),dp(9),dp(9),dp(9))},LinearLayout.LayoutParams(dp(40),dp(40)).apply {rightMargin=dp(14)})
            val text=LinearLayout(this).apply {orientation=LinearLayout.VERTICAL}
            text.addView(label(title,16f).apply {setTypeface(null,Typeface.BOLD);setPadding(0,0,0,0)})
            text.addView(label(detail,12f,secondary).apply {setPadding(0,dp(5),0,0)})
            row.addView(text,LinearLayout.LayoutParams(0,-2,1f));row.addView(ImageView(this).apply {setImageResource(R.drawable.ic_chevron);setColorFilter(secondary);importantForAccessibility=View.IMPORTANT_FOR_ACCESSIBILITY_NO},LinearLayout.LayoutParams(dp(18),dp(18)))
            body.addView(row,LinearLayout.LayoutParams(-1,-2).apply {bottomMargin=dp(12)})
        }
        row(L("外观"),L(if(light) "亮色" else "暗色"),R.drawable.ic_appearance) {appearanceDialog()}
        row(L("终端"),L("等宽字体")+" · "+preferences.getFloat("terminalSize",if(wide) 14f else 11f).toInt()+" sp",R.drawable.ic_terminal) {terminalSettings()}
        row(L("安全"), L(if (appLock?.enabled == true) "应用锁已开启" else "应用锁已关闭"), R.drawable.ic_lock) { securitySettings() }
        row(L("同步"),"S3 / R2 · OneDrive",R.drawable.ic_sync) {syncDialog()}
        row(L("语言"),when(Localization.language) {"en"->"English";"zh"->"简体中文";else->L("跟随系统")},R.drawable.ic_language) {languageDialog()}
        row(L("关于"),"PocketSSH",R.drawable.ic_info) {aboutDialog()}
        page=settingsPage(L("设置"),ScrollView(this).apply {addView(body)})
    }
    private enum class LockChange { ENABLE, CHANGE, DISABLE, BIOMETRIC }

    private fun securitySettings() {
        val gate = appLock ?: return
        val (body, scroll) = form()
        body.setBackgroundColor(chromeBackground)
        fun toggle(title: String, checked: Boolean, change: LockChange) {
            val control = Switch(this).apply {
                text = title
                textSize = 16f * interfaceScale
                isChecked = checked
                setTextColor(primary)
                setPadding(dp(16), dp(12), dp(16), dp(12))
                background = surface(panel, 12)
                minimumHeight = dp(56)
                setOnClickListener {
                    isChecked = checked
                    changeLock(gate, change)
                }
            }
            body.addView(control, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
        }
        toggle(L("打开时验证统一加密密码"), gate.enabled, if (gate.enabled) LockChange.DISABLE else LockChange.ENABLE)
        body.addView(label(L("启动或从后台返回时，使用与同步相同的统一加密密码解锁。"), 13f, secondary))
        if (gate.enabled) {
            if (gate.canChangeLocally()) {
                body.addView(button(L("修改统一加密密码")) { changeLock(gate, LockChange.CHANGE) })
            }
            if (android.os.Build.VERSION.SDK_INT >= 28) {
                toggle(L("生物识别解锁"), gate.biometric, LockChange.BIOMETRIC)
                body.addView(label(L("使用已录入的指纹或面容快速解锁。"), 13f, secondary))
            }
        }
        settingsPage(L("安全"), scroll) { settingsDialog() }
    }

    private fun changeLock(gate: AppLock, change: LockChange) {
        val (body, scroll) = form()
        fun secret(title: String) = field(body, title, secret = true).apply {
            isSaveEnabled = false
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            imeOptions = imeOptions or android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        }
        val hasPassword = try { vault.unifiedPassword().isNotEmpty() }
            catch (_: Exception) { notice(L("无法读取全局加密密码")); return }
        val creating = !hasPassword || change == LockChange.CHANGE
        val current = if (hasPassword) secret(L("统一加密密码")) else null
        val next = if (creating) secret(L("新加密密码")) else null
        val confirm = if (creating) secret(L("确认密码")) else null
        if (creating) body.addView(label(L("至少 6 个字符。应用解锁、同步和查看 SSH 密码共用此密码。"), 13f, secondary))
        val title = when (change) {
            LockChange.ENABLE -> L(if (creating) "设置统一加密密码" else "验证统一加密密码")
            LockChange.CHANGE -> L("修改统一加密密码")
            LockChange.DISABLE -> L("关闭应用锁")
            LockChange.BIOMETRIC -> L(if (gate.biometric) "关闭生物识别" else "启用生物识别")
        }
        val prompt = AlertDialog.Builder(this).setTitle(title).setView(scroll)
            .setNegativeButton(L("取消"), null).setPositiveButton(L("确认"), null).create()
        securityPrompt = prompt
        prompt.window?.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        prompt.setOnDismissListener {
            listOfNotNull(current, next, confirm).forEach { it.text.clear() }
            if (securityPrompt === prompt) securityPrompt = null
        }
        prompt.show()
        val submit = prompt.getButton(AlertDialog.BUTTON_POSITIVE)
        fun persist(action: () -> Unit) {
            if (destroyed || locked || !prompt.isShowing) return
            try {
                action()
                updateRecentsPrivacy()
                prompt.dismiss()
                securitySettings()
            } catch (_: Exception) {
                submit.isEnabled = true
                notice(L("安全存储写入失败"))
            }
        }
        submit.setOnClickListener {
            if (next != null && (Character.codePointCount(next.text, 0, next.length()) < 6 ||
                    next.text.isBlank() || !android.text.TextUtils.equals(next.text, confirm?.text))) {
                confirm?.error = L("密码至少 6 个字符，且两次一致")
                return@setOnClickListener
            }
            try {
                if (current != null && !gate.matches(current.text)) {
                    current.error = L("统一加密密码不正确")
                    return@setOnClickListener
                }
            } catch (_: Exception) {
                notice(L("无法读取全局加密密码"))
                return@setOnClickListener
            }
            submit.isEnabled = false
            when (change) {
                LockChange.ENABLE, LockChange.CHANGE -> persist {
                    gate.enable(next?.text?.toString(), change == LockChange.CHANGE)
                }
                LockChange.DISABLE -> persist { gate.disable() }
                LockChange.BIOMETRIC -> if (gate.biometric) persist { gate.setBiometric(false) }
                else gate.authenticate(this, true) { success ->
                    if (success) persist { gate.setBiometric(true) }
                    else {
                        submit.isEnabled = true
                        notice(L("未完成生物识别，请检查系统录入并重试"))
                    }
                }
            }
        }
    }

    private fun aboutDialog() {
        @Suppress("DEPRECATION")
        val info=packageManager.getPackageInfo(packageName,0)
        val body=LinearLayout(this).apply {orientation=LinearLayout.VERTICAL;setPadding(dp(20),dp(4),dp(20),dp(20))}
        body.addView(label("PocketSSH",26f).apply {setTypeface(null,Typeface.BOLD)})
        @Suppress("DEPRECATION")
        val build=if(android.os.Build.VERSION.SDK_INT>=28) info.longVersionCode else info.versionCode.toLong()
        body.addView(label(L("版本 {0}（构建 {1}）",info.versionName ?: "—",build),14f,secondary))
        body.addView(label(L("PocketSSH 是一款 SSH 客户端，提供会话管理、多标签终端、文件传输和加密同步。")))
        val status=label("",14f,secondary);body.addView(status)
        val download=button(L("查看发布页面")) {
            try {startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW,android.net.Uri.parse("https://github.com/firzen/PocketSSH/releases/latest")))}
            catch(_:android.content.ActivityNotFoundException) {status.text=L("无法打开浏览器。")}
        }
        lateinit var check:Button
        fun checkRelease() {
            check.isEnabled=false;status.text=L("正在检查更新…");download.text=L("查看发布页面")
            workers.execute {
                val result=try {
                    val connection=java.net.URL("https://api.github.com/repos/firzen/PocketSSH/releases/latest").openConnection() as java.net.HttpURLConnection
                    try {
                        connection.connectTimeout=20000;connection.readTimeout=20000
                        connection.setRequestProperty("Accept","application/vnd.github+json");connection.setRequestProperty("User-Agent","PocketSSH")
                        when(connection.responseCode) {
                            404 -> "暂未找到正式发布版本。" to null
                            200 -> {
                                val release=JSONObject(connection.inputStream.bufferedReader().use {it.readText()})
                                val tag=release.getString("tag_name")
                                val newer=ReleaseVersion.compare(tag,info.versionName ?: "")
                                if(release.optBoolean("draft") || release.optBoolean("prerelease") || newer==null) "无法比较版本，请前往发布页面查看。" to null
                                else if(newer>0) "发现新版本" to tag else "当前已是最新版本。" to null
                            }
                            else -> error("Release request failed")
                        }
                    } finally {connection.disconnect()}
                } catch(_:Exception) {"检查更新失败，请稍后重试或前往发布页面。" to null}
                handler.post {if(!destroyed) {check.isEnabled=true;status.text=L(result.first)+(result.second?.let {" · $it"} ?: "");download.text=L(if(result.second!=null) "下载新版本" else "查看发布页面")}}
            }
        }
        check=button(L("检查更新")) {checkRelease()};body.addView(check);body.addView(download)
        body.addView(label(L("更新检查通过 GitHub 获取正式发布版本，下载后手动安装。"),12f,secondary))
        settingsPage(L("关于"),ScrollView(this).apply {addView(body)}) {settingsDialog()}
        checkRelease()
    }
    private fun languageDialog() {
        val body=LinearLayout(this).apply {orientation=LinearLayout.VERTICAL;setPadding(dp(20),dp(4),dp(20),dp(20))}
        val group=RadioGroup(this).apply {orientation=LinearLayout.VERTICAL;background=surface(panel,14);setPadding(dp(4),dp(4),dp(4),dp(4))}
        val values=listOf("system","en","zh")
        val titles=listOf(L("跟随系统"),"English","简体中文")
        val ids=values.map {View.generateViewId()}
        values.forEachIndexed { index,value ->
            group.addView(RadioButton(this).apply {
                id=ids[index];text=titles[index];textSize=16f*interfaceScale;setTextColor(primary)
                buttonTintList=android.content.res.ColorStateList.valueOf(mint)
                setPadding(dp(12),dp(8),dp(16),dp(8));compoundDrawablePadding=dp(12)
                minHeight=dp(56);isChecked=Localization.language==value
            },RadioGroup.LayoutParams(-1,-2))
        }
        body.addView(group)
        body.addView(label(L("语言切换立即生效，不会断开 SSH 会话。"),12f,secondary).apply {setPadding(dp(4),dp(14),dp(4),0)})
        lateinit var page:android.app.Dialog
        group.setOnCheckedChangeListener { _,id ->
            val index=ids.indexOf(id)
            if(index>=0 && values[index]!=Localization.language) {
                Localization.language=values[index];preferences.edit().putString("language",values[index]).apply()
                buildWorkspace();languageDialog()
            }
        }
        page=settingsPage(L("语言"),ScrollView(this).apply {addView(body)}) {settingsDialog()}
    }
    private fun choice(title:String,names:Array<String>,values:Array<String>,key:String,refresh:()->Unit) {
        val body=LinearLayout(this).apply {orientation=LinearLayout.VERTICAL;setPadding(dp(20),dp(4),dp(20),dp(20))}
        val group=RadioGroup(this).apply {orientation=LinearLayout.VERTICAL;background=surface(panel,14);setPadding(dp(4),dp(4),dp(4),dp(4))}
        val ids=values.map {View.generateViewId()}
        values.forEachIndexed { index,value ->
            group.addView(RadioButton(this).apply {
                id=ids[index];text=names[index];textSize=16f*interfaceScale;setTextColor(primary)
                buttonTintList=android.content.res.ColorStateList.valueOf(mint)
                setPadding(dp(12),dp(8),dp(16),dp(8));minHeight=dp(56)
                isChecked=preferences.getString(key,values[0])==value
            },RadioGroup.LayoutParams(-1,-2))
        }
        body.addView(group)
        lateinit var page:android.app.Dialog
        group.setOnCheckedChangeListener { _,id ->
            val index=ids.indexOf(id)
            if(index>=0) {
                preferences.edit().putString(key,values[index]).apply();applyAppearance();refresh();terminalSettings()
            }
        }
        page=settingsPage(title,ScrollView(this).apply {addView(body)}) {terminalSettings()}
    }
    private fun appearanceDialog() {
        val (body,scroll)=form()
        fun options(title:String, labels:List<String>, selected:Int, choose:(Int)->Unit) {
            body.addView(label(title,13f,secondary))
            val strip=LinearLayout(this)
            labels.forEachIndexed { index,name ->
                val option=button(if(index==selected) "✓ $name" else name) { choose(index) }
                option.isSelected=index==selected
                option.background=surface(if(index==selected) mint else panel,12)
                option.setTextColor(if(index==selected) {if(light) Color.WHITE else chromeBackground} else primary)
                option.setPadding(0,0,0,0)
                strip.addView(option,LinearLayout.LayoutParams(0,dp(52),1f).apply {setMargins(dp(3),dp(4),dp(3),dp(16))})
            }
            body.addView(strip)
        }
        lateinit var dialog:android.app.Dialog
        fun reload() { buildWorkspace();appearanceDialog() }
        body.addView(CheckBox(this).apply {
            text=L("工作区显示详情");setTextColor(primary)
            isChecked=!preferences.getBoolean("directory",true)
            setOnCheckedChangeListener { _,checked -> preferences.edit().putBoolean("directory",!checked).apply();buildWorkspace() }
        })
        options(L("工作区视图"),listOf(L("分组视图"),L("分类视图")),if(preferences.getBoolean("categoryView",false)) 1 else 0) {
            preferences.edit().putBoolean("categoryView",it==1).apply();reload()
        }
        body.addView(label(L("配色"),13f,secondary))
        val themes=LinearLayout(this)
        listOf(true,false).forEach { bright ->
            val accent=if(bright) Color.rgb(77,125,45) else Color.rgb(120,217,184)
            val card=LinearLayout(this).apply {
                orientation=LinearLayout.VERTICAL;setPadding(dp(10),dp(10),dp(10),dp(8));background=surface(panel,16)
                if(light==bright) (background as GradientDrawable).setStroke(dp(2),mint)
                contentDescription=L(if(bright) "亮色" else "暗色");isFocusable=true
                setOnClickListener {preferences.edit().putString("appearance",if(bright) "light" else "dark").apply();reload()}
            }
            val preview=LinearLayout(this).apply {setPadding(dp(8),dp(10),dp(8),dp(10));background=surface(if(bright) Color.rgb(243,243,247) else Color.rgb(18,25,32),10)}
            preview.addView(View(this).apply {background=surface(if(bright) Color.WHITE else Color.rgb(34,46,54),4)},LinearLayout.LayoutParams(dp(24),-1).apply {rightMargin=dp(8)})
            val lines=LinearLayout(this).apply {orientation=LinearLayout.VERTICAL}
            repeat(3) {index ->lines.addView(View(this).apply {setBackgroundColor(if(index==0) accent else if(bright) Color.rgb(205,209,215) else Color.rgb(70,83,94))},LinearLayout.LayoutParams(if(index==1) dp(36) else dp(48),dp(4)).apply {topMargin=dp(8)})}
            preview.addView(lines,LinearLayout.LayoutParams(0,-1,1f));card.addView(preview,LinearLayout.LayoutParams(-1,dp(84)))
            card.addView(label(L(if(bright) "亮色" else "暗色")+if(light==bright) "  ✓" else "",14f,if(light==bright) mint else primary).apply {gravity=android.view.Gravity.CENTER;setPadding(0,dp(12),0,dp(4))})
            themes.addView(card,LinearLayout.LayoutParams(0,-2,1f).apply {setMargins(dp(4),dp(4),dp(4),dp(20))})
        }
        body.addView(themes)
        val sizes=listOf(0.9f,1f,1.15f)
        options(L("界面字号"),listOf(L("小"),L("标准"),L("大")),sizes.indexOf(interfaceScale)) {
            preferences.edit().putFloat("interfaceScale",sizes[it]).apply();reload()
        }
        body.addView(button(L("恢复默认")) {
            preferences.edit().remove("interfaceScale").apply();reload()
        })
        body.setBackgroundColor(chromeBackground)
        body.addView(label(L("更改即时生效，仅保存在本机。"),12f,secondary))
        dialog=settingsPage(L("外观"),scroll) {settingsDialog()}
    }
    private fun applyAppearance() {
        setTheme(if(light) R.style.PocketSSHLightTheme else R.style.PocketSSHTheme)
        fun update(view:View) {
            if(view is TerminalView) return
            if(view is TextView) {
                val base=view.getTag(R.id.preference_base_size) as? Float ?: (view.textSize/resources.displayMetrics.scaledDensity).also { view.setTag(R.id.preference_base_size,it) }
                view.textSize=base*interfaceScale
                if(view is EditText) view.setHintTextColor(secondary)
                if(view is Button) view.background=surface(panel)
            }
            if(view is ViewGroup) for(i in 0 until view.childCount) update(view.getChildAt(i))
        }
        update(root);root.setBackgroundColor(chromeBackground);hostPane.setBackgroundColor(chromeBackground)
        (tabsRow.parent as View).setBackgroundColor(sidebar)
        renderHosts(); rebuildTabs();selected?.let { updateConnectionBar(it) }
        window.statusBarColor=chromeBackground;window.navigationBarColor=chromeBackground
        val flags=android.view.View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or android.view.View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility=if(light) window.decorView.systemUiVisibility or flags else window.decorView.systemUiVisibility and flags.inv()
    }
    private fun terminalSettings() {
        val form=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;setPadding(dp(20),dp(10),dp(20),dp(10)) }
        val preview=TextView(this)
        val sizeLabel=label(L("终端字号"))
        lateinit var fontButton:Button
        var sizeBar:SeekBar?=null
        fun refresh(apply:Boolean=true) {
            val family=preferences.getString("terminalFont",TerminalFonts.DEFAULT) ?: TerminalFonts.DEFAULT
            fontButton.text=L("等宽字体　　")+when(family) { TerminalFonts.SOURCE_CODE_PRO -> "Source Code Pro"; "system-monospace" -> L("系统等宽"); else -> L("中英统一等宽（Noto）") }
            preview.text=L("user@server ~ % ls -la\nDocuments  Downloads  README.md\n连接成功 · UTF-8")
            preview.textSize=preferences.getFloat("terminalSize",if(resources.configuration.smallestScreenWidthDp<600) 11f else 14f)
            preview.typeface=TerminalFonts.face(this,family)
            preview.setPadding(dp(12),dp(16),dp(12),dp(16))
            preview.setTextColor(if(light) Color.rgb(32,35,38) else Color.BLACK or 0xe5e5e5)
            preview.setBackgroundColor(if(light) Color.rgb(250,251,247) else Color.rgb(18,25,32))
            sizeLabel.text=L("终端字号：{0} sp" ,Math.round(preview.textSize/resources.displayMetrics.scaledDensity))
            sizeBar?.progress=(preview.textSize/resources.displayMetrics.scaledDensity).toInt()-7
            if(apply) for(session in sessions) session.fontSizeSp=null
            if(apply && ::terminal.isInitialized) { terminal.fontSizeSp=preview.textSize/resources.displayMetrics.scaledDensity;terminal.configureStyle(family,light) }
        }
        fontButton=button(L("等宽字体")) { choice(L("等宽字体"),arrayOf(L("中英统一等宽（Noto）"),L("系统等宽"),"Source Code Pro"),arrayOf(TerminalFonts.NOTO_CJK_MONO,"system-monospace",TerminalFonts.SOURCE_CODE_PRO),"terminalFont") { refresh() } }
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
        settingsPage(L("终端"),ScrollView(this).apply { addView(form) }) {settingsDialog()}
    }
    internal fun syncField(parent:LinearLayout,title:String,value:String,masked:Boolean=false,multiline:Boolean=false):EditText {
        val edit=field(parent,title,value,masked,multiline).apply { id=View.generateViewId(); hint=null }
        val group=edit.parent as LinearLayout
        (group.getChildAt(0) as TextView).apply {
            labelFor=edit.id
            textSize=12f*interfaceScale;setTag(R.id.preference_base_size,12f)
            setTextColor(primary);setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));setPadding(0,0,0,dp(5))
        }
        group.setPadding(0,dp(3),0,dp(8))
        edit.setPadding(dp(12),dp(8),dp(12),dp(8));edit.textSize=13f*interfaceScale
        edit.setTag(R.id.preference_base_size,13f)
        edit.background=surface(chromeBackground,8);edit.minHeight=dp(44)
        return edit
    }
    private var hideProtectedKey: Runnable? = null
    internal fun concealKey() { hideProtectedKey?.run() }

    private fun verifyKeyAccess(title: String, copy: Boolean, authorized: () -> Unit) {
        val (body, scroll) = form()
        body.addView(label(if (copy) L("验证后将 {0} 复制到剪贴板。", title)
            else L("验证后显示 {0}，30 秒后自动隐藏。", title), 13f, secondary))
        val input = field(body, L("统一加密密码"), secret = true).apply {
            isSaveEnabled = false
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            imeOptions = imeOptions or android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        }
        val prompt = AlertDialog.Builder(this).setTitle(L("验证统一加密密码"))
            .setView(scroll).setNegativeButton(L("取消"), null)
            .setPositiveButton(L(if (copy) "验证并复制" else "验证并显示"), null).create()
        securityPrompt = prompt
        prompt.window?.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        prompt.setOnDismissListener {
            input.text.clear()
            if (securityPrompt === prompt) securityPrompt = null
        }
        prompt.show()
        prompt.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            if (locked || destroyed || !prompt.isShowing) return@setOnClickListener
            val password = try { vault.unifiedPassword() } catch (_: Exception) {
                input.error = L("无法读取全局加密密码")
                return@setOnClickListener
            }
            when {
                password.isEmpty() -> input.error = L("请先设置统一加密密码，再查看或复制密钥。")
                !password.contentEquals(input.text) -> input.error = L("统一加密密码不正确")
                else -> {
                    prompt.dismiss()
                    authorized()
                }
            }
        }
    }

    internal fun protectedKeyField(parent: LinearLayout, title: String, initial: String, multiline: Boolean = false): EditText {
        val edit = syncField(parent, title, initial, true, multiline).apply {
            isSaveEnabled = false
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            imeOptions = imeOptions or android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        }
        val group = edit.parent as LinearLayout
        val caption = group.getChildAt(0) as TextView
        group.removeView(caption)
        caption.setPadding(0, 0, 0, 0)
        val row = LinearLayout(this).apply {
            gravity = android.view.Gravity.CENTER_VERTICAL
            addView(caption, LinearLayout.LayoutParams(0, -2, 1f))
        }
        group.addView(row, 0)
        fun icon(resource: Int, description: String) = ImageButton(this, null, android.R.attr.borderlessButtonStyle).apply {
            setImageResource(resource)
            contentDescription = description
            setColorFilter(secondary)
            setPadding(0, 0, 0, 0)
            scaleType = ImageView.ScaleType.CENTER
            row.addView(this, LinearLayout.LayoutParams(dp(48), dp(48)))
        }
        val eye = icon(R.drawable.ic_eye, L("显示 {0}", title))
        val copy = icon(R.drawable.ic_copy, L("复制 {0}", title))
        var revealed = false
        fun display(visible: Boolean) {
            revealed = visible
            val start = edit.selectionStart
            val end = edit.selectionEnd
            edit.setHorizontallyScrolling(!visible)
            edit.maxLines = if (multiline) 5 else if (visible) 4 else 1
            edit.transformationMethod = if (visible) null else android.text.method.PasswordTransformationMethod.getInstance()
            if (start >= 0 && end >= 0) edit.setSelection(start, end)
            eye.setImageResource(if (visible) R.drawable.ic_eye_off else R.drawable.ic_eye)
            eye.contentDescription = if (visible) L("隐藏 {0}", title) else L("显示 {0}", title)
        }
        val hide = object : Runnable {
            override fun run() {
                handler.removeCallbacks(this)
                display(false)
                if (hideProtectedKey === this) hideProtectedKey = null
            }
        }
        edit.addOnAttachStateChangeListener(object:View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view:View) {}
            override fun onViewDetachedFromWindow(view:View) { hide.run() }
        })
        eye.setOnClickListener {
            if (revealed) hide.run()
            else if (edit.text.isNotEmpty()) {
                hideProtectedKey?.run()
                verifyKeyAccess(title, false) {
                    if (edit.isShown) {
                        display(true)
                        hideProtectedKey = hide
                        handler.postDelayed(hide, 30_000)
                    }
                }
            }
        }
        copy.setOnClickListener {
            if (edit.text.isEmpty()) return@setOnClickListener
            fun copyValue() {
                if (!edit.isShown || edit.text.isEmpty()) return
                try {
                    SyncKeyClipboard.copy(this, edit.text.toString())
                    if (android.os.Build.VERSION.SDK_INT < 33) notice(L("已复制"))
                } catch (_: Exception) { notice(L("复制失败")) }
            }
            if (revealed) copyValue() else verifyKeyAccess(title, true, ::copyValue)
        }
        return edit
    }

    internal fun syncDisclosure(parent:LinearLayout,title:String,section:LinearLayout):(Boolean)->Unit {
        val arrow=ImageView(this).apply {setImageResource(R.drawable.ic_chevron);setColorFilter(secondary)}
        val header=LinearLayout(this).apply {
            gravity=android.view.Gravity.CENTER_VERTICAL;setPadding(dp(14),0,dp(14),0);background=surface(panel,12);isFocusable=true
            addView(label(title,13f).apply {setPadding(0,0,0,0);setTypeface(null,Typeface.BOLD)},LinearLayout.LayoutParams(0,-2,1f))
            addView(arrow,LinearLayout.LayoutParams(dp(18),dp(18)))
        }
        parent.addView(header,LinearLayout.LayoutParams(-1,dp(48)))
        section.setPadding(dp(14),dp(8),dp(14),dp(6));section.background=surface(panel,12)
        parent.addView(section,LinearLayout.LayoutParams(-1,-2).apply {topMargin=dp(4);bottomMargin=dp(12)})
        val expand:(Boolean)->Unit={expanded ->section.visibility=if(expanded) View.VISIBLE else View.GONE;arrow.rotation=if(expanded) 90f else 0f}
        header.setOnClickListener {expand(section.visibility!=View.VISIBLE)}
        return expand
    }
    internal fun syncProgress() = label("",12f,secondary).apply {
        setPadding(0,dp(6),0,dp(4));visibility=View.GONE
        addTextChangedListener(object:android.text.TextWatcher {
            override fun beforeTextChanged(s:CharSequence?,start:Int,count:Int,after:Int) {}
            override fun onTextChanged(s:CharSequence?,start:Int,before:Int,count:Int) {visibility=if(s.isNullOrEmpty()) View.GONE else View.VISIBLE}
            override fun afterTextChanged(s:android.text.Editable?) {}
        })
    }
    private class SyncPage(private val page:android.app.Dialog,private val actions:Map<Int,Button>,private val registerCleanup:(android.content.DialogInterface.OnDismissListener)->Unit) {
        fun getButton(which:Int):Button = actions.getValue(which)
        fun setCancelable(value:Boolean) {page.setCancelable(value)}
        fun dismiss() {page.dismiss()}
        fun setOnDismissListener(listener:android.content.DialogInterface.OnDismissListener) {registerCleanup(listener)}
    }
    private fun syncDialog(preferred:String?=null) {
        if(!vaultReady || syncBusy) {notice(L("安全存储不可用或同步正在进行"));return}
        val saved=try {vault.unifiedPassword()} catch(_:Exception) {notice(L("无法读取全局加密密码"));return}
        val (body,scroll)=form()
        body.setPadding(dp(20),0,dp(20),dp(12));body.setBackgroundColor(chromeBackground)
        body.isFocusableInTouchMode=true
        body.addView(label(L("工作区自动同步所有分组、SSH、数据库连接和便签。"),12f,secondary))
        val security=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
        val expandSecurity=syncDisclosure(body,L("加密与自动解锁"),security)
        val password=syncField(security,L("加密密码"),saved,true)
        val confirm=syncField(security,L("确认密码"),saved,true)
        security.addView(label(L("密码由 Android 安全存储保存，启动时自动读取。"),11f,secondary).apply {setPadding(0,dp(4),0,dp(8))})
        expandSecurity(saved.isEmpty())
        fun validatedPassword():String? {
            val value=password.text.toString()
            if(value.codePointCount(0,value.length)<6 || value!=confirm.text.toString()) {
                expandSecurity(true)
                confirm.error=L("密码至少 6 个字符，且两次一致");return null
            }
            return value
        }
        val tabs=LinearLayout(this)
        body.addView(tabs,0,LinearLayout.LayoutParams(-1,-2).apply {bottomMargin=dp(12)})
        fun pane()=LinearLayout(this).apply {
            orientation=LinearLayout.VERTICAL;setPadding(dp(14),dp(10),dp(14),dp(10));background=surface(panel,12)
            body.addView(this,LinearLayout.LayoutParams(-1,-2).apply {topMargin=dp(12)})
        }
        val s3=pane()
        val drive=pane()
        val container=LinearLayout(this).apply {orientation=LinearLayout.VERTICAL}
        container.addView(scroll,LinearLayout.LayoutParams(-1,0,1f))
        val actions=LinearLayout(this).apply {gravity=android.view.Gravity.CENTER_VERTICAL;setPadding(dp(16),dp(8),dp(16),dp(8));setBackgroundColor(sidebar)}
        val testButton=button(L("测试连接")) {}
        val syncButton=button(L("立即同步")) {}.apply {
            background=surface(mint,12);setTextColor(if(light) Color.WHITE else chromeBackground)
        }
        actions.addView(testButton,LinearLayout.LayoutParams(0,dp(48),1f).apply {rightMargin=dp(6)})
        actions.addView(syncButton,LinearLayout.LayoutParams(0,dp(48),1f).apply {leftMargin=dp(6)})
        container.addView(actions)
        val page=settingsPage(L("同步"),container,canClose={ !syncBusy }) {settingsDialog()}
        val dialog=SyncPage(page,mapOf(AlertDialog.BUTTON_NEUTRAL to testButton,AlertDialog.BUTTON_POSITIVE to syncButton)) {listener ->
            settingsPageCleanup={listener.onDismiss(page)}
        }
        val s3Action=s3SyncPane(s3,body,dialog,::validatedPassword)
        val connected=try {oneDrive.connected()} catch(_:Exception) {false}
        val driveAction=oneDrivePane(drive,body,dialog,connected,::validatedPassword)
        fun select(useDrive:Boolean) {
            hideProtectedKey?.run()
            drive.visibility=if(useDrive) View.VISIBLE else View.GONE
            s3.visibility=if(useDrive) View.GONE else View.VISIBLE
            for(i in 0 until tabs.childCount) {
                val tab=tabs.getChildAt(i) as Button
                val active=(i==1)==useDrive
                tab.isSelected=active
                tab.background=surface(if(active) mint else panel)
                tab.setTextColor(if(active) {if(light) Color.WHITE else chromeBackground} else primary)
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
            hideProtectedKey?.run()
            password.text.clear();confirm.text.clear()
            fun clearInputs(view:View) {
                if(view is EditText) view.text.clear()
                if(view is ViewGroup) for(i in 0 until view.childCount) clearInputs(view.getChildAt(i))
            }
            clearInputs(s3)
        }
    }
    private fun oneDrivePane(form:LinearLayout,body:LinearLayout,dialog:SyncPage,connected:Boolean,password:()->String?):(Boolean)->Unit {
        form.addView(label(if(connected) L("已连接 OneDrive · Microsoft 个人账户") else L("尚未登录 OneDrive"),14f).apply {setTypeface(null,Typeface.BOLD);setPadding(0,dp(2),0,dp(8))})
        form.addView(label(L("资料在本机加密后上传，仅访问 PocketSSH 应用目录。"),12f,secondary).apply {setPadding(0,0,0,dp(12))})
        val progress=syncProgress()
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
            if(!test && editors.any { !it.canSync }) { progress.text=L("同步前请先关闭便签标签");return }
            val secret=password() ?: return
            syncBusy=true;setFormEnabled(body,false);dialog.setCancelable(false)
            for(which in listOf(AlertDialog.BUTTON_NEUTRAL,AlertDialog.BUTTON_POSITIVE)) dialog.getButton(which).isEnabled=false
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
                                check(vaultReady);oneDrive.saveSuccess(result,secret);readWorkspace();syncCaption=L("已同步");hosts=result.getJSONArray("hosts");refreshWorkspaceRows()
                                progress.text=L("加密同步完成，已启用自动同步。");Toast.makeText(this,L("同步成功"),Toast.LENGTH_SHORT).show()
                            } else progress.text=L("连接成功；上传权限将在完整同步时验证。")
                        } catch(_:Exception) {progress.text=L("本机保存失败，请重试")}
                        syncBusy=false;setFormEnabled(body,true);dialog.setCancelable(true)
                        for(which in listOf(AlertDialog.BUTTON_NEUTRAL,AlertDialog.BUTTON_POSITIVE)) dialog.getButton(which).isEnabled=true
                        if(exitRequested) {exitRequested=false;finish()}
                    }
                }
            }
        }
        return { test -> run(test) }
    }
    override fun onNewIntent(intent:android.content.Intent) {
        super.onNewIntent(intent);setIntent(intent)
        if (!locked && workspaceStarted && intent.data?.scheme=="msauth") handleOneDriveCallback(intent.data.toString())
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
    private fun s3SyncPane(form:LinearLayout,body:LinearLayout,dialog:SyncPage,password:()->String?):((Boolean)->Unit)? {
        val config=try { JSONObject(vault.read("s3.v1") ?: "{}") } catch(_:Exception) {
            form.addView(label(L("无法读取 S3 安全配置")));return null
        }
        val endpoint=syncField(form,L("服务地址"),config.optString("endpoint"))
        endpoint.hint=L("包含 Bucket 的 HTTPS 地址")
        val region=syncField(form,"Region",config.optString("region"))
        val prefix=syncField(form,L("目录前缀"),config.optString("prefix","PocketSSH"))
        val access=protectedKeyField(form,"Access Key",config.optString("accessKey"))
        val secret=protectedKeyField(form,"Secret Key",config.optString("secretKey"))
        val advanced=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL }
        val expandAdvanced=syncDisclosure(form,L("高级设置"),advanced)
        val bucket=syncField(advanced,"Bucket",config.optString("bucket"))
        expandAdvanced(false)
        val savedAuto=try { JSONObject(vault.read("autosync.v1") ?: "{}") } catch(_:Exception) { JSONObject() }
        advanced.addView(button(L("使用 Cloudflare R2")) {
            region.setText("auto")
            notice(L("R2 地址：https://<账户 ID>.r2.cloudflarestorage.com/<桶名>。使用仅限该私有桶的对象读写密钥。"))
        })
        val progress=syncProgress();form.addView(progress)
        fun run(test:Boolean) {
            if(syncBusy) { progress.text=L("同步正在进行，请稍后重试");return }
            if(!test && editors.any { !it.canSync }) { progress.text=L("同步前请先关闭便签标签");return }
            val globalPassword=password() ?: return
            val settings=JSONObject().put("endpoint",endpoint.text.toString().trim()).put("region",region.text.toString().trim()).put("accessKey",access.text.toString().trim()).put("secretKey",secret.text.toString()).put("prefix",prefix.text.toString().trim()).put("bucket",bucket.text.toString().trim())
            val action=request(if(test) "s3_test" else "sync").put("config",settings).put("password",globalPassword).put("hosts",JSONArray(hosts.toString()))
            for(which in listOf(AlertDialog.BUTTON_NEUTRAL,AlertDialog.BUTTON_POSITIVE)) dialog.getButton(which).isEnabled=false
            setFormEnabled(body,false)
            dialog.setCancelable(false);progress.text=if(test) L("验证存储连接…") else L("读取、解密并合并资料…")
            syncBusy=true
            workers.execute {
                val result=try {
                    syncer.run(action,savedAuto.takeIf { it.optJSONObject("config")?.toString()==settings.toString() })
                } catch(e:Exception) { JSONObject().put("failure",e.message ?: L("同步失败")) }
                runOnUiThread {
                    if(!destroyed) {
                        try {
                            if(result.has("failure")) progress.text=Localization.message(result.optString("failure")) else {
                                if(test) vault.write("s3.v1",settings.toString())
                                else {
                                    val settingsRecord = JSONObject().put("config",settings).put("password",globalPassword)
                                    saveS3Success(result,settingsRecord,mapOf("s3.v1" to settings.toString(),
                                        "sync-provider.v1" to "s3","sync-password.v1" to globalPassword))
                                    refreshWorkspaceRows()
                                }
                                progress.text=if(test) L("连接成功，上传权限将在同步时验证") else L("加密同步完成，本机资料已保存")
                                if(!test) Toast.makeText(this,L("同步成功"),Toast.LENGTH_SHORT).show()
                            }
                        } catch(_:Exception) { progress.text=L("保存安全存储失败，已有资料保留，可重试") }
                        for(which in listOf(AlertDialog.BUTTON_NEUTRAL,AlertDialog.BUTTON_POSITIVE)) dialog.getButton(which).isEnabled=true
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
        if (requestCode == 93) {
            if (resultCode == RESULT_OK) {
                appLock = runCatching { AppLock(vault) }.getOrNull()
                locked = appLock == null
            }
            return
        }
        if (locked) pendingResult = { receiveResult(requestCode, resultCode, data) }
        else receiveResult(requestCode, resultCode, data)
    }
    private fun receiveResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if(requestCode==82) { if(resultCode==RESULT_OK) data?.data?.let { imageRecipient?.importImage(it) };imageRecipient=null;return }
        if(authenticators.result(requestCode,resultCode,data)) return
        if(postgres.exportResult(requestCode,resultCode,data)) return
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
        if (workspaceStarted && !locked) adaptWorkspace()
    }
    private fun adaptWorkspace() {
        if(layoutWide==wide) return
        layoutWide=wide
        (hostNavigation.parent as View).visibility=if(wide) View.GONE else View.VISIBLE
        hostPane.layoutParams=LinearLayout.LayoutParams(if(wide) dp(248) else -1,-1)
        root.requestApplyInsets()
        renderHosts()
        if(pages.current!=null || wide) resumePage() else showHosts()
    }
    // Android 13+ uses the dispatcher above; this override serves Android 8–12.
    @android.annotation.SuppressLint("GestureBackNavigation")
    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onBackPressed() { navigateBack() }
    private fun navigateBack() {
        if (locked) { moveTaskToBack(true); return }
        val editor=pages.current?.editor
        if(editor!=null && (wide || hostPane.visibility==View.GONE)) editor.back {
            if(pages.current?.editor===editor) {
                if(wide) requestWorkspaceExit() else showHosts()
            }
        }
        else if(hostPane.visibility==View.GONE) showHosts()
        else requestWorkspaceExit()
    }
    private fun requestWorkspaceExit() {
        if(pages.items.any { it.ssh?.closed==false || it.icon==R.drawable.ic_database }) AlertDialog.Builder(this).setTitle(L("退出 PocketSSH？"))
            .setMessage(L("退出将断开连接，未保存的 SQL 将丢失。")).setNegativeButton(L("取消"),null)
            .setPositiveButton(L("退出")) { _,_-> finish() }.show()
        else finish()
    }
    override fun finish() {
        if(!workspaceStarted || exitReady || !vaultReady || destroyed) { super.finish();return }
        if(syncBusy) { exitRequested=true;showQuitProgress();return }
        if(editors.all { it.save() }) automaticSync(true)
    }
    private fun saveS3Success(result:JSONObject, config:JSONObject, extra:Map<String,String> = emptyMap()) {
        check(vaultReady)
        val next = result.getJSONArray("hosts")
        val updates = workspaceUpdates(result,config) + extra + mapOf(
            "hosts.v1" to next.toString(),
            "autosync.v1" to config.toString())
        vault.writeAll(updates)
        readWorkspace()
        syncCaption=L("已同步")
        hosts = next
    }

    private fun automaticSync(onExit:Boolean) {
        pendingSync=false
        handler.removeCallbacks(deferredSync)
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
            .put("hosts",JSONArray(hosts.toString())) }
            catch(_:Exception) { automaticFailure(L("自动同步配置无效，原资料已保留"),onExit);return }
        syncBusy=true
        if(onExit) showQuitProgress() else syncCaption=L("同步中…")
        workers.execute {
            val result=try { if(isOneDrive) oneDrive.sync(action,true) else syncer.run(action,saved) } catch(e:Exception) { JSONObject().put("failure",e.message ?: L("自动同步失败")) }
            runOnUiThread {
                if(!destroyed) {
                    var failure:String?=null
                    try {
                        if(result.has("failure")) failure=result.optString("failure")
                        else {
                            if(isOneDrive) {check(vaultReady);oneDrive.saveSuccess(result,saved.getString("password"));readWorkspace();hosts=result.getJSONArray("hosts")}
                            else saveS3Success(result,saved)
                            refreshWorkspaceRows() }
                    } catch(_:Exception) { failure=L("本机资料保存失败，原资料已保留") }
                    syncBusy=false
                    syncCaption=if(failure==null) L("已同步") else L("同步失败")
                    if(onExit) hideQuitProgress()
                    if(onExit && failure!=null) {
                        AlertDialog.Builder(this).setTitle(L("退出同步失败")).setMessage(Localization.message(failure ?: ""))
                            .setNegativeButton(L("取消退出"),null).setPositiveButton(L("仍然退出")) { _,_->exitReady=true;finish() }.show()
                    } else if(onExit) { exitReady=true;finish() }
                    else { if(failure!=null) notice(L("同步失败：")+Localization.message(failure));if(exitRequested) { exitRequested=false;finish() } }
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
    override fun onRequestPermissionsResult(requestCode:Int,permissions:Array<out String>,grantResults:IntArray) {
        super.onRequestPermissionsResult(requestCode,permissions,grantResults)
        if(requestCode==84 && !locked && !destroyed) authenticators.cameraPermissionResult()
    }

    override fun onResume() {
        super.onResume()
        if (locked) {
            startActivityForResult(android.content.Intent(this, UnlockActivity::class.java), 93)
            return
        }
        curtain?.dismiss()
        curtain = null
        if (!workspaceStarted) startWorkspace()
        else if (intent.data?.scheme == "msauth") handleOneDriveCallback(intent.data.toString())
        adaptWorkspace()
        scheduleNotePage()
        val result = pendingResult
        pendingResult = null
        result?.invoke()
    }

    override fun onStop() {
        clearNotePage()
        securityPrompt?.dismiss()
        appLock?.cancel()
        if (!isFinishing && appLock?.enabled != false) {
            locked = true
            if (workspaceStarted && curtain == null) {
                curtain = android.app.Dialog(this, if (light) R.style.PocketSSHLightTheme else R.style.PocketSSHTheme).apply {
                    setCancelable(false)
                    setContentView(View(this@MainActivity).apply { setBackgroundColor(chromeBackground) })
                    window?.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
                    show()
                }
            }
        }
        super.onStop()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) SyncKeyClipboard.clearExpired(this)
    }

    override fun onPause() {
        authenticators.pauseScanner()
        hideProtectedKey?.run()
        editors.forEach { it.save() }
        super.onPause()
    }
    override fun onDestroy() {
        clearNotePage()
        curtain?.dismiss()
        appLock?.cancel()
        handler.removeCallbacks(deferredSync);editors.forEach { it.dispose() }
        hideQuitProgress()
        zmodem.destroy()
        authenticators.destroy()
        postgres.destroy()
        destroyed=true;handler.removeCallbacksAndMessages(null)
        for(session in sessions) try { core(request("close",session.handle)) } catch(_:Exception) {}
        polling.shutdownNow();workers.shutdownNow();super.onDestroy()
    }
}
