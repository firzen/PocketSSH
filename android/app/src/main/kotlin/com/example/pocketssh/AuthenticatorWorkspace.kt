package com.example.pocketssh

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.View
import android.view.WindowManager
import android.widget.*
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.DecoratedBarcodeView
import com.journeyapps.barcodescanner.DefaultDecoderFactory
import org.json.JSONArray
import org.json.JSONObject

internal const val AUTHENTICATOR_ACCOUNT = "authenticators.v1"

internal class AuthenticatorWorkspace(
    private val activity:MainActivity,
    private val vault:Vault,
    private val syncer:WorkspaceSync,
    private val core:(JSONObject)->JSONObject,
    private val changed:()->Unit,
    private val canSave:()->Boolean,
) {
    private val handler=Handler(Looper.getMainLooper())
    private var recipient:((String)->Unit)?=null
    private val opened=mutableMapOf<String,LinearLayout>()
    private var closed=false
    private fun op(name:String,item:JSONObject)=JSONObject().put("op",name).put("item",item)
    private fun dp(value:Int)=(value*activity.resources.displayMetrics.density).toInt()
    private fun form()=LinearLayout(activity).apply {orientation=LinearLayout.VERTICAL;setPadding(dp(20),dp(16),dp(20),dp(16))}
    private fun message(text:String)=Toast.makeText(activity,Localization.message(text),Toast.LENGTH_LONG).show()
    private fun failure(error:Throwable)=message(error.message ?: L("验证器资料无效"))
    fun connections()=JSONArray(vault.read(AUTHENTICATOR_ACCOUNT) ?: "[]").records()
    fun bindPreview(view:TextView,item:JSONObject) {
        val hidden="•".repeat(item.optInt("digits",6))
        val normalColors=view.textColors
        val tick=object:Runnable {
            override fun run() {
                if(closed || !view.isAttachedToWindow) return
                val result=if(view.isShown && activity.hasWindowFocus())
                    runCatching {core(op("authenticator_code",item))}.getOrNull() else null
                view.text=result?.optString("code") ?: hidden
                view.setTextColor(if(result!=null && result.getInt("remaining")<=5)
                    android.content.res.ColorStateList.valueOf(0xffe89a4b.toInt()) else normalColors)
                handler.postDelayed(this,1000)
            }
        }
        view.text=hidden
        view.addOnAttachStateChangeListener(object:View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v:View) {handler.post(tick)}
            override fun onViewDetachedFromWindow(v:View) {
                handler.removeCallbacks(tick)
                view.text=hidden
            }
        })
    }
    fun validateStored() {
        val values=connections()
        require(values.map { it.getString("id") }.toSet().size==values.size) { L("验证器资料无效") }
        for(item in values) {
            require(item.getString("name").isNotBlank()) { L("验证器资料无效") }
            core(op("authenticator_validate",item))
        }
    }
    private fun save(item:JSONObject,remove:Boolean=false) {
        check(canSave()) { L("安全存储不可用或同步正在进行") }
        val previous=connections()
        val next=JSONArray(previous.filter { it.getString("id")!=item.getString("id") })
        if(remove) {
            val current=previous.single {it.getString("id")==item.getString("id")}
            vault.writeAll(syncer.removeItem(AUTHENTICATOR_ACCOUNT,current,next))
        } else {
            require(item.getString("name").isNotBlank()) { L("名称不能为空") }
            core(op("authenticator_validate",item))
            next.put(item.touch())
            vault.write(AUTHENTICATOR_ACCOUNT,next.toString())
        }
        refresh();changed()
    }
    // A dialog keeps MainActivity in the foreground. Real background transitions
    // still follow the normal app lock path, even while the scanner is open.
    private var scanner:AlertDialog?=null
    private var pendingCamera:((String)->Unit)?=null
    private fun scan(receive:(String)->Unit) {
        activity.concealKey()
        if(activity.checkSelfPermission(android.Manifest.permission.CAMERA)!=android.content.pm.PackageManager.PERMISSION_GRANTED) {
            pendingCamera=receive
            activity.requestPermissions(arrayOf(android.Manifest.permission.CAMERA),84)
            return
        }
        val preview=DecoratedBarcodeView(activity).apply {
            barcodeView.decoderFactory=DefaultDecoderFactory(listOf(BarcodeFormat.QR_CODE))
            setStatusText(L("扫描验证器二维码"))
        }
        val dialog=AlertDialog.Builder(activity).setView(preview)
            .setNegativeButton(L("取消"),null).create()
        dialog.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        dialog.setOnDismissListener {
            preview.pause()
            if(scanner===dialog) scanner=null
        }
        scanner=dialog
        dialog.show()
        preview.decodeSingle { result ->
            if(scanner===dialog && dialog.isShowing) {
                dialog.dismiss()
                receive(result.text)
            }
        }
        preview.resume()
    }
    fun cameraPermissionResult() {
        val receive=pendingCamera ?: return
        pendingCamera=null
        if(activity.checkSelfPermission(android.Manifest.permission.CAMERA)==android.content.pm.PackageManager.PERMISSION_GRANTED) scan(receive)
        else message(L("请允许使用摄像头，或导入二维码图片"))
    }
    private var scanFeedback: AlertDialog? = null

    private fun showScanSuccess() {
        scanFeedback?.dismiss()
        val content = form().apply {
            gravity = android.view.Gravity.CENTER_HORIZONTAL
            setPadding(dp(20), dp(24), dp(20), dp(24))
            addView(ImageView(activity).apply {
                setImageResource(R.drawable.ic_scan_success)
                setColorFilter(activity.mint)
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }, dp(64), dp(64))
            addView(activity.label(L("扫码成功"), 22f).apply {
                gravity = android.view.Gravity.CENTER
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(0, dp(12), 0, dp(6))
            })
            addView(activity.label(L("请确认服务名称和账号后保存"), 14f).apply {
                gravity = android.view.Gravity.CENTER
                setPadding(0, 0, 0, 0)
            })
        }
        val dialog = AlertDialog.Builder(activity).setView(content).create()
        dialog.window?.apply {
            addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            setBackgroundDrawable(activity.surface(activity.panel, 20))
            setDimAmount(0.65f)
        }
        scanFeedback = dialog
        val dismiss = Runnable { dialog.dismiss() }
        dialog.setOnDismissListener {
            handler.removeCallbacks(dismiss)
            if (scanFeedback === dialog) scanFeedback = null
        }
        dialog.show()
        val width = minOf(activity.resources.displayMetrics.widthPixels - dp(40), dp(304))
        dialog.window?.setLayout(width, WindowManager.LayoutParams.WRAP_CONTENT)
        handler.postDelayed(dismiss, 1600)
    }

    fun pauseScanner() {
        scanFeedback?.dismiss()
        scanner?.dismiss()
        scanner=null
    }
    fun edit(existing:JSONObject?,group:String="未分组") {
        val draft=existing?.let { JSONObject(it.toString()) }
            ?: JSONObject().put("id",newID()).put("group",group)
        val body=form().apply { setPadding(dp(16),dp(10),dp(16),0); isFocusableInTouchMode=true }
        val actions=LinearLayout(activity)
        body.addView(actions)
        val scroll = ScrollView(activity).apply { addView(body) }
        val importStatus = activity.label("", 14f, activity.mint).apply {
            background = activity.surface(activity.chromeBackground)
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            visibility = View.GONE
        }
        body.addView(importStatus, LinearLayout.LayoutParams(-1, -2).apply {
            topMargin = dp(8)
            bottomMargin = dp(4)
        })
        fun action(title:String,description:String,click:()->Unit) {
            val button=activity.button(title,click).apply {
                contentDescription=description
                setPadding(dp(3),0,dp(3),0)
            }
            actions.addView(button,LinearLayout.LayoutParams(0,dp(48),1f).apply {
                if(actions.childCount>0) marginStart=dp(6)
            })
        }
        fun field(parent:LinearLayout,title:String,value:String)=activity.syncField(parent,title,value).apply {
            minHeight=dp(48)
            importantForAutofill=View.IMPORTANT_FOR_AUTOFILL_NO
        }
        val issuer=field(body,L("服务名称"),draft.optString("issuer"))
        val account=field(body,L("账号（必填）"),draft.optString("account"))
        val secret=activity.protectedKeyField(body,L("密钥（Base32，必填）"),draft.optString("secret")).apply { minHeight=dp(48) }
        val folder=field(body,L("分组"),draft.optString("group").takeUnless {it=="未分组"}.orEmpty()).apply {hint=L("未分组")}
        val advanced=LinearLayout(activity).apply {orientation=LinearLayout.VERTICAL}
        val expand=activity.syncDisclosure(body,L("高级设置"),advanced)
        expand(false)
        val name=field(advanced,L("名称"),draft.optString("name").takeUnless {it==issuer.text.toString().ifBlank {account.text.toString()}}.orEmpty()).apply {hint=L("默认使用服务名称或账号")}
        fun choice(title:String,options:List<String>,initial:String):Spinner {
            val picker=Spinner(activity).apply {
                id=View.generateViewId()
                adapter=ArrayAdapter(activity,android.R.layout.simple_spinner_dropdown_item,options)
                setSelection(options.indexOf(initial).coerceAtLeast(0))
            }
            advanced.addView(activity.label(title,12f).apply {labelFor=picker.id;setPadding(0,0,0,0)})
            advanced.addView(picker,-1,dp(48))
            return picker
        }
        val algorithms=listOf("SHA1","SHA256","SHA512")
        val digits=listOf("6","7","8")
        val algorithm=choice(L("算法"),algorithms,draft.optString("algorithm","SHA1"))
        val length=choice(L("位数"),digits,draft.optString("digits","6"))
        val period=field(advanced,L("更新间隔（秒）"),draft.optString("period","30")).apply {inputType=InputType.TYPE_CLASS_NUMBER}
        advanced.addView(activity.label(L("密钥随现有加密工作区同步。请保持设备时间准确。"),12f,activity.secondary))
        fun applyURI(value:String, successTitle:String?):Boolean {
            try {
                val parsed=core(JSONObject().put("op","authenticator_import").put("uri",value)).getJSONObject("item")
                activity.concealKey()
                issuer.setText(parsed.getString("issuer"))
                account.setText(parsed.getString("account"))
                secret.setText(parsed.getString("secret"))
                algorithm.setSelection(algorithms.indexOf(parsed.getString("algorithm")))
                length.setSelection(digits.indexOf(parsed.getInt("digits").toString()))
                period.setText(parsed.getInt("period").toString())
                importStatus.visibility = if (successTitle == null) View.GONE else View.VISIBLE
                if (successTitle != null) {
                    importStatus.text = successTitle + "\n" + L("请确认服务名称和账号后保存")
                }
                scroll.post { scroll.scrollTo(0, 0) }
                return true
            } catch(error:Exception) {failure(error);return false}
        }
        action(L("扫码"),L("摄像头扫码")) {
            scan { value ->
                if (applyURI(value, null)) showScanSuccess()
            }
        }
        action(L("图片"),L("导入二维码图片")) {
            recipient={applyURI(it,L("图片导入成功"))}
            activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {type="image/*";addCategory(Intent.CATEGORY_OPENABLE)},85)
        }
        action(L("链接"),L("解析验证器链接")) {
            activity.concealKey()
            val input=EditText(activity).apply {
                hint="otpauth://totp/…";isSingleLine=true;isSaveEnabled=false
                inputType=InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
                importantForAutofill=View.IMPORTANT_FOR_AUTOFILL_NO
            }
            val prompt=AlertDialog.Builder(activity).setTitle(L("验证器链接")).setView(form().apply {addView(input)})
                .setNegativeButton(L("取消"),null).setPositiveButton(L("解析"),null).create()
            prompt.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            prompt.setOnDismissListener {input.text.clear()}
            prompt.show()
            prompt.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                if(applyURI(input.text.toString().trim(),L("链接导入成功"))) prompt.dismiss()
            }
        }
        val dialog=AlertDialog.Builder(activity).setTitle(if(existing==null) L("添加验证器") else L("编辑验证器"))
            .setView(scroll).setNegativeButton(L("取消"),null).setPositiveButton(L("保存"),null).create()
        dialog.window?.setBackgroundDrawable(activity.surface(activity.panel,16))
        dialog.setOnDismissListener {pendingCamera=null;recipient=null;secret.text.clear()}
        dialog.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        dialog.show()
        dialog.window?.setLayout(minOf(activity.resources.displayMetrics.widthPixels-dp(32),dp(480)),WindowManager.LayoutParams.WRAP_CONTENT)
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            val seconds=period.text.toString().toIntOrNull()
            when {
                account.text.isBlank() -> {account.requestFocus();account.error=L("请输入账号")}
                secret.text.isBlank() -> {secret.requestFocus();secret.error=L("请输入密钥")}
                seconds==null || seconds !in 1..300 -> {expand(true);period.requestFocus();period.error=L("请输入 1 到 300 秒")}
                else -> try {
                    val service=issuer.text.toString().trim()
                    val login=account.text.toString().trim()
                    draft.put("issuer",service).put("account",login)
                        .put("name",name.text.toString().trim().ifBlank {service.ifBlank {login}})
                        .put("group",folder.text.toString().trim().ifBlank {"未分组"})
                        .put("secret",secret.text.toString().filterNot {it.isWhitespace()}.uppercase(java.util.Locale.ROOT))
                        .put("algorithm",algorithm.selectedItem.toString()).put("digits",length.selectedItem.toString().toInt())
                        .put("period",seconds)
                    save(draft);dialog.dismiss()
                } catch(error:Exception) {failure(error)}
            }
        }
    }
    fun delete(item:JSONObject) {
        AlertDialog.Builder(activity).setTitle(L("删除验证器「{0}」？",item.getString("name")))
            .setMessage(L("删除将同步到其他设备。请确认仍有其他登录方式。"))
            .setNegativeButton(L("取消"),null).setPositiveButton(L("删除")) {_,_->
                runCatching {save(item,true)}.onFailure(::failure)
            }.show()
    }
    fun open(item:JSONObject) {
        val id=item.getString("id")
        opened[id]?.let {activity.openAuthenticatorPage(item,it) {opened.remove(id)};return}
        val view=form()
        opened[id]=view
        render(view,item)
        activity.openAuthenticatorPage(item,view) {opened.remove(id)}
    }
    private fun render(view:LinearLayout,item:JSONObject) {
        view.removeAllViews()
        view.gravity=android.view.Gravity.CENTER
        view.addView(TextView(activity).apply {text=item.getString("name");textSize=24f})
        view.addView(TextView(activity).apply {text=item.getString("account");textSize=16f})
        val code=TextView(activity).apply {textSize=42f;typeface=android.graphics.Typeface.MONOSPACE;importantForAutofill=View.IMPORTANT_FOR_AUTOFILL_NO}
        val remaining=TextView(activity)
        view.addView(code);view.addView(remaining)
        val progress=ProgressBar(activity,null,android.R.attr.progressBarStyleHorizontal).apply {max=item.getInt("period")}
        view.addView(progress,LinearLayout.LayoutParams(dp(240),dp(8)))
        view.addView(Button(activity).apply {text=L("复制验证码");setOnClickListener {
            runCatching {
                val fresh=core(op("authenticator_code",item)).getString("code")
                val clipboard=activity.getSystemService(android.content.Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
                val clip=android.content.ClipData.newPlainText(L("验证码"),fresh)
                clip.description.extras=android.os.PersistableBundle().apply {putBoolean("android.content.extra.IS_SENSITIVE",true)}
                clipboard.setPrimaryClip(clip)
                handler.postDelayed({
                    if(clipboard.primaryClip?.getItemAt(0)?.coerceToText(activity)?.toString()==fresh) {
                        if(android.os.Build.VERSION.SDK_INT>=28) clipboard.clearPrimaryClip()
                        else clipboard.setPrimaryClip(android.content.ClipData.newPlainText("",""))
                    }
                },30000)
            }.onFailure(::failure)
        }})
        view.addView(Button(activity).apply {text=L("生成二维码");setOnClickListener {
            runCatching {
                val uri=core(op("authenticator_export",item)).getString("uri")
                val matrix=com.google.zxing.qrcode.QRCodeWriter().encode(uri,BarcodeFormat.QR_CODE,768,768,
                    mapOf(com.google.zxing.EncodeHintType.CHARACTER_SET to "UTF-8"))
                val bitmap=android.graphics.Bitmap.createBitmap(matrix.width,matrix.height,android.graphics.Bitmap.Config.ARGB_8888)
                val pixels=IntArray(matrix.width*matrix.height) {i->if(matrix[i%matrix.width,i/matrix.width]) android.graphics.Color.BLACK else android.graphics.Color.WHITE}
                bitmap.setPixels(pixels,0,matrix.width,0,0,matrix.width,matrix.height)
                val content=form()
                val image=ImageView(activity).apply {setImageBitmap(bitmap);adjustViewBounds=true;contentDescription=L("验证器二维码")}
                content.addView(image,LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT,dp(300)))
                content.addView(TextView(activity).apply {text=L("请使用其他验证器扫描。二维码包含密钥，请勿分享给他人。")})
                val dialog=AlertDialog.Builder(activity).setTitle(L("验证器二维码")).setView(content).setPositiveButton(L("关闭"),null).create()
                dialog.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                dialog.setOnDismissListener {image.setImageDrawable(null);bitmap.recycle()}
                dialog.show()
            }.onFailure(::failure)
        }})
        view.addView(Button(activity).apply {text=L("编辑验证器");setOnClickListener {edit(item)}})
        val tick=object:Runnable {
            override fun run() {
                if(closed || opened[item.getString("id")]!==view || view.getChildAt(2)!==code) return
                if(view.isShown && activity.hasWindowFocus()) {
                    runCatching { core(op("authenticator_code",item)) }.onSuccess {
                        code.text=it.getString("code");remaining.text=L("剩余 {0} 秒",it.getInt("remaining").toString());progress.progress=it.getInt("remaining")
                    }.onFailure {code.text="••••••"}
                } else code.text="••••••"
                handler.postDelayed(this,1000)
            }
        }
        handler.post(tick)
    }
    fun refresh() {
        val current=connections().associateBy {it.getString("id")}
        for((id,view) in opened.toMap()) {
            val item=current[id]
            if(item==null) {opened.remove(id);activity.removePage(view)}
            else {render(view,item);activity.updateAuthenticatorPage(view,item.getString("name"))}
        }
    }
    fun result(requestCode:Int,resultCode:Int,data:Intent?):Boolean {
        if(requestCode!=85) return false
        val receive=recipient;recipient=null
        if(resultCode!=Activity.RESULT_OK || receive==null) return true
        try {
            val value=run {
                val uri=data?.data ?: return true
                val bytes=activity.contentResolver.openInputStream(uri)?.use {it.readBytesBounded(32*1024*1024)} ?: error(L("无法读取二维码图片"))
                try {
                    val bounds=BitmapFactory.Options().apply {inJustDecodeBounds=true}
                    BitmapFactory.decodeByteArray(bytes,0,bytes.size,bounds)
                    check(bounds.outWidth>0 && bounds.outHeight>0) {L("无法读取二维码图片")}
                    var sample=1
                    while(bounds.outWidth/sample>4096 || bounds.outHeight/sample>4096) sample*=2
                    val bitmap=BitmapFactory.decodeByteArray(bytes,0,bytes.size,BitmapFactory.Options().apply {inSampleSize=sample}) ?: error(L("无法读取二维码图片"))
                    try {
                        val pixels=IntArray(bitmap.width*bitmap.height)
                        bitmap.getPixels(pixels,0,bitmap.width,0,0,bitmap.width,bitmap.height)
                        try { decodeAuthenticatorQR(bitmap.width,bitmap.height,pixels) }
                        finally {pixels.fill(0)}
                    } finally {bitmap.recycle()}
                } finally {bytes.fill(0)}
            }
            receive(value)
        } catch(error:Exception) {message(L("无法识别验证器二维码，请选择清晰的单个二维码图片"))}
        return true
    }
    private fun java.io.InputStream.readBytesBounded(max:Int):ByteArray {
        val out=java.io.ByteArrayOutputStream()
        val buffer=ByteArray(8192)
        while(true) {val count=read(buffer);if(count<0) break;check(out.size()+count<=max);out.write(buffer,0,count)}
        return out.toByteArray()
    }
    fun destroy() {pauseScanner();pendingCamera=null;closed=true;recipient=null;opened.clear();handler.removeCallbacksAndMessages(null)}
}
