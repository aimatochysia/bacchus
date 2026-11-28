// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.content.Context
import android.os.Handler
import android.os.Looper
import java.io.File
import java.net.URLDecoder
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import org.mozilla.geckoview.WebResponse

/**
 * Downloads (PLAN.md 3.8). A download first goes to the app's private cache
 * while its SHA-256 is computed; Flutter then checks the hash and URL against
 * the local malware lists and shows warnings, and only if the user saves it is
 * the file copied (through the system picker) to where they choose. Nothing
 * is written to shared storage before that, and no storage permission is used.
 */
class Downloads(context: Context, private val emit: (String, Map<String, Any?>) -> Unit) {
    private class Item(val id: Int, val file: File) {
        @Volatile var cancelled = false
    }

    private val dir = File(context.cacheDir, "downloads").apply {
        deleteRecursively() // leftovers from a previous run
        mkdirs()
    }
    private val items = ConcurrentHashMap<Int, Item>()
    private val main = Handler(Looper.getMainLooper())
    private var nextId = 1

    private fun post(method: String, args: Map<String, Any?>) = main.post { emit(method, args) }

    fun start(tab: Int, private: Boolean, response: WebResponse) {
        val id = nextId++
        val name = fileName(response)
        val mime = response.headers["Content-Type"] ?: response.headers["content-type"] ?: ""
        val size = (response.headers["Content-Length"] ?: response.headers["content-length"])?.toLongOrNull() ?: -1L
        val item = Item(id, File(dir, "$id.part"))
        items[id] = item
        emit(
            "onDownloadStart",
            mapOf(
                "id" to id, "tab" to tab, "private" to private, "name" to name,
                "mime" to mime.substringBefore(';').trim(), "url" to response.uri, "size" to size,
            ),
        )
        val body = response.body
        if (body == null) {
            items.remove(id)
            emit("onDownloadFailed", mapOf("id" to id, "error" to "empty response"))
            return
        }
        Thread {
            val digest = MessageDigest.getInstance("SHA-256")
            var total = 0L
            var lastReport = 0L
            try {
                body.use { input ->
                    item.file.outputStream().use { out ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            if (item.cancelled) throw InterruptedException("cancelled")
                            val n = input.read(buf)
                            if (n < 0) break
                            out.write(buf, 0, n)
                            digest.update(buf, 0, n)
                            total += n
                            val now = System.currentTimeMillis()
                            if (now - lastReport > 250) {
                                lastReport = now
                                post("onDownloadProgress", mapOf("id" to id, "bytes" to total))
                            }
                        }
                    }
                }
                val sha = digest.digest().joinToString("") { "%02x".format(it) }
                post(
                    "onDownloadDone",
                    mapOf("id" to id, "bytes" to total, "sha256" to sha, "path" to item.file.absolutePath),
                )
            } catch (e: Exception) {
                item.file.delete()
                items.remove(id)
                post(
                    "onDownloadFailed",
                    mapOf("id" to id, "error" to if (item.cancelled) "cancelled" else (e.message ?: e.javaClass.simpleName)),
                )
            }
        }.apply { isDaemon = true; setName("bacchus-download-$id") }.start()
    }

    fun cancel(id: Int) {
        items[id]?.cancelled = true
    }

    /** Deletes the cached copy (after it was saved, or when discarded). */
    fun discard(id: Int) {
        items.remove(id)?.let { it.cancelled = true; it.file.delete() }
    }

    fun discardAll() {
        items.keys.toList().forEach(::discard)
    }

    companion object {
        /** File name from Content-Disposition, else the URL path, made safe. */
        fun fileName(response: WebResponse): String {
            val cd = response.headers["Content-Disposition"] ?: response.headers["content-disposition"] ?: ""
            val star = Regex("filename\\*\\s*=\\s*([^']*)'[^']*'([^;]+)", RegexOption.IGNORE_CASE).find(cd)
            val plain = Regex("filename\\s*=\\s*\"?([^\";]+)\"?", RegexOption.IGNORE_CASE).find(cd)
            val raw = when {
                star != null -> runCatching {
                    URLDecoder.decode(star.groupValues[2].trim(), star.groupValues[1].ifBlank { "UTF-8" })
                }.getOrNull()
                plain != null -> plain.groupValues[1].trim()
                else -> null
            } ?: runCatching {
                URLDecoder.decode(response.uri.substringBefore('?').substringBefore('#').substringAfterLast('/'), "UTF-8")
            }.getOrNull()
            return sanitize(raw ?: "")
        }

        fun sanitize(name: String): String {
            val clean = name.replace(Regex("[\\u0000-\\u001f\\u007f/\\\\:*?\"<>|]"), "_")
                .trim().trimStart('.')
                .take(120)
            return clean.ifBlank { "download" }
        }
    }
}
