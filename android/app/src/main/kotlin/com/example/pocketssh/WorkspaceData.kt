package com.example.pocketssh

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal const val NOTES = "workspace.notes.v3"
internal const val GROUPS = "workspace.groups.v3"
internal fun JSONArray.records() = (0 until length()).map { getJSONObject(it) }
internal fun JSONArray.strings() = (0 until length()).map { getString(it) }.toSet()
internal fun JSONObject.folder() = optString("group").ifBlank { "未分组" }
internal fun newID() = UUID.randomUUID().toString().uppercase(java.util.Locale.ROOT)
// Foundation's default Codable Date representation is seconds since 2001-01-01 UTC.
internal fun modifiedNow() = System.currentTimeMillis() / 1000.0 - 978307200
internal fun JSONObject.touch():JSONObject {
    if (has("title")) put("revision",newID())
    return put("modified",modifiedNow())
}
internal val naturalOrder = Comparator<String> { left,right ->
    val a = left.lowercase()
    val b = right.lowercase()
    var i=0
    var j=0
    while (i<a.length && j<b.length) {
        if (a[i] in '0'..'9' && b[j] in '0'..'9') {
            val x=i
            val y=j
            while (i<a.length && a[i] in '0'..'9') i++
            while (j<b.length && b[j] in '0'..'9') j++
            val m=a.substring(x,i).trimStart('0')
            val n=b.substring(y,j).trimStart('0')
            if(m.length!=n.length) return@Comparator m.length-n.length
            if(m!=n) return@Comparator m.compareTo(n)
        } else {
            if(a[i]!=b[j]) return@Comparator a[i].compareTo(b[j])
            i++;j++
        }
    }
    ((a.length-i)-(b.length-j)).takeIf { it!=0 } ?: left.compareTo(right)
}
internal val folderOrder = compareBy<String> { it=="未分组" }.then(naturalOrder)
internal fun JSONObject.engineName() = if (optString("engine") == "mysql") "MySQL" else "PostgreSQL"
internal data class Project(val index:Int,val record:JSONObject) {
    val title:String = record.optString(if(index == -2) "title" else "name")
    val folder = record.folder()
    fun matches(q:String) = q.isBlank() || folder.contains(q,true) ||
        (if(index == -2) "Markdown" else if(index == -3) "TOTP 验证器" else if(index == -1) record.engineName() else "SSH").contains(q,true) ||
        listOf("title","name","text","address","host","database","user","issuer","account").any { record.optString(it).contains(q,true) }
}
internal val projectOrder = compareByDescending<Project> { it.record.optDouble("modified",Double.NEGATIVE_INFINITY) }
    .thenBy(naturalOrder) { it.title }.thenBy { it.record.optString("id") }

private const val deletionAccount = "workspace-conflict-deletions.v1"
internal fun workspaceUpdates(result:JSONObject, config:JSONObject):Map<String,String> {
    val baseline=result.getJSONObject("workspaceBaseline")
    baseline.getJSONArray("groups")
    baseline.getJSONObject("items")
    config.remove("baseline")
    config.remove("postgresBaseline")
    config.put("workspaceBaseline",baseline)
    config.put("attachments",result.getJSONArray("attachments"))
    config.put("pendingRemoval",result.getJSONArray("pendingRemoval"))
    val updates = mutableMapOf(AUTHENTICATOR_ACCOUNT to result.getJSONArray("authenticators").toString(),POSTGRES_ACCOUNT to result.getJSONArray("postgres").toString(),
        NOTES to result.getJSONArray("notes").toString(), GROUPS to result.getJSONArray("groups").toString(),
        "hosts.v1" to result.getJSONArray("hosts").toString())
    result.optJSONObject("localDeletions")?.let { updates[deletionAccount]=it.toString() }
    return updates
}

internal class WorkspaceSync(private val read:(String)->String?,private val images:NoteImages,private val call:(JSONObject)->JSONObject) {
    private fun receipts() = JSONObject(read(deletionAccount) ?: "{}")
    fun removeItem(account:String,item:JSONObject,remaining:JSONArray):Map<String,String> {
        val kind=when(account) {
            AUTHENTICATOR_ACCOUNT -> "authenticator"
            NOTES -> "markdown"
            POSTGRES_ACCOUNT -> "postgres"
            "hosts.v1" -> "ssh"
            else -> error("Invalid workspace collection")
        }
        val result=call(JSONObject().put("op","workspace_deletion").put("kind",kind)
            .put("item",item).put("receipts",receipts()))
        return mapOf(account to remaining.toString(),deletionAccount to result.getJSONObject("receipts").toString())
    }
    fun run(action:JSONObject, saved:JSONObject?):JSONObject {
        action.put("workspaceVersion",4)
        if(action.getString("op").endsWith("_test")) return call(action)
        val notes=JSONArray(read(NOTES) ?: "[]")
        action.put("authenticators",JSONArray(read(AUTHENTICATOR_ACCOUNT) ?: "[]"))
        action.put("notes",notes).put("groups",JSONArray(read(GROUPS) ?: "[]"))
            .put("postgres",JSONArray(read(POSTGRES_ACCOUNT) ?: "[]"))
        saved?.optJSONObject("workspaceBaseline")?.let { action.put("workspaceBaseline",it) }
        action.put("workspaceDeletions",receipts())
        fun transfer(id:String,upload:ByteArray?=null,remove:Boolean=false):JSONObject {
            val op=JSONObject().put("op",if(action.has("config")) "s3_attachment" else "onedrive_attachment")
                .put("workspaceVersion",4).put("attachment",id)
            for(k in listOf("config","access_token","target")) if(action.has(k)) op.put(k,action.get(k))
            if(upload!=null) op.put("ciphertext",encode(upload))
            if(remove) op.put("remove",true).put("password",action.getString("password"))
            return call(op)
        }
        val current=saved?.takeIf { it.optJSONObject("workspaceBaseline")?.has("v4")==true }
        val known=current?.optJSONArray("attachments")?.strings().orEmpty()
        val local=imageKeys(notes)
        val verified=JSONArray()
        fun upload(id:String) {
            val key=local.getValue(id)
            images.ensureCached(id,key)
            check(transfer(id,images.encrypted(id,key)).getBoolean("verified"))
            verified.put(id)
        }
        for(id in local.keys) if(id !in known || action.optBoolean("confirmed")) upload(id)
        action.put("verifiedAttachments",verified)
        var result=call(action)
        result.optJSONArray("requiredUploads")?.let { missing ->
            for(id in missing.strings()) {
                check(id in known)
                upload(id)
            }
            result=call(action)
        }
        result.optJSONObject("confirmedDeletions")?.let { confirmed ->
            val savedReceipts=receipts()
            for(id in confirmed.keys()) {
                val revisions=savedReceipts.optJSONArray(id) ?: JSONArray()
                val revision=confirmed.getString(id)
                if(revision !in revisions.strings()) revisions.put(revision)
                savedReceipts.put(id,revisions)
            }
            result.put("localDeletions",savedReceipts)
        }
        val received=imageKeys(result.getJSONArray("notes"))
        val obsolete=(known + local.keys + current?.optJSONArray("pendingRemoval")?.strings().orEmpty()) - received.keys
        val pending=obsolete.filter { id ->
            runCatching { transfer(id,remove=true).let { it.optBoolean("removed") || it.optBoolean("retained") } }.getOrDefault(false).not()
        }
        return result.put("attachments",JSONArray(received.keys)).put("pendingRemoval",JSONArray(pending))
    }
}
