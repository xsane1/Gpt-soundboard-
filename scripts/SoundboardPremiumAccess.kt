package com.soundboardx

import android.content.Context
import android.os.SystemClock
import android.provider.Settings
import android.util.AtomicFile
import org.json.JSONObject
import java.io.File

// Local reward timer only. No signature, debugger, Play Integrity, keystore,
// server, or other anti-modding checks. Do not run this on the audio path.
internal class SoundboardPremiumAccess(private val context: Context) {
    private val record = AtomicFile(File(context.noBackupFilesDir, "premium-access-local-v1"))
    private val maxDuration = 48L * 60 * 60 * 1000

    private fun bootCount(): Int = Settings.Global.getInt(context.contentResolver, "boot_count", -1)

    @Synchronized
    fun read(): Map<String, Any>? = try {
        val boot = bootCount()
        val now = SystemClock.elapsedRealtime()
        val bytes = record.readFully()
        if (bytes.size !in 1..2048) null
        else {
            val data = JSONObject(String(bytes, Charsets.UTF_8))
            val until = data.getLong("until")
            if (boot < 0 || data.getInt("boot") != boot || until <= now || until - now > maxDuration) null
            else mapOf("until" to until, "extended" to data.getBoolean("extended"), "boot" to boot)
        }
    } catch (_: Exception) { null }

    @Synchronized
    fun save(until: Long, extended: Boolean, expectedBoot: Int): Boolean {
        return try {
            val boot = bootCount()
            val now = SystemClock.elapsedRealtime()
            if (boot < 0 || boot != expectedBoot || until <= now || until - now > maxDuration) return false
            val bytes = JSONObject().put("until", until).put("extended", extended).put("boot", boot)
                .toString().toByteArray(Charsets.UTF_8)
            val stream = record.startWrite()
            try {
                stream.write(bytes)
                record.finishWrite(stream)
                true
            } catch (_: Exception) {
                record.failWrite(stream)
                false
            }
        } catch (_: Exception) { false }
    }
}
