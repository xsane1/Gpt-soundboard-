package com.soundboardx

import android.app.Activity
import android.content.Intent
import android.content.ClipData
import androidx.core.content.FileProvider
import android.net.Uri
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

// Android Storage Access Framework: only the file chosen by the user is accessed.
class SoundboardBackup(private val activity: Activity) {
    private val createCode = 7311
    private val restoreCode = 7312
    private var pending: MethodChannel.Result? = null
    private var args: Map<*, *>? = null
    private val maxTotal = 2L * 1024 * 1024 * 1024
    private val maxAudio = 512L * 1024 * 1024
    private val maxManifest = 4L * 1024 * 1024
    private val maxEntries = 256 * 50 + 1
    private val safeName = Regex("[A-Za-z0-9_][A-Za-z0-9_.-]{0,159}")

    fun start(method: String, arguments: Map<*, *>?, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("busy", "A backup operation is already running.", null)
            return
        }
        if (arguments == null) {
            result.error("invalid", "Missing backup arguments.", null)
            return
        }
        pending = result
        args = arguments
        if (method == "backupShare") {
            shareZip(arguments)
            return
        }
        try {
            val export = method == "backupCreate"
            val intent = Intent(if (export) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType(if (export) "application/zip" else "*/*")
            if (export) intent.putExtra(Intent.EXTRA_TITLE, arguments["name"] as String)
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, if (export) createCode else restoreCode)
        } catch (e: Exception) {
            finish(null, e)
        }
    }

    fun onResult(request: Int, code: Int, data: Intent?): Boolean {
        if (request != createCode && request != restoreCode) return false
        if (pending == null) return true
        val uri = data?.data
        if (code != Activity.RESULT_OK || uri == null) {
            finish(false, null)
            return true
        }
        val options = args ?: emptyMap<Any, Any>()
        Thread {
            try {
                if (request == createCode) exportZip(uri, options)
                else importZip(uri, options)
                activity.runOnUiThread { finish(true, null) }
            } catch (e: Exception) {
                activity.runOnUiThread { finish(null, e) }
            }
        }.start()
        return true
    }

    private fun finish(value: Boolean?, error: Exception?) {
        val callback = pending
        pending = null
        args = null
        if (error == null) callback?.success(value)
        else callback?.error("backup_failed", error.message ?: "Backup operation failed.", null)
    }

    private fun copyBounded(input: InputStream, output: OutputStream, limit: Long, crc: CRC32? = null): Long {
        val buffer = ByteArray(64 * 1024)
        var total = 0L
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            total += count
            require(total <= limit) { "Backup exceeds the supported size limit." }
            crc?.update(buffer, 0, count)
            output.write(buffer, 0, count)
        }
        return total
    }

    private fun validName(name: String): Boolean = safeName.matches(name) && !name.contains("..")

    private fun exportZip(uri: Uri, options: Map<*, *>) {
        val output = activity.contentResolver.openOutputStream(uri, "wt")
            ?: error("Cannot open backup destination.")
        output.use { writeZip(it, options) }
    }

    private fun shareZip(options: Map<*, *>) {
        Thread {
            var folder: File? = null
            try {
                val root = File(activity.cacheDir, "shared_banks")
                require(root.isDirectory || root.mkdirs()) { "Cannot prepare share storage." }
                // Retain recent shares while receiving apps finish reading their URIs.
                val cutoff = System.currentTimeMillis() - 7L * 24 * 60 * 60 * 1000
                root.listFiles()?.filter { it.lastModified() < cutoff }?.forEach { it.deleteRecursively() }
                val temp = File.createTempFile("bank_", ".tmp", root)
                require(temp.delete() && temp.mkdir()) { "Cannot prepare bank ZIP." }
                folder = temp
                val name = options["name"] as String
                require(validName(name) && name.endsWith(".zip")) { "Invalid ZIP filename." }
                val zip = File(temp, name)
                zip.outputStream().use { writeZip(it, options) }
                val uri = FileProvider.getUriForFile(activity, activity.packageName + ".bankshare", zip)
                val text = options["text"] as String
                activity.runOnUiThread {
                    try {
                        val intent = Intent(Intent.ACTION_SEND).apply {
                            type = "application/zip"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            putExtra(Intent.EXTRA_TEXT, text)
                            putExtra(Intent.EXTRA_SUBJECT, "Soundboard X - Shared Sound Bank")
                            clipData = ClipData.newUri(activity.contentResolver, name, uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        activity.startActivity(Intent.createChooser(intent, "Share sound bank"))
                        finish(true, null)
                    } catch (e: Exception) {
                        temp.deleteRecursively()
                        finish(null, e)
                    }
                }
            } catch (e: Exception) {
                folder?.deleteRecursively()
                activity.runOnUiThread { finish(null, e) }
            }
        }.start()
    }

    private fun writeZip(output: OutputStream, options: Map<*, *>) {
        val root = File(options["root"] as String)
        val manifest = (options["manifest"] as String).toByteArray(Charsets.UTF_8)
        val names = (options["files"] as List<*>).map { it as String }
        require(manifest.size.toLong() <= maxManifest && names.size < maxEntries && names.toSet().size == names.size)
        var total = manifest.size.toLong()
        for (name in names) {
            require(validName(name)) { "Invalid audio filename." }
            val file = File(root, name)
            require(file.isFile && file.length() in 1..maxAudio) { "Missing audio or file too large: $name" }
            total += file.length()
            require(total <= maxTotal) { "Backup exceeds 2 GB." }
        }
        ZipOutputStream(output.buffered()).use { zip ->
            zip.putNextEntry(ZipEntry("manifest.json"))
            zip.write(manifest)
            zip.closeEntry()
            for (name in names) {
                zip.putNextEntry(ZipEntry("audio/$name"))
                File(root, name).inputStream().use { copyBounded(it, zip, maxAudio) }
                zip.closeEntry()
            }
        }
    }

    private fun importZip(uri: Uri, options: Map<*, *>) {
        val stage = File(options["stage"] as String)
        require(stage.isDirectory)
        val archive = File(stage, "input.zip")
        val audio = File(stage, "audio")
        require(audio.mkdir())
        try {
            val input = activity.contentResolver.openInputStream(uri) ?: error("Cannot open backup.")
            input.use { source ->
                archive.outputStream().use { copyBounded(source, it, maxTotal + 32L * 1024 * 1024) }
            }
            ZipFile(archive).use { zip ->
                require(zip.size() in 1..maxEntries) { "Invalid number of backup entries." }
                var total = 0L
                val seen = HashSet<String>()
                val entries = zip.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    val name = entry.name
                    require(!entry.isDirectory && seen.add(name)) { "Invalid or duplicate backup entry." }
                    val manifest = name == "manifest.json"
                    val fileName = if (manifest) name else name.removePrefix("audio/")
                    require(manifest || (name.startsWith("audio/") && validName(fileName))) { "Unexpected backup entry." }
                    val limit = if (manifest) maxManifest else maxAudio
                    require(entry.size in 1..limit && entry.size <= maxTotal - total) { "Invalid backup entry size." }
                    val file = File(if (manifest) stage else audio, fileName)
                    val crc = CRC32()
                    val count = zip.getInputStream(entry).use { source ->
                        file.outputStream().use { copyBounded(source, it, minOf(limit, maxTotal - total), crc) }
                    }
                    require(count == entry.size && crc.value == entry.crc) { "Backup is damaged." }
                    total += count
                }
                require(seen.contains("manifest.json")) { "Not a Soundboard X backup." }
            }
        } finally {
            archive.delete()
        }
    }
}
