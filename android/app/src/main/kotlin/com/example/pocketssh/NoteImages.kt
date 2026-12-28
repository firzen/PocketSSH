package com.example.pocketssh

import android.graphics.BitmapFactory
import org.json.JSONArray
import java.io.File
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

internal const val IMAGE_LIMIT=16*1024*1024
internal fun encode(bytes:ByteArray):String = Base64.getEncoder().encodeToString(bytes)
internal fun decode(value:String):ByteArray = Base64.getDecoder().decode(value)
private val imageRef=Regex("attachment://([a-f0-9]{64})")
internal fun references(text:String)=imageRef.findAll(text).map { it.groupValues[1] }.toSet()
internal fun imageKeys(notes:JSONArray):Map<String,String> = buildMap {
    for(note in notes.records()) {
        val refs=references(note.getString("text"))
        val keys=note.optJSONObject("attachmentKeys") ?: org.json.JSONObject()
        require(keys.keys().asSequence().toSet()==refs)
        for(id in refs) {
            val key=keys.getString(id)
            require(decode(key).size==32)
            val previous=put(id,key)
            require(previous==null || previous==key)
        }
    }
}
private fun digest(bytes:ByteArray)=MessageDigest.getInstance("SHA-256").digest(bytes)
    .joinToString("") { "%02x".format(it) }

internal class NoteImages(private val directory:File) {
    private fun file(id:String):File {
        require(id.matches(Regex("[0-9a-f]{64}")))
        return File(directory,"$id.enc")
    }
    fun type(data:ByteArray):String {
        val info=BitmapFactory.Options().apply { inJustDecodeBounds=true }
        BitmapFactory.decodeByteArray(data,0,data.size,info)
        require(info.outWidth>0 && info.outHeight>0 && info.outWidth<=40_000_000/info.outHeight &&
            info.outMimeType in listOf("image/jpeg","image/png","image/webp","image/gif"))
        return info.outMimeType
    }
    private fun open(id:String,key:String,bytes:ByteArray):ByteArray {
        require(bytes.size in 28..IMAGE_LIMIT+28 && digest(bytes)==id)
        val cipher=Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE,SecretKeySpec(decode(key),"AES"),GCMParameterSpec(128,bytes,0,12))
        return cipher.doFinal(bytes,12,bytes.size-12)
    }
    fun present(id:String)=file(id).isFile
    fun remove(id:String) { file(id).delete() }
    fun read(id:String,key:String)=open(id,key,file(id).readBytes())
    var fetch:((String)->ByteArray)?=null
    fun ensureCached(id:String,key:String) {
        if(runCatching { read(id,key) }.isSuccess) return
        cache(id,key,requireNotNull(fetch)(id))
    }
    fun load(id:String,key:String):ByteArray = try { read(id,key) } catch(_:Exception) {
        cache(id,key,requireNotNull(fetch)(id))
        read(id,key)
    }
    fun encrypted(id:String,key:String)=file(id).readBytes().also { open(id,key,it) }
    fun cache(id:String,key:String,bytes:ByteArray) {
        open(id,key,bytes)
        directory.mkdirs()
        val tmp=File.createTempFile("note",".tmp",directory)
        try { tmp.writeBytes(bytes);check(tmp.renameTo(file(id))) } finally { tmp.delete() }
    }
    fun insert(data:ByteArray,existing:Map<String,String>):Pair<String,String> {
        require(data.size<=IMAGE_LIMIT)
        type(data)
        for((id,key) in existing) if(runCatching { read(id,key).contentEquals(data) }.getOrDefault(false)) return id to key
        val key=ByteArray(32).also { SecureRandom().nextBytes(it) }
        val cipher=Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE,SecretKeySpec(key,"AES"))
        val bytes=cipher.iv+cipher.doFinal(data)
        val id=digest(bytes)
        cache(id,encode(key),bytes)
        return id to encode(key)
    }
    fun prune(keeping:Set<String>) {
        directory.listFiles()?.filter { it.extension=="enc" && it.nameWithoutExtension !in keeping }?.forEach { it.delete() }
    }
}
