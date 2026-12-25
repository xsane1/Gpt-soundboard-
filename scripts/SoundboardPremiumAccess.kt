package com.soundboardx

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.SystemClock
import android.provider.Settings
import android.util.AtomicFile
import com.google.android.gms.tasks.Task
import com.google.android.gms.tasks.Tasks
import com.google.android.gms.time.TrustedTime
import com.google.android.gms.time.TrustedTimeClient
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.util.concurrent.TimeUnit

// Local rewarded access. Same-boot playback uses elapsedRealtime, and a
// Google Play Services trusted UTC expiry permits recovery across reboots.
// No adjustable wall clock, subscription server, or audio-path network call.
internal class SoundboardPremiumAccess(private val context: Context) {
    private val record = AtomicFile(File(context.noBackupFilesDir, "premium-access-local-v1"))
    private val fallbackCooldown = AtomicFile(File(context.noBackupFilesDir, "premium-fallback-cooldown-v1"))
    private var timeClient: Task<TrustedTimeClient>? = null
    private var anchor: Anchor? = null

    private data class Anchor(val boot: Int, val elapsed: Long, val utc: Long)
    private data class Snapshot(val boot: Int, val until: Long, val rewardCount: Int,
        val utcUntil: Long, val maxRemaining: Long)

    private fun bootCount(): Int = Settings.Global.getInt(context.contentResolver, "boot_count", -1)

    // Start the Google time client without waiting for a signal during the
    // initial native read. First-time unlocks can reuse this in-flight client.
    private fun warmTimeClient() {
        try {
            if (timeClient == null || timeClient?.let { it.isComplete && !it.isSuccessful } == true) {
                timeClient = TrustedTime.createClient(context.applicationContext)
            }
        } catch (_: Exception) { /* preflight will retry */ }
    }

    // Called only from a background MethodChannel worker, on reward preflight,
    // legacy migration or actual reboot recovery. No client wall-clock fallback.
    private fun trustedAnchor(boot: Int): Anchor? {
        return try {
            val task = timeClient?.takeUnless { it.isComplete && !it.isSuccessful }
                ?: TrustedTime.createClient(context.applicationContext).also { timeClient = it }
            val client = Tasks.await(task, 3000, TimeUnit.MILLISECONDS)
            repeat(9) { attempt ->
                val utc = client.computeCurrentUnixEpochMillis()
                if (utc != null && SoundboardPremiumTimer.validUtc(utc)) {
                    val elapsed = SystemClock.elapsedRealtime()
                    if (bootCount() != boot) return null
                    return Anchor(boot, elapsed, utc)
                }
                if (attempt < 8) Thread.sleep(250)
            }
            null
        } catch (_: Exception) { null }
    }

    private fun readRecord(): Snapshot? {
        val bytes = try { record.readFully() } catch (_: FileNotFoundException) { return null }
        if (bytes.size !in 1..2048) return null
        return try {
            val data = JSONObject(String(bytes, Charsets.UTF_8))
            val boot = data.getInt("boot")
            val until = data.getLong("until")
            val maxRemaining = data.optLong("maxRemaining", 0)
            val legacyRemaining = if (boot == bootCount())
                maxOf(maxRemaining, until - SystemClock.elapsedRealtime()) else maxRemaining
            val count = if (data.has("rewardCount")) {
                val stored = data.optInt("rewardCount", -1)
                if (stored == 0 && data.optBoolean("fallback", false) &&
                    maxRemaining in 1..SoundboardPremiumTimer.FALLBACK_MS) 0
                else if (stored in 1..SoundboardPremiumTimer.MAX_REWARD_ADS) stored
                else SoundboardPremiumTimer.MAX_REWARD_ADS
            } else SoundboardPremiumTimer.legacyRewardCount(data.optBoolean("extended", false), legacyRemaining)
            Snapshot(boot, until, count, data.optLong("utcUntil", 0), maxRemaining)
        } catch (_: Exception) { null }
    }

