package com.example.pocketssh

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.nio.file.Files
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator

class WorkspaceTest {
    @Test fun deletionsFollowProviderSwitchWithoutDeletingPresentItems() {
        val dir=Files.createTempDirectory("workspace-deletions").toFile()
        try {
            val removed=newID()
            val note=JSONObject().put("id",removed).put("title","ordinary").put("text","body")
            val saved=mutableMapOf(NOTES to JSONArray().put(note).toString())
            fun client()=WorkspaceSync(saved::get,NoteImages(dir)) { action ->
                if(action.getString("op")=="workspace_deletion") {
                    assertEquals(removed,action.getJSONObject("item").getString("id"))
                    JSONObject().put("receipts",action.getJSONObject("receipts").put(removed,JSONArray().put("revision")))
                } else {
                    assertEquals(setOf("revision"),action.getJSONObject("workspaceDeletions").getJSONArray(removed).strings())
                    response(JSONArray())
                }
            }
            saved.putAll(client().removeItem(NOTES,note,JSONArray()))
            val config=JSONObject()
            val result=client().run(JSONObject().put("op","sync").put("config",JSONObject()).put("hosts",JSONArray()),null)
            saved.putAll(workspaceUpdates(result,config))
            saved["autosync.v1"]=config.toString()
            client().run(JSONObject().put("op","onedrive_sync").put("hosts",JSONArray()),null)
        } finally { dir.deleteRecursively() }
    }

