package com.example.pocketssh

import android.app.Activity
import android.app.Dialog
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

internal class NoteEditor(
    private val owner:Activity,private var note:JSONObject,private val images:NoteImages,
    private val existing:Map<String,String>,private val light:Boolean,
    private val commit:(JSONObject)->Unit,private val closed:(Boolean)->Unit
) {
    private val dialog=Dialog(owner,if(light) R.style.PocketSSHLightTheme else R.style.PocketSSHTheme)
    private val web=WebView(owner)
    private val handler=Handler(Looper.getMainLooper())
    private val worker=Executors.newSingleThreadExecutor()
    private val keys=ConcurrentHashMap<String,String>()
    private val undo=linkedMapOf<String,ByteArray>()
    private var draft=note.getString("text")
    private var dirty=false
    private var changed=false
    private var disposed=false
    private var ready=false
    private var mode="live"
    private val origin="https://appassets.androidplatform.net/"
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
    private fun showStatus(failed:Boolean=false) {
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
            note=next;dirty=false;changed=true;showStatus()
            true
        } catch(_:Exception) { showStatus(true);toast(L("便签保存失败"));false }
    }
    private fun back() {
        if(!ready) { finish();return }
        web.evaluateJavascript("window.notes.back()") { handled ->
            if(!disposed && handled!="true") finish()
        }
    }
    private fun finish() {
        if(!ready) { dialog.dismiss();return }
        web.evaluateJavascript("window.notes.snapshot().text") { raw ->
            if(disposed) return@evaluateJavascript
            val text=runCatching { JSONTokener(raw).nextValue() as String }.getOrNull()
            if(text==null) { toast(L("便签保存失败"));return@evaluateJavascript }
            update(text)
            if(save()) dialog.dismiss()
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
        worker.execute {
            val result=runCatching { images.insert(load(),existing+keys) }
            handler.post {
                if(!disposed) result.onSuccess { (id,key) ->
                    keys[id]=key
                    js("notes.image('$id')")
                }.onFailure { toast(L("请选择有效图片，单张不超过 16 MiB")) }
            }
        }
    }
    inner class Bridge {
        @JavascriptInterface fun send(type:String,value:String) {
            handler.post {
                if(disposed) return@post
                when(type) {
                    "ready" -> if(!ready) {
                        val start=options().put("text",draft).put("position",JSONArray(listOf(0,0,0)))
                        js("notes.start($start)")
                        ready=true
                    }
                    "edit" -> update(value)
                    "save" -> save()
                    "hideKeyboard" -> (owner.getSystemService(Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager)
                        .hideSoftInputFromWindow(web.windowToken,0)
                    "copy" -> (owner.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                        .setPrimaryClip(ClipData.newPlainText("Markdown",value))
                    "link" -> if(Uri.parse(value).scheme in listOf("https","http"))
                        runCatching { owner.startActivity(Intent(Intent.ACTION_VIEW,Uri.parse(value))) }
                    "pickImage" -> if(ready && mode!="read") owner.startActivityForResult(
                        Intent(Intent.ACTION_OPEN_DOCUMENT).apply { this.type="image/*";addCategory(Intent.CATEGORY_OPENABLE) },82)
                    "image" -> insert { decode(value) }
                    "tableError" -> toast(L("请将光标放在可编辑的表格单元格中"))
                    "imageError" -> toast(L("请选择有效图片，单张不超过 16 MiB"))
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
                        val bytes=images.load(id,keys[id] ?: return blocked())
                        WebResourceResponse(images.type(bytes),null,bytes.inputStream())
                    }
                }
            } catch(_:Exception) { blocked() }
        }
    }
    fun show() {
        for(id in references(draft)) keys[id]=existing.getValue(id)
        val root=LinearLayout(owner).apply { orientation=LinearLayout.VERTICAL;setBackgroundColor(if(light) 0xfffafbf7.toInt() else 0xff121920.toInt()) }
        fun dp(value:Int)=(value*owner.resources.displayMetrics.density).toInt()
        val header=LinearLayout(owner).apply {
            gravity=Gravity.CENTER_VERTICAL;minimumHeight=dp(56)
            setBackgroundColor(if(light) 0xffffffff.toInt() else 0xff121920.toInt())
        }
        val ink=if(light) 0xff202326.toInt() else 0xffe6e6e6.toInt()
        fun button(title:String,run:(View)->Unit)=Button(owner).apply {
            text=title;isAllCaps=false;setTextColor(ink);background=null;minWidth=dp(52);minimumWidth=dp(52)
            setPadding(dp(8),0,dp(8),0);setOnClickListener(run)
        }
        header.addView(button("‹") { finish() }.apply {
            contentDescription=L("返回");textSize=32f;includeFontPadding=false
            layoutParams=LinearLayout.LayoutParams(dp(52),dp(52))
        })
        val title=LinearLayout(owner).apply { orientation=LinearLayout.VERTICAL;gravity=Gravity.CENTER }
        title.addView(TextView(owner).apply {
            text=note.getString("title");setTextColor(ink);textSize=17f;maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END
        })
        title.addView(summary.apply {
            textSize=11f;maxLines=1;ellipsize=android.text.TextUtils.TruncateAt.END
            setTextColor(if(light) 0xff707580.toInt() else 0xffa4afbf.toInt())
        })
        showStatus()
        header.addView(title,LinearLayout.LayoutParams(0,-2,1f))
        val menuButton=button("⋯") { anchor ->
            PopupMenu(owner,anchor).apply {
                for((id,title) in listOf("live" to L("实时编辑"),"source" to L("源码"),"split" to L("分栏"),"read" to L("阅读"))) {
                    menu.add(title).apply { isCheckable=true;isChecked=mode==id }.setOnMenuItemClickListener {
                        mode=id;anchor.contentDescription=title
                        if(ready) js("notes.configure("+options()+")")
                        true
                    }
                }
                for((id,caption) in listOf("find" to L("查找"),"save" to L("保存"))) {
                    if(mode=="read" && id=="save") continue
                    menu.add(caption).setOnMenuItemClickListener { if(ready) js("notes.command('$id')");true }
                }
            }.show()
        }.apply {
            contentDescription=L("实时编辑");textSize=23f
            layoutParams=LinearLayout.LayoutParams(dp(52),dp(52))
        }
        title.setOnClickListener { menuButton.performClick() }
        header.addView(menuButton)
        web.settings.apply { allowFileAccess=false;allowContentAccess=false;cacheMode=WebSettings.LOAD_NO_CACHE;javaScriptEnabled=true }
        web.addJavascriptInterface(Bridge(),"PocketAndroid")
        web.webViewClient=client
        root.addView(header);root.addView(web,LinearLayout.LayoutParams(-1,0,1f))
        if(Build.VERSION.SDK_INT>=30) {
            dialog.window?.setDecorFitsSystemWindows(false)
            root.setOnApplyWindowInsetsListener { view,insets ->
                val bars=insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.ime())
                view.setPadding(bars.left,bars.top,bars.right,bars.bottom)
                insets
            }
        }
        dialog.setContentView(root)
        dialog.setCancelable(false)
        dialog.setOnKeyListener { _,code,event ->
            if(code==KeyEvent.KEYCODE_BACK) { if(event.action==KeyEvent.ACTION_UP) back();true } else false
        }
        dialog.setOnDismissListener { dispose();closed(changed) }
        dialog.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        dialog.show()
        dialog.window?.setLayout(-1,-1)
        root.requestApplyInsets()
        if(Build.VERSION.SDK_INT>=33) dialog.onBackInvokedDispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT) { back() }
        web.loadUrl(origin+"index.html")
    }
    fun dispose() {
        if(disposed) return
        disposed=true;handler.removeCallbacksAndMessages(null);worker.shutdownNow()
        web.removeJavascriptInterface("PocketAndroid");web.destroy()
    }
}
