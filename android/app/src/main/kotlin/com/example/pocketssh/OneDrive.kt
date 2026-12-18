package com.example.pocketssh

import org.json.JSONObject

/** All durable authentication material is encrypted by Vault. No browser tokens are logged. */
class OneDrive(private val vault:Vault,private val call:(JSONObject)->JSONObject) {
    fun connected():Boolean = JSONObject(vault.read("onedrive-auth.v1") ?: "{}").optString("refresh_token").isNotEmpty()
    fun begin():String {
        val pending=call(JSONObject().put("op","onedrive_auth_begin").put("platform","android"))
        pending.put("created",System.currentTimeMillis())
        vault.write("onedrive-pending.v1",pending.toString())
        return pending.getString("url")
    }
    fun complete(callback:String) {
        val pending=JSONObject(vault.read("onedrive-pending.v1") ?: "{}")
        vault.write("onedrive-pending.v1","{}")
        check(System.currentTimeMillis()-pending.getLong("created") in 0..600000) { L("登录已过期，请重新登录") }
        val auth=call(JSONObject().put("op","onedrive_auth_exchange").put("platform","android").put("callback",callback)
            .put("state",pending.getString("state")).put("verifier",pending.getString("verifier")))
        check(auth.optString("refresh_token").isNotEmpty()) { L("OneDrive 未返回续期授权，请重新登录") }
        val test=call(JSONObject().put("op","onedrive_test").put("access_token",auth.getString("access_token")))
        auth.put("target",test.getString("target"))
        vault.write("onedrive-auth.v1",auth.toString())
    }
    fun disconnect() {
        val values=mutableMapOf("onedrive-auth.v1" to "{}","onedrive-auto.v1" to "{}","onedrive-pending.v1" to "{}")
        if(vault.read("sync-provider.v1")=="onedrive") values["sync-provider.v1"]="none"
        vault.writeAll(values)
    }
    fun sync(action:JSONObject,automatic:Boolean=false):JSONObject {
        val auth=JSONObject(vault.read("onedrive-auth.v1") ?: "{}")
        val target=auth.optString("target")
        check(target.isNotEmpty() && auth.optString("refresh_token").isNotEmpty()) { L("请先登录 OneDrive") }
        val saved=JSONObject(vault.read("onedrive-auto.v1") ?: "{}")
        if(automatic) check(saved.optString("target")==target) { L("OneDrive 账号已变化，请先手动同步") }
        if(auth.optLong("expires_at")<System.currentTimeMillis()/1000+120) {
            val updated=call(JSONObject().put("op","onedrive_auth_refresh").put("refresh_token",auth.getString("refresh_token")))
            for(key in listOf("access_token","refresh_token","expires_at")) auth.put(key,updated.get(key))
            vault.write("onedrive-auth.v1",auth.toString())
        }
        action.put("access_token",auth.getString("access_token")).put("target",target)
        if(action.optString("op")!="onedrive_rebuild" && saved.optString("target")==target) saved.optJSONArray("baseline")?.let { action.put("baseline",it) }
        if (action.optString("op") != "onedrive_test") {
            addPostgresSyncInput(action,saved.takeIf {
                it.optString("target")==target && action.optString("op")!="onedrive_rebuild"
            },vault)
        }
        return call(action)
    }
    fun saveSuccess(result:JSONObject,password:String) {
        val config = JSONObject().put("target",result.getString("target"))
            .put("baseline",result.getJSONArray("hosts")).put("password",password)
        val updates = postgresSyncUpdates(result,config)
        vault.writeAll(updates + mapOf("onedrive-auto.v1" to config.toString(),
            "sync-provider.v1" to "onedrive","hosts.v1" to result.getJSONArray("hosts").toString()))
    }
    fun automaticConfig():JSONObject = JSONObject(vault.read("onedrive-auto.v1") ?: "{}")
}
