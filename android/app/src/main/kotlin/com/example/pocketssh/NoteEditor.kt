package com.example.pocketssh

import android.app.Activity
import android.content.*
import android.net.Uri
import android.os.*
import android.view.*
import android.webkit.*
import android.widget.*
import org.json.*
import java.io.ByteArrayInputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

// A fresh, single-use page. Only the active editor can resolve attachments.
internal class NotePage(private val owner:Activity, private val light:Boolean) {
    val paper=if(light) android.graphics.Color.WHITE else 0xff121920.toInt()
    val web=WebView(owner)
    private val origin="https://appassets.androidplatform.net/"
    private val handler=Handler(Looper.getMainLooper())
    private var receive:((String,String)->Unit)?=null
    @Volatile private var attachment:((String)->Pair<NoteImages,String>?)?=null
    private var prepared=false
    private var disposed=false

    inner class Bridge {
        @JavascriptInterface fun send(type:String,value:String) {
            handler.post {
                if(disposed) return@post
                val target=receive
                if(target!=null) target(type,value)
                else if(type=="ready") {
                    web.evaluateJavascript("notes.prepare()",null)
                    prepared=true
                }
            }
        }
    }
    private val client=object:WebViewClient() {
        override fun shouldOverrideUrlLoading(view:WebView,request:WebResourceRequest)=true
        override fun shouldInterceptRequest(view:WebView,request:WebResourceRequest):WebResourceResponse? {
            val url=request.url.toString()
            fun blocked()=WebResourceResponse("text/plain","utf-8",ByteArrayInputStream(byteArrayOf()))
            if(!url.startsWith(origin)) return if(request.url.scheme=="https" && !request.isForMainFrame) null else blocked()
            return try {
                when(val path=url.removePrefix(origin)) {
                    "index.html" -> {
                        val page=owner.assets.open(path).bufferedReader().use { it.readText() }
                            .replace("<html>",if(light) """<html class="light">""" else "<html>")
                            .replace("<body>","""<body class="phone ime-closed" style="background:var(--paper)">""")
                            .replace("<head>","""<head><meta name="viewport" content="width=device-width, initial-scale=1">""")
                        WebResourceResponse("text/html","utf-8",page.byteInputStream())
                    }
                    "editor.css" -> WebResourceResponse("text/css","utf-8",owner.assets.open(path))
                    "editor.js" -> {
                        val bridge="window.webkit={messageHandlers:{note:{postMessage:({type,value})=>PocketAndroid.send(type,String(value))}}};\n"
                        WebResourceResponse("application/javascript","utf-8",java.io.SequenceInputStream(bridge.byteInputStream(),owner.assets.open(path)))
                    }
                    else -> {
                        if(!path.startsWith("images/")) return blocked()
                        val id=path.removePrefix("images/")
                        val (images,key)=attachment?.invoke(id) ?: return blocked()
                        val bytes=images.load(id,key)
                        WebResourceResponse(images.type(bytes),null,bytes.inputStream())
                    }
                }
            } catch(_:Exception) { blocked() }
        }
    }
    init {
        // Reserve the final layout without exposing the empty standby document.
        web.setBackgroundColor(paper)
        web.visibility=View.INVISIBLE
        web.settings.apply { allowFileAccess=false;allowContentAccess=false;cacheMode=WebSettings.LOAD_NO_CACHE;javaScriptEnabled=true }
        web.addJavascriptInterface(Bridge(),"PocketAndroid")
        web.webViewClient=client
        web.loadUrl(origin+"index.html")
    }
    fun bind(resolve:(String)->Pair<NoteImages,String>?,listener:(String,String)->Unit) {
        check(receive==null && !disposed)
        attachment=resolve
        receive=listener
        if(prepared) listener("ready","true")
    }
    fun showDocument(script:String,onFailure:()->Unit) {
        web.evaluateJavascript("$script;true") { result ->
            if(disposed) return@evaluateJavascript
            if(result!="true") {
                onFailure()
                return@evaluateJavascript
            }
            // A preloaded page can be bound before showPage attaches its view.
            // Wait for the compositor, not just the JavaScript completion.
            web.post {
                if(disposed) return@post
                val reveal=Runnable { if(!disposed) web.visibility=View.VISIBLE }
                // A tab detached mid-frame may not receive its callback.
                handler.postDelayed(reveal,1000)
                web.postVisualStateCallback(1L,object:WebView.VisualStateCallback() {
                    override fun onComplete(requestId:Long) {
                        handler.removeCallbacks(reveal)
                        reveal.run()
                    }
                })
            }
        }
    }
    fun destroy() {
        disposed=true
        receive=null
        attachment=null
        handler.removeCallbacksAndMessages(null)
        (web.parent as? ViewGroup)?.removeView(web)
        web.removeJavascriptInterface("PocketAndroid")
        web.destroy()
    }
}

