package com.example.pocketssh

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Preferences contain ciphertext only; encryption key stays in Android Keystore. */
class Vault(context: Context) {
    private val bodies = NoteBodies(java.io.File(context.filesDir,"notes-v4"))
    private val preferences = context.getSharedPreferences("pocketssh_native", Context.MODE_PRIVATE)
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey("pocketssh.native.v1", null) as? SecretKey)?.let { return it }
        // Never replace a missing key while ciphertext still exists.
        check(preferences.all.isEmpty()) { L("安全存储密钥丢失，保留原资料") }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder("pocketssh.native.v1",KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
    }
    @Synchronized fun read(name:String):String? {
        val value = raw(name) ?: return null
        return if(name==NOTES) bodies.restore(value) else value
    }
    private fun raw(name: String): String? {
        val encoded = preferences.getString(name,null) ?: return null
        val packed = Base64.decode(encoded,Base64.NO_WRAP)
        require(packed.size >= 28)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE,key(),GCMParameterSpec(128,packed.copyOfRange(0,12)))
        cipher.updateAAD(name.toByteArray(Charsets.UTF_8))
        val clear = cipher.doFinal(packed.copyOfRange(12,packed.size))
        return try { String(clear,Charsets.UTF_8) } finally { clear.fill(0) }
    }
    @Synchronized fun unifiedPassword(): String {
        read("sync-password.v1")?.takeIf { it.isNotEmpty() }?.let {return it}
        val active=if(read("sync-provider.v1")=="onedrive") "onedrive-auto.v1" else "autosync.v1"
        for(key in listOf(active,"autosync.v1","onedrive-auto.v1").distinct()) {
            val password=JSONObject(read(key) ?: "{}").optString("password")
            if(password.isNotEmpty()) {write("sync-password.v1",password);return password}
        }
        return ""
    }
    fun write(name: String, value: String) = writeAll(mapOf(name to value))
    @Synchronized fun writeAll(values:Map<String,String>) {
        val editor=preferences.edit()
        var oldNotes:String?=null
        var newNotes:String?=null
        var changed=false
        for((name,input) in values) {
            val previous=raw(name)
            val value=if(name==NOTES) {
                oldNotes=previous
                bodies.stage(previous,input).also { newNotes=it }
            } else input
            if(value==previous) continue
            changed=true
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE,key()); cipher.updateAAD(name.toByteArray(Charsets.UTF_8))
            val bytes = value.toByteArray(Charsets.UTF_8)
            val packed = try { cipher.iv + cipher.doFinal(bytes) } finally { bytes.fill(0) }
            editor.putString(name,Base64.encodeToString(packed,Base64.NO_WRAP))
        }
        if(!changed) return
        check(editor.commit()) { L("安全存储写入失败") }
        newNotes?.let { bodies.retire(oldNotes,it) }
    }
}
