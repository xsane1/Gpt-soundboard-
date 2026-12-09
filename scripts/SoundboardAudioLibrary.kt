package com.soundboardx

import android.Manifest
import android.app.Activity
import android.content.ContentUris
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.StatFs
import android.provider.MediaStore
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodChannel
import java.io.File

class SoundboardAudioLibrary(private val activity: Activity) {
    private val permissionCode = 7313
    private val storageReserve = 16L * 1024 * 1024
    private class StorageFull : java.io.IOException("Not enough phone storage.")
    private var pending: MethodChannel.Result? = null
    private val extensions = setOf("mp3", "wav", "m4a", "aac", "flac", "ogg", "opus", "amr")
    private val permission: String
        get() = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_AUDIO
                else Manifest.permission.READ_EXTERNAL_STORAGE

    fun list(requestPermission: Boolean, result: MethodChannel.Result) {
        if (activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) {
            query(result)
        } else if (!requestPermission) {
            result.success(null)
        } else if (pending != null) {
            result.error("busy", "Permission request already running.", null)
        } else {
            pending = result
            try {
                activity.requestPermissions(arrayOf(permission), permissionCode)
            } catch (e: Exception) {
                pending = null
                result.error("permission", e.message, null)
            }
        }
    }

    fun onPermissions(request: Int, grants: IntArray): Boolean {
        if (request != permissionCode) return false
        val result = pending
        pending = null
        if (result != null) {
            if (grants.firstOrNull() == PackageManager.PERMISSION_GRANTED) query(result)
            else result.success(null)
        }
        return true
    }

    private fun query(result: MethodChannel.Result) {
        Thread {
            try {
                val rows = ArrayList<Map<String, Any>>()
                val modern = Build.VERSION.SDK_INT >= 29
                val volumes = if (modern) MediaStore.getExternalVolumeNames(activity)
                    else setOf("external")
                val folderColumn = if (modern) "relative_path" else "_data"
                val projection = arrayOf("_id", "_display_name", "duration", "date_added", folderColumn)
                for (volume in volumes) {
                    val collection = MediaStore.Audio.Media.getContentUri(volume)
                    activity.contentResolver.query(collection, projection, null, null, "date_added DESC")?.use { cursor ->
                        while (cursor.moveToNext()) {
                            val name = cursor.getString(1) ?: continue
                            if (name.substringAfterLast('.', "").lowercase() !in extensions) continue
                            val folder = cursor.getString(4).orEmpty()
                            rows.add(mapOf(
                                "uri" to ContentUris.withAppendedId(collection, cursor.getLong(0)).toString(),
                                "name" to name,
                                "duration" to cursor.getLong(2),
                                "added" to cursor.getLong(3),
                                "folder" to if (modern) folder.trimEnd('/') else File(folder).parent.orEmpty()
                            ))
                        }
                    }
                }
                activity.runOnUiThread { result.success(rows) }
            } catch (e: Exception) {
                activity.runOnUiThread { result.error("audio_library", e.message, null) }
            }
        }.start()
    }

    fun copy(uriText: String?, destination: String?, result: MethodChannel.Result) {
        Thread {
            try {
                require(activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED)
                val uri = Uri.parse(requireNotNull(uriText))
                require(uri.scheme == "content" && uri.authority == "media" &&
                    uri.pathSegments.size == 4 && uri.pathSegments[1] == "audio" &&
                    uri.pathSegments[2] == "media" && uri.pathSegments[3].toLongOrNull() != null)
                val target = File(requireNotNull(destination)).canonicalFile
                val root = File(activity.applicationInfo.dataDir).canonicalFile
                require(target.path.startsWith(root.path + File.separator) && !target.exists())
                val expected = try {
                    activity.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE),
                        null, null, null)?.use { cursor ->
                        if (cursor.moveToFirst() && !cursor.isNull(0)) cursor.getLong(0) else -1L
                    } ?: -1L
                } catch (_: Exception) { -1L }
                fun freeBytes(): Long = StatFs(target.parentFile!!.absolutePath).availableBytes
                val free = freeBytes()
                if (free < storageReserve || (expected >= 0L && expected > free - storageReserve)) {
                    throw StorageFull()
                }
                val stream = activity.contentResolver.openInputStream(uri)
                    ?: error("Audio no longer available.")
                try {
                    stream.use { input ->
                        target.outputStream().use { output ->
                            val buffer = ByteArray(64 * 1024)
                            var sinceCheck = 0L
                            while (true) {
                                val count = input.read(buffer)
                                if (count < 0) break
                                output.write(buffer, 0, count)
                                sinceCheck += count.toLong()
                                if (sinceCheck >= 4L * 1024 * 1024) {
                                    if (freeBytes() < storageReserve) throw StorageFull()
                                    sinceCheck = 0L
                                }
                            }
                        }
                    }
                    require(target.length() > 0) { "Empty audio file." }
                } catch (e: Exception) {
                    target.delete()
                    throw e
                }
                activity.runOnUiThread { result.success(true) }
            } catch (e: StorageFull) {
                activity.runOnUiThread { result.error("storage_full", e.message, null) }
            } catch (e: Exception) {
                activity.runOnUiThread { result.error("audio_copy", e.message, null) }
            }
        }.start()
    }
}
