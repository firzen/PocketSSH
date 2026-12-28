package com.example.pocketssh

import java.io.File
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.json.JSONArray
import org.json.JSONObject

/** Only the encrypted vault contains the body keys. Publish it after staging
 * immutable files, then retire only files referenced by its previous index. */
internal class NoteBodies(private val directory:File) {
    private fun file(ref:JSONObject) = File(directory,UUID.fromString(ref.getString("file")).toString()+".enc")
    private fun digest(bytes:ByteArray) = encode(MessageDigest.getInstance("SHA-256").digest(bytes))
    private fun index(value:String?):JSONObject? {
        if(value==null || value.trimStart().startsWith("[")) return null
        return JSONObject(value).also { require(it.getInt("version")==4) }
    }
    fun restore(value:String):String {
        val disk=index(value) ?: return value
        val notes=disk.getJSONArray("headers")
        val refs=disk.getJSONObject("bodies")
        require(notes.length()==refs.length())
        val ids=mutableSetOf<String>()
        for(note in notes.records()) {
            val id=note.getString("id")
            require(ids.add(id))
            val ref=refs.getJSONObject(id)
            val bytes=file(ref).readBytes()
            require(bytes.size in 28..(2*1024*1024+28))
            val cipher=Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE,SecretKeySpec(decode(ref.getString("key")),"AES"),GCMParameterSpec(128,bytes,0,12))
            val clear=cipher.doFinal(bytes,12,bytes.size-12)
            require(digest(clear)==ref.getString("digest"))
            note.put("text",String(clear,Charsets.UTF_8))
        }
        return notes.toString()
    }
    fun stage(previous:String?,value:String):String {
        val old=index(previous)?.getJSONObject("bodies")
        val headers=JSONArray(value)
        val refs=JSONObject()
        for(note in headers.records()) {
            val id=note.getString("id")
            require(!refs.has(id))
            val text=note.getString("text").toByteArray()
            require(text.size<=2*1024*1024)
            note.remove("text")
            val digest=digest(text)
            val existing=old?.optJSONObject(id)
            if(existing!=null && existing.getString("digest")==digest && file(existing).isFile) {
                refs.put(id,existing)
                continue
            }
            val key=ByteArray(32).also { SecureRandom().nextBytes(it) }
            val cipher=Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE,SecretKeySpec(key,"AES"))
            val ref=JSONObject().put("file",UUID.randomUUID().toString()).put("key",encode(key)).put("digest",digest)
            directory.mkdirs()
            val tmp=File.createTempFile("stage",".tmp",directory)
            try {
                tmp.outputStream().use { it.write(cipher.iv);it.write(cipher.doFinal(text));it.fd.sync() }
                check(tmp.renameTo(file(ref)))
            } finally { tmp.delete() }
            refs.put(id,ref)
        }
        return JSONObject().put("version",4).put("headers",headers).put("bodies",refs).toString()
    }
    fun retire(previous:String?,next:String) {
        val old=index(previous)?.getJSONObject("bodies") ?: return
        val refs=index(next)!!.getJSONObject("bodies")
        for(id in old.keys()) {
            val ref=old.getJSONObject(id)
            if(ref.getString("file")!=refs.optJSONObject(id)?.optString("file")) file(ref).delete()
        }
    }
}