internal class NoteEditor(
    private val owner:Activity,private var note:JSONObject,private val images:NoteImages,
    private val page:NotePage,private val existing:Map<String,String>,private val light:Boolean,
    private val commit:(JSONObject)->Unit,private val picking:(NoteEditor)->Unit,private val closed:()->Unit
) {
    val id = note.getString("id")
    private val web=page.web
    private val handler=Handler(Looper.getMainLooper())
    private val worker=Executors.newSingleThreadExecutor()
    private val keys=ConcurrentHashMap<String,String>()
    private val undo=linkedMapOf<String,ByteArray>()
    private var draft=note.getString("text")
    private var dirty=false
    val canSync get() = !dirty && imports==0
    private var imports=0
    fun rename(title:String) { note.put("title",title) }
    private var disposed=false
    private var ready=false
    private var mode="live"
    private val autosave=Runnable { save() }
    private fun toast(text:String)=Toast.makeText(owner,text,Toast.LENGTH_SHORT).show()
    private fun js(script:String) { if(!disposed) web.evaluateJavascript(script,null) }
    private fun options()=JSONObject().put("mode",mode).put("size",1).put("light",light).put("font","monospace")
        .put("phrases",JSONObject().put("Find",L("查找")).put("Replace",L("替换")).put("replace",L("替换"))
            .put("replace all",L("全部替换")).put("previous",L("上一个匹配项")).put("next",L("下一个匹配项")).put("close",L("关闭"))).put("labels",JSONObject().put("copy",L("复制")).put("copied",L("已复制"))
            .put("image",L("图片")).put("load",L("加载图片")).put("placeholder",L("开始编写 Markdown…"))
            .put("keyboard",L("收起键盘或面板"))
            .put("textStyle",L("文字格式"))
            .put("paragraphStyle",L("段落格式"))
            .put("insert",L("插入"))
            .put("insertLink",L("插入链接"))
            .put("indent",L("增加列表缩进"))
            .put("outdent",L("减少列表缩进"))
            .put("undo",L("撤销"))
            .put("redo",L("重做"))
            .put("clear",L("清除格式"))
            .put("outline",L("文档大纲"))
            .put("closeOutline",L("关闭大纲"))
            .put("noHeadings",L("本文档没有标题"))
            .put("heading",L("标题"))
            .put("paragraph",L("正文"))
            .put("bold",L("粗体"))
            .put("italic",L("斜体"))
            .put("strike",L("删除线"))
            .put("inline",L("行内代码"))
            .put("list",L("无序列表"))
            .put("ordered",L("有序列表"))
            .put("task",L("任务列表"))
            .put("pickImage",L("插入图片"))
            .put("table",L("插入表格"))
            .put("align",L("对齐表格"))
            .put("quote",L("引用"))
            .put("code",L("代码块"))
            .put("rule",L("插入水平线"))
            .put("find",L("查找和替换"))
            .put("save",L("保存"))
            .put("select",L("选择整张表格"))
            .put("row",L("选择整行"))
            .put("col",L("选择整列"))
            .put("addRow",L("下方插入行"))
            .put("addCol",L("右侧插入列"))
            .put("delRow",L("删除当前行"))
            .put("delCol",L("删除当前列"))
            .put("fit",L("适应页面宽度"))
            .put("remove",L("删除表格"))
            .put("link",L("链接")))
    private val summary=TextView(owner)
    private val header=LinearLayout(owner)
    private var keyboardVisible=false
    private var toolsVisible=false
    private var saveFailed=false

    private fun updateKeyboardState() {
        if(ready) js("document.body.classList.toggle('ime-closed',${!keyboardVisible})")
    }
    private fun updateChrome() {
        val compact=keyboardVisible || toolsVisible
        header.visibility=if(compact) View.GONE else View.VISIBLE
        summary.visibility=if(compact && !saveFailed) View.GONE else View.VISIBLE
    }
    private fun showStatus(failed:Boolean=false) {
        saveFailed=failed
        updateChrome()
        val time=note.optDouble("modified",Double.NaN)
        val state=when {
            failed -> L("保存失败")
            dirty -> L("未保存")
            time.isFinite() -> L("本机已保存")+" "+android.text.format.DateFormat.getTimeFormat(owner)
                .format(java.util.Date(((time+978307200)*1000).toLong()))
            else -> L("本机已保存")
        }
        summary.text=L("{0} 字",draft.codePointCount(0,draft.length))+"  ·  "+state
    }
    private fun update(text:String) {
        draft=text
        dirty=text!=note.getString("text")
        handler.removeCallbacks(autosave)
        showStatus()
        if(dirty) handler.postDelayed(autosave,1000)
    }
    fun save():Boolean {
        if(!dirty) return true
        if(draft.toByteArray().size>2*1024*1024) { showStatus(true);toast(L("单条便签超过 2 MiB，未同步"));return false }
        return try {
            val next=JSONObject(note.toString()).put("text",draft).touch()
            val refs=references(draft)
            val attached=JSONObject()
            refs.forEach { id->
                val key=keys[id] ?: existing[id] ?: error("image")
                undo[id]?.let { images.cache(id,key,it) }
                if(!images.present(id) && existing[id]!=key) error("image")
                attached.put(id,key)
            }
            if(refs.isEmpty()) next.remove("attachmentKeys") else next.put("attachmentKeys",attached)
            val removed=references(note.getString("text")) - refs
            for(id in removed) {
                val key=keys.getValue(id)
                if(images.present(id)) undo[id]=images.encrypted(id,key)
                while(undo.values.sumOf { it.size }>32*1024*1024) undo.remove(undo.keys.first())
            }
            commit(next)
            refs.forEach { undo.remove(it) }
            note=next;dirty=false;showStatus()
            true
        } catch(_:Exception) { showStatus(true);toast(L("便签保存失败"));false }
    }
    fun back(leave: () -> Unit) {
        if (!ready) { leave(); return }
        web.evaluateJavascript("window.notes.back()") { handled ->
            if (!disposed && handled != "true") leave()
        }
    }
    fun finish() {
        if (!ready) { closed(); return }
        web.evaluateJavascript("window.notes.snapshot().text") { raw ->
            if(disposed) return@evaluateJavascript
            val text=runCatching { JSONTokener(raw).nextValue() as String }.getOrNull()
            if(text==null) { toast(L("便签保存失败"));return@evaluateJavascript }
            update(text)
            if(save()) closed()
        }
    }
    fun importImage(uri:Uri)=insert {
        require(uri.scheme=="content")
        owner.contentResolver.openInputStream(uri)!!.use { input ->
            val output=java.io.ByteArrayOutputStream()
            val buffer=ByteArray(8192)
            while(true) {
                val n=input.read(buffer)
                if(n<0) break
                require(output.size()+n<=IMAGE_LIMIT)
                output.write(buffer,0,n)
            }
            output.toByteArray()
        }
    }
    private fun insert(load:()->ByteArray) {
        imports++
        worker.execute {
            val result=runCatching { images.insert(load(),existing+keys) }
            handler.post {
                imports--
                if(!disposed) result.onSuccess { (id,key) ->
                    keys[id]=key
                    js("notes.image('$id')")
                }.onFailure { toast(L("请选择有效图片，单张不超过 16 MiB")) }
            }
        }
    }
    private fun receive(type:String,value:String) {
        if(disposed) return
        when(type) {
            "ready" -> if(!ready) {
                val start=options().put("text",draft).put("position",JSONArray(listOf(0,0,0)))
                page.showDocument("document.body.classList.toggle('ime-closed',${!keyboardVisible});notes.start($start)") {
                    ready=false
                    toast(L("编辑器加载失败"))
                }
                ready=true
            }
            "edit" -> update(value)
            "save" -> save()
            "noteTools" -> {
                toolsVisible=value=="true"
                updateChrome()
            }
            "hideKeyboard" -> (owner.getSystemService(Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager)
                .hideSoftInputFromWindow(web.windowToken,0)
            "copy" -> (owner.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                .setPrimaryClip(ClipData.newPlainText("Markdown",value))
            "link" -> if(Uri.parse(value).scheme in listOf("https","http"))
                runCatching { owner.startActivity(Intent(Intent.ACTION_VIEW,Uri.parse(value))) }
            "pickImage" -> if(ready) {
                picking(this@NoteEditor)
                owner.startActivityForResult(
                Intent(Intent.ACTION_OPEN_DOCUMENT).apply { this.type="image/*";addCategory(Intent.CATEGORY_OPENABLE) },82)
            }
            "image" -> insert { decode(value) }
            "tableError" -> toast(L("请将光标放在可编辑的表格单元格中"))
            "imageError" -> toast(L("请选择有效图片，单张不超过 16 MiB"))
        }
    }
    fun createPage(): View {
        for(id in references(draft)) keys[id]=existing.getValue(id)
        val root=LinearLayout(owner).apply { orientation=LinearLayout.VERTICAL }
        fun dp(value:Int)=(value*owner.resources.displayMetrics.density).toInt()
        val ink=if(light) 0xff202326.toInt() else 0xffe6e6e6.toInt()
        root.setBackgroundColor(page.paper)
        header.gravity=Gravity.CENTER_VERTICAL
        val modes=linkedMapOf("live" to L("实时编辑"), "source" to L("源码"))
        val modeButton=Button(owner,null,android.R.attr.borderlessButtonStyle).apply {
            isAllCaps=false
            textSize=14f
            setTextColor(ink)
            gravity=Gravity.START or Gravity.CENTER_VERTICAL
            setPadding(dp(16),0,dp(16),0)
        }
        fun selectMode(id:String) {
            mode=id
            modeButton.text=modes.getValue(id)+"  ▾"
            modeButton.contentDescription=modes.getValue(id)
            if(ready) js("notes.configure("+options()+")")
        }
        selectMode(mode)
        modeButton.setOnClickListener { anchor ->
            PopupMenu(owner,anchor).apply {
                for((id,title) in modes) {
                    menu.add(title).apply { isCheckable=true;isChecked=mode==id }
                        .setOnMenuItemClickListener {
                            selectMode(id)
                            true
                        }
                }
            }.show()
        }
        header.addView(modeButton,LinearLayout.LayoutParams(-2,dp(48)))
        header.addView(Space(owner),LinearLayout.LayoutParams(0,1,1f))
        header.addView(ImageButton(owner,null,android.R.attr.borderlessButtonStyle).apply {
            setImageResource(R.drawable.ic_search)
            setColorFilter(ink)
            contentDescription=L("查找")
            setOnClickListener {
                if(ready) {
                    web.requestFocus()
                    js("notes.command('find')")
                }
            }
        },LinearLayout.LayoutParams(dp(48),dp(48)))
        header.addView(Button(owner,null,android.R.attr.borderlessButtonStyle).apply {
            text="⋯";textSize=22f;setTextColor(ink);setPadding(0,0,0,0)
            contentDescription=L("更多操作")
            setOnClickListener { anchor ->
                PopupMenu(owner,anchor).apply {
                    menu.add(L("保存")).setOnMenuItemClickListener {
                        if(ready) js("notes.command('save')")
                        true
                    }
                }.show()
            }
        },LinearLayout.LayoutParams(dp(48),dp(48)))
        summary.apply {
            textSize=12f
            setTextColor(if(light) 0xff606372.toInt() else 0xffa4afbf.toInt())
            setPadding(dp(16),dp(4),dp(16),dp(5))
            maxLines=1
            ellipsize=android.text.TextUtils.TruncateAt.END
        }
        showStatus()
        root.setOnApplyWindowInsetsListener { _,insets ->
            @Suppress("DEPRECATION")
            val visible=if(Build.VERSION.SDK_INT>=30) insets.isVisible(WindowInsets.Type.ime())
                else insets.systemWindowInsetBottom>dp(100)
            // Ignore the previous page's keyboard while it is closing.
            val editing=visible && (web.hasFocus() || keyboardVisible)
            if(editing!=keyboardVisible) {
                keyboardVisible=editing
                updateKeyboardState()
                updateChrome()
            }
            insets
        }
        root.addView(header);root.addView(web,LinearLayout.LayoutParams(-1,0,1f))
        root.addView(summary,LinearLayout.LayoutParams(-1,-2))
        page.bind({ id->keys[id]?.let { images to it } },::receive)
        return root
    }
    fun dispose() {
        if(disposed) return
        disposed=true;handler.removeCallbacksAndMessages(null);worker.shutdownNow()
        page.destroy()
    }
}
