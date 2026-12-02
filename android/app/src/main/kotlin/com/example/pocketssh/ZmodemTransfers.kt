package com.example.pocketssh

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors

/** SAF stays in the native layer; the shared core streams to private staging files. */
internal class ZmodemTransfers(private val activity:Activity,private val core:(JSONObject)->JSONObject,private val notice:(String)->Unit) {
    private data class Job(val id:Long,val serial:Long,val sending:Boolean,val directory:File,var tree:Uri?=null,var dialog:AlertDialog?=null,var exporting:Boolean=false,var ended:Boolean=false,@Volatile var cancelled:Boolean=false)
    private val jobs=mutableMapOf<Long,Job>()
    private val prompted=mutableMapOf<Long,Long>()
    private var picker:Job?=null
    private val worker=Executors.newSingleThreadExecutor()
    @Volatile private var destroyed=false
    private fun command(job:Job,action:String)=JSONObject().put("op","zmodem").put("id",job.id).put("serial",job.serial).put("action",action)
    private fun cancel(job:Job) { job.cancelled=true;try { core(command(job,"cancel")) } catch(_:Exception) {} }
    fun update(id:Long,frame:JSONObject) {
        val state=frame.optJSONObject("zmodem") ?: return
        val serial=state.optLong("serial")
        val phase=state.optString("phase")
        if(phase=="choose" && prompted[id]!=serial && picker==null) {
            prompted[id]=serial
            val job=Job(id,serial,state.optString("direction")=="send",File(activity.cacheDir,"zmodem-${java.util.UUID.randomUUID()}"))
            job.directory.mkdirs();jobs[id]=job;picker=job
            try {
                activity.startActivityForResult(Intent(if(job.sending) Intent.ACTION_OPEN_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                    if(job.sending) { type="*/*";addCategory(Intent.CATEGORY_OPENABLE);putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true) }
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                },if(job.sending) 51 else 52)
            } catch(e:Exception) {picker=null;cancel(job);job.directory.deleteRecursively();notice(e.message ?: L("无法打开文件选择器"))}
        }
        val job=jobs[id] ?: return
        if(job.serial!=serial || job.exporting || job.ended) return
        if(phase=="active") {
            if(job.dialog==null) {
                job.dialog=AlertDialog.Builder(activity).setTitle(if(job.sending) L("ZMODEM 上传") else L("ZMODEM 下载"))
                    .setMessage("").setCancelable(false).setNegativeButton(L("取消传输")) { _,_->cancel(job) }.show()
            }
            job.dialog?.setMessage("${state.optString("name")}\n${state.optLong("bytes")} / ${state.optLong("total")} B\n"+L("已完成 {0} 个文件",state.optLong("completed")))
        }
        if(phase=="done" || phase=="error" || frame.optBoolean("ended")) {
            job.ended=true;job.dialog?.dismiss();job.dialog=null
            val message=Localization.message(state.optString("message"))
            if(!job.sending && job.tree!=null && state.optLong("completed")>0) export(job,message)
            else { job.directory.deleteRecursively();if(jobs[id]===job) jobs.remove(id);if(message.isNotEmpty()) notice(message) }
        }
    }
    fun result(requestCode:Int,resultCode:Int,data:Intent?):Boolean {
        if(requestCode!=51 && requestCode!=52) return false
        val job=picker ?: return true
        picker=null
        if(job.cancelled || (job.ended && (requestCode==51 || !job.directory.exists()))) {job.directory.deleteRecursively();return true}
        if(resultCode!=Activity.RESULT_OK || data==null) {if(job.ended) offerDestination(job,L("请选择下载目录")) else cancel(job);return true}
        if(requestCode==52) {
            job.tree=data.data
            if(job.tree==null) {cancel(job);return true}
            if(job.ended) {export(job,L("ZMODEM 传输完成"));return true}
            try { core(command(job,"start").put("directory",job.directory.absolutePath)) } catch(e:Exception) {cancel(job);notice(e.message ?: "ZMODEM")}
        } else {
            val uris=mutableListOf<Uri>()
            data.clipData?.let { clip->for(i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri) }
            if(uris.isEmpty()) data.data?.let {uris.add(it)}
            worker.execute {
                try {
                    check(uris.isNotEmpty()) {L("请选择文件")}
                    val files=JSONArray()
                    for(uri in uris) {
                        var name="upload"
                        activity.contentResolver.query(uri,arrayOf(OpenableColumns.DISPLAY_NAME),null,null,null)?.use {cursor->if(cursor.moveToFirst()) name=cursor.getString(0)}
                        check(name.isNotEmpty() && name!="." && name!=".." && name.length<=200 && name.none {it=='/' || it=='\\' || it.isISOControl()}) {L("ZMODEM 文件名无效")}
                        val file=File(job.directory,name)
                        check(file.createNewFile()) {L("所选文件存在同名，请分别上传")}
                        activity.contentResolver.openInputStream(uri)?.use {input->file.outputStream().use {output->
                            val buffer=ByteArray(65536);var size=0L
                            while(true) {check(!destroyed && !job.cancelled);val count=input.read(buffer);if(count<0) break;size+=count;check(size<=0xffffffffL) {L("ZMODEM 仅支持小于 4 GiB 的普通文件")};output.write(buffer,0,count)}
                        }} ?: error(L("无法读取文件"))
                        files.put(file.absolutePath)
                    }
                    core(command(job,"start").put("files",files))
                } catch(e:Exception) {val report = !job.cancelled;cancel(job);activity.runOnUiThread {if(!destroyed && report) notice(e.message ?: "ZMODEM")};job.directory.deleteRecursively()}
            }
        }
        return true
    }
    private fun export(job:Job,message:String) {
        job.exporting=true
        worker.execute {
            var failure:String?=null
            try {
                val resolver=activity.contentResolver
                val tree=job.tree ?: error(L("请选择下载目录"))
                val parent=DocumentsContract.buildDocumentUriUsingTree(tree,DocumentsContract.getTreeDocumentId(tree))
                val children=DocumentsContract.buildChildDocumentsUriUsingTree(tree,DocumentsContract.getTreeDocumentId(tree))
                val names=mutableSetOf<String>()
                resolver.query(children,arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),null,null,null)?.use {cursor->while(cursor.moveToNext()) names.add(cursor.getString(0))}
                for(file in job.directory.listFiles().orEmpty().filter {it.isFile}) {
                    check(!destroyed)
                    var name=file.name;var i=1
                    while(name in names) {name="${file.name} (${i++})"}
                    val destination=DocumentsContract.createDocument(resolver,parent,"application/octet-stream",name) ?: error(L("无法创建下载文件"))
                    try {resolver.openOutputStream(destination)?.use {output->file.inputStream().use {it.copyTo(output)}} ?: error(L("无法写入下载文件"))}
                    catch(e:Exception) {try {DocumentsContract.deleteDocument(resolver,destination)} catch(_:Exception) {};throw e}
                    names.add(name);file.delete()
                }
                job.directory.deleteRecursively()
            } catch(e:Exception) {failure=e.message ?: "ZMODEM"}
            activity.runOnUiThread {
                job.exporting=false
                if(destroyed) return@runOnUiThread
                if(failure==null) {if(jobs[job.id]===job) jobs.remove(job.id);notice(message)}
                else offerDestination(job,failure ?: "ZMODEM")
            }
        }
    }
    private fun offerDestination(job:Job,message:String) {
        AlertDialog.Builder(activity).setTitle(L("下载文件保存失败")).setMessage(message)
            .setCancelable(false).setPositiveButton(L("选择其他目录")) { _,_->
                try {picker=job;activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION),52)}
                catch(e:Exception) {picker=null;offerDestination(job,e.message ?: L("无法打开文件选择器"))}
            }
            .setNegativeButton(L("放弃保存")) { _,_->job.directory.deleteRecursively();if(jobs[job.id]===job) jobs.remove(job.id) }.show()
    }
    fun close(id:Long) {jobs.remove(id)?.let {job->cancel(job);job.dialog?.dismiss();worker.execute {job.directory.deleteRecursively()}}}
    fun destroy() {destroyed=true;jobs.keys.toList().forEach {close(it)};worker.shutdown()}
}