    @Test fun authenticatorsParticipateInSyncAndMetadataSearch() {
        val dir=Files.createTempDirectory("auth-sync").toFile()
        try {
            // Random test-only material; no production credential.
            val item=JSONObject().put("id",newID()).put("name","Example").put("issuer","Example")
                .put("account","alice").put("secret",newID())
            val records=JSONArray().put(item)
            val sync=WorkspaceSync({if(it==AUTHENTICATOR_ACCOUNT) records.toString() else null},NoteImages(dir)) { action ->
                assertEquals(item.toString(),action.getJSONArray("authenticators").getJSONObject(0).toString())
                response(JSONArray()).put("authenticators",records)
            }
            for(op in listOf("sync","onedrive_sync")) {
                val result=sync.run(JSONObject().put("op",op),null)
                assertEquals(records.toString(),workspaceUpdates(result,JSONObject())[AUTHENTICATOR_ACCOUNT])
            }
            val project=Project(-3,item)
            assertTrue(project.matches("alice"));assertTrue(project.matches("TOTP"))
            assertFalse(project.matches(item.getString("secret")))
        } finally {dir.deleteRecursively()}
    }
    @Test fun orderAndSearch() {
        assertEquals(listOf("dev2","dev10","未分组"),listOf("dev10","未分组","dev2").sortedWith(folderOrder))
        val pg=Project(-1,JSONObject().put("name","db").put("modified",1))
        val note=Project(-2,JSONObject().put("title","notes").put("text","正文").touch())
        val old=Project(0,JSONObject().put("name","a"))
        assertEquals(listOf(note,pg,old),listOf(old,pg,note).sortedWith(projectOrder))
        assertTrue(note.matches("正文"))
        assertEquals("未分组",pg.folder)
        assertTrue(kotlin.math.abs(modifiedNow()+978307200-System.currentTimeMillis()/1000.0)<2)
    }
    private fun response(notes:JSONArray)=JSONObject().put("hosts",JSONArray()).put("postgres",JSONArray()).put("authenticators",JSONArray())
        .put("notes",notes).put("groups",JSONArray(listOf("empty")))
        .put("workspaceBaseline",JSONObject().put("v4",JSONObject()).put("items",JSONObject()).put("groups",JSONArray(listOf("empty"))))
    @Test fun v4RoundTripAndImageLifecycle() {
        val dir=Files.createTempDirectory("workspace").toFile()
        try {
            val images=NoteImages(dir)
            val key=KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
            val cipher=Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE,key) }
            val clear="测试".toByteArray()
            val bytes=cipher.iv+cipher.doFinal(clear)
            val id=MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
            val note=JSONObject().put("text","![](attachment://$id)").put("attachmentKeys",JSONObject().put(id,encode(key.encoded)))
            val notes=JSONArray().put(note).put(note)
            var local=JSONArray()
            var cloud=notes
            var transfers=0
            var removals=0
            val config=JSONObject()
            val sync=WorkspaceSync({ when(it) { NOTES->local.toString();GROUPS->"""["empty"]""";POSTGRES_ACCOUNT->"[]";else->null } },images) { op->
                assertEquals(4,op.getInt("workspaceVersion"))
                if(op.getString("op")=="sync") {
                    assertEquals("empty",op.getJSONArray("groups").getString(0))
                    assertEquals(config.has("workspaceBaseline"),op.has("workspaceBaseline"))
                    assertEquals(local.length(),op.getJSONArray("notes").length())
                    response(cloud)
                } else {
                    assertEquals("s3_attachment",op.getString("op"))
                    assertEquals(id,op.getString("attachment"))
                    if(op.optBoolean("remove")) {
                        removals++
                        if(removals==1) error("offline")
                        JSONObject().put("removed",true)
                    } else { transfers++;JSONObject().put("ciphertext",encode(bytes)) }
                }
            }
            fun roundTrip() {
                val result=sync.run(JSONObject().put("op","sync").put("config",JSONObject()).put("password",newID()),config)
                val updates=workspaceUpdates(result,config)
                local=JSONArray(updates.getValue(NOTES))
                images.prune(imageKeys(local).keys)
            }
            roundTrip()
            assertEquals(0,transfers)
            images.fetch={ transfers++;bytes }
            repeat(2) { assertArrayEquals(clear,images.load(id,encode(key.encoded))) }
            assertEquals(1,transfers)
            cloud=JSONArray().put(note)
            roundTrip()
            assertEquals(0,removals)
            assertEquals(1,transfers)
            cloud=JSONArray()
            roundTrip()
            assertEquals(0,dir.listFiles()!!.size)
            assertEquals(1,config.getJSONArray("pendingRemoval").length())
            roundTrip()
            assertEquals(2,removals)
            assertEquals(0,config.getJSONArray("pendingRemoval").length())
            assertThrows(IllegalArgumentException::class.java) { images.cache(id,encode(key.encoded),bytes.reversedArray()) }
        } finally { dir.deleteRecursively() }
    }
    @Test fun incrementalLocalBodies() {
        val dir=Files.createTempDirectory("note-bodies").toFile()
        try {
            val storage=NoteBodies(dir)
            val legacy=JSONArray().put(JSONObject().put("id",newID()).put("text","first body"))
                .put(JSONObject().put("id",newID()).put("text","second body"))
            val disk=storage.stage(legacy.toString(),legacy.toString())
            assertFalse(disk.contains("first body"))
            val files=dir.listFiles()!!.toSet()
            assertEquals(2,files.size)
            legacy.getJSONObject(0).put("text","edited")
            val next=storage.stage(disk,legacy.toString())
            assertEquals("first body",JSONArray(storage.restore(disk)).getJSONObject(0).getString("text"))
            storage.retire(disk,next)
            assertEquals(1,files.count { it.exists() })
            assertEquals("edited",JSONArray(storage.restore(next)).getJSONObject(0).getString("text"))
            dir.listFiles()!!.first().writeBytes(ByteArray(28))
            assertThrows(Exception::class.java) { storage.restore(next) }
        } finally { dir.deleteRecursively() }
    }
    @Test fun missingKeyStopsBeforeUpload() {
        val dir=Files.createTempDirectory("workspace").toFile()
        try {
            val notes=JSONArray().put(JSONObject().put("text","attachment://"+"a".repeat(64)))
            val sync=WorkspaceSync({ if(it==NOTES) notes.toString() else null },NoteImages(dir)) { error("unexpected transfer") }
            assertThrows(IllegalArgumentException::class.java) { sync.run(JSONObject().put("op","onedrive_sync"),null) }
        } finally { dir.deleteRecursively() }
    }
}
