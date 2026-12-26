package com.friend.ios

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract as Docs
import android.provider.DocumentsContract.Document as Doc
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors
import org.json.JSONArray
import org.json.JSONObject

/** One private metadata snapshot per owner. No storage permission or long-lived URI grant. */
internal class ThothFileIndex(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "com.thothcraft/file-index")
    private val worker = Executors.newSingleThreadExecutor()
    private var picker: Pair<AtomicFile, MethodChannel.Result>? = null
    private val request = 0x5446

    init {
        channel.setMethodCallHandler { call, reply ->
            val owner = call.argument<String>("owner")
            if (owner.isNullOrBlank()) {
                reply.error("owner", "Sign in first", null)
                return@setMethodCallHandler
            }
            val key = MessageDigest.getInstance("SHA-256").digest(owner.toByteArray()).joinToString("") { "%02x".format(it) }
            val snapshot = AtomicFile(File(activity.noBackupFilesDir, "thoth-index-$key.json"))
            when (call.method) {
                "choose" -> {
                    if (picker != null) reply.error("busy", "Finish the folder selection first", null)
                    else try {
                        picker = snapshot to reply
                        activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }, request)
                    } catch (_: Exception) {
                        picker = null
                        reply.error("picker", "Folder selection unavailable", null)
                    }
                }
                "clear" -> background(reply) { snapshot.delete(); null }
                "search" -> {
                    val query = call.argument<String>("query").orEmpty().trim()
                    background(reply) {
                        val data = if (snapshot.baseFile.exists()) JSONObject(String(snapshot.readFully(), Charsets.UTF_8)) else JSONObject()
                        val rows = data.optJSONArray("names") ?: JSONArray()
                        val hits = mutableListOf<String>()
                        for (i in 0 until rows.length()) {
                            val name = rows.getString(i)
                            if (query.isNotBlank() && name.contains(query, ignoreCase = true)) hits.add(name)
                            if (hits.size == 40) break
                        }
                        mapOf("count" to rows.length(), "results" to hits, "limited" to data.optBoolean("limited"),
                            "updated" to data.optLong("updated"))
                    }
                }
                else -> reply.notImplemented()
            }
        }
    }

    private fun background(reply: MethodChannel.Result, run: () -> Any?) {
        worker.execute {
            try {
                val result = run()
                activity.runOnUiThread { if (!activity.isDestroyed) reply.success(result) }
            } catch (_: Exception) {
                activity.runOnUiThread { if (!activity.isDestroyed) reply.error("index", "Unable to index this folder", null) }
            }
        }
    }

    fun returned(code: Int, result: Int, data: Intent?): Boolean {
        if (code != request) return false
        val (snapshot, reply) = picker ?: return true
        picker = null
        val root = data?.data
        if (result != Activity.RESULT_OK || root == null) reply.success(false)
        else background(reply) {
            val names = JSONArray()
            val seen = mutableSetOf<String>()
            var limited = false
            var chars = 0
            fun walk(id: String, prefix: String, depth: Int) {
                if (!seen.add(id)) return
                if (seen.size > 600) { limited = true; return }
                val uri: Uri = Docs.buildChildDocumentsUriUsingTree(root, id)
                val columns = arrayOf(Doc.COLUMN_DOCUMENT_ID, Doc.COLUMN_DISPLAY_NAME, Doc.COLUMN_MIME_TYPE)
                val cursor = activity.contentResolver.query(uri, columns, null, null, null) ?: error("No listing")
                cursor.use {
                    while (it.moveToNext()) {
                        if (Thread.currentThread().isInterrupted) throw InterruptedException()
                        if (limited) break
                        val name = it.getString(1) ?: continue
                        if (name.startsWith(".") || name in setOf("node_modules","build","__pycache__","dist")) continue
                        if (it.getString(2) == Doc.MIME_TYPE_DIR) {
                            if (depth < 3) walk(it.getString(0), "$prefix$name/", depth + 1)
                        } else {
                            val path = prefix + name
                            chars += path.length
                            if (names.length() >= 5000 || chars > 1000000) { limited = true; break }
                            names.put(path)
                        }
                    }
                }
            }
            walk(Docs.getTreeDocumentId(root), "", 0)
            val bytes = JSONObject().put("names", names).put("limited", limited)
                .put("updated", System.currentTimeMillis()).toString().toByteArray()
            val output = snapshot.startWrite()
            try { output.write(bytes); snapshot.finishWrite(output) }
            catch (e: Exception) { snapshot.failWrite(output); throw e }
            true
        }
        return true
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        picker = null
        worker.shutdownNow()
    }
}