    private fun writeRecord(value: Snapshot): Boolean {
        val bytes = JSONObject().put("until", value.until).put("rewardCount", value.rewardCount)
            .put("fallback", value.rewardCount == 0)
            .put("extended", value.rewardCount > 1) // older test APK compatibility
            .put("boot", value.boot).put("utcUntil", value.utcUntil)
            .put("maxRemaining", value.maxRemaining).toString().toByteArray(Charsets.UTF_8)
        return try {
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

    private fun active(value: Snapshot, needsAnchor: Boolean = false): Map<String, Any> =
        mapOf("status" to "active", "until" to value.until, "rewardCount" to value.rewardCount,
            "boot" to value.boot, "needsAnchor" to needsAnchor)

    private fun pending(): Map<String, Any> = mapOf("status" to "pending")
    private fun none(): Map<String, Any> = mapOf("status" to "none")

    @Synchronized
    fun read(): Map<String, Any> {
        return try {
            val saved = readRecord() ?: run {
                warmTimeClient()
                return none()
            }
            val boot = bootCount()
            if (boot < 0) return pending()
            val now = SystemClock.elapsedRealtime()
            if (saved.boot == boot) {
                if (!SoundboardPremiumTimer.validRemaining(saved.until - now)) return none()
                if (SoundboardPremiumTimer.validUtc(saved.utcUntil) &&
                    SoundboardPremiumTimer.validRemaining(saved.maxRemaining)) return active(saved)
                // Upgrade existing usable, boot-scoped grants without an ad.
                val time = trustedAnchor(boot) ?: return active(saved, true)
                val remaining = saved.until - time.elapsed
                if (!SoundboardPremiumTimer.validRemaining(remaining)) return none()
                val utcUntil = SoundboardPremiumTimer.trustedExpiry(time.utc, time.elapsed, saved.until)
                if (utcUntil == 0L) return active(saved, true)
                val migrated = saved.copy(utcUntil = utcUntil, maxRemaining = remaining)
                return if (writeRecord(migrated)) active(migrated) else active(saved, true)
            }
            // A legacy record that already crossed a reboot has no UTC
            // deadline to recover; never invent additional earned hours.
            if (!SoundboardPremiumTimer.validUtc(saved.utcUntil) ||
                !SoundboardPremiumTimer.validRemaining(saved.maxRemaining)) return none()
            val time = trustedAnchor(boot) ?: return pending()
            val until = SoundboardPremiumTimer.restore(saved.utcUntil, time.utc, time.elapsed, saved.maxRemaining)
            if (until < 0) return pending()
            if (until == 0L) {
                record.delete()
                return none()
            }
            val restored = saved.copy(boot = boot, until = until, maxRemaining = until - time.elapsed)
            // Preserve the original UTC deadline and reward count.
            if (!writeRecord(restored)) return pending()
            active(restored)
        } catch (_: Exception) { pending() }
    }

    // Obtain an anchor BEFORE offering an ad, so an earned reward can be
    // committed without relying on network availability after the ad closes.
    @Synchronized
    fun prepare(expectedBoot: Int): Boolean {
        return try {
            val boot = bootCount()
            if (boot < 0 || boot != expectedBoot) return false
            val now = SystemClock.elapsedRealtime()
            val saved = readRecord()
            if (saved != null && saved.boot != boot && SoundboardPremiumTimer.validUtc(saved.utcUntil) &&
                SoundboardPremiumTimer.validRemaining(saved.maxRemaining)) return false
            if (saved != null && saved.boot == boot &&
                SoundboardPremiumTimer.validUtc(saved.utcUntil) &&
                SoundboardPremiumTimer.validRemaining(saved.until - now)) {
                val utc = saved.utcUntil - (saved.until - now)
                if (!SoundboardPremiumTimer.validUtc(utc)) return false
                anchor = Anchor(boot, now, utc)
                return true
            }
            anchor = trustedAnchor(boot)
            anchor != null
        } catch (_: Exception) { false }
    }

    @Synchronized
    fun save(until: Long, rewardCount: Int, expectedBoot: Int): Boolean {
        return try {
            val boot = bootCount()
            val now = SystemClock.elapsedRealtime()
            val remaining = until - now
            if (boot < 0 || boot != expectedBoot || !SoundboardPremiumTimer.validRewardGrant(remaining, rewardCount)) return false
            val time = anchor?.takeIf { it.boot == boot && now >= it.elapsed } ?: return false
            val utcNow = time.utc + (now - time.elapsed)
            val utcUntil = SoundboardPremiumTimer.trustedExpiry(utcNow, now, until)
            if (utcUntil == 0L) return false
            writeRecord(Snapshot(boot, until, rewardCount, utcUntil, remaining))
        } catch (_: Exception) { false }
    }

    // Separate courtesy grant: never counted as a watched ad. The cooldown
    // is saved before access so a crash cannot produce repeat grants.
    @Synchronized
    fun grantFallback(expectedBoot: Int): Long? {
        return try {
            val boot = bootCount()
            val now = SystemClock.elapsedRealtime()
            if (boot < 0 || boot != expectedBoot) return null
            val network = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val caps = network.getNetworkCapabilities(network.activeNetwork) ?: return null
            if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) ||
                !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) return null
            val time = anchor?.takeIf { it.boot == boot && now >= it.elapsed } ?: return null
            val utc = time.utc + (now - time.elapsed)
            val last = try {
                String(fallbackCooldown.readFully(), Charsets.UTF_8).toLongOrNull() ?: return null
            } catch (_: FileNotFoundException) { 0L }
            if (!SoundboardPremiumTimer.fallbackEligible(utc, last)) return null
            val saved = readRecord()
            if (saved != null && (if (saved.boot == boot) saved.until > now else saved.utcUntil > utc)) return null
            val until = now + SoundboardPremiumTimer.FALLBACK_MS
            val utcUntil = SoundboardPremiumTimer.trustedExpiry(utc, now, until)
            if (utcUntil == 0L) return null
            val stream = fallbackCooldown.startWrite()
            try {
                stream.write(utc.toString().toByteArray(Charsets.UTF_8))
                fallbackCooldown.finishWrite(stream)
            } catch (_: Exception) {
                fallbackCooldown.failWrite(stream)
                return null
            }
            if (writeRecord(Snapshot(boot, until, 0, utcUntil, SoundboardPremiumTimer.FALLBACK_MS))) until else null
        } catch (_: Exception) { null }
    }

    @Synchronized
    fun close() {
        val task = timeClient
        timeClient = null
        anchor = null
        task?.addOnSuccessListener { client -> client.dispose() }
    }
}
