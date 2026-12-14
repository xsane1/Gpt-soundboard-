package com.soundboardx

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import android.os.Debug
import android.os.SystemClock
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

// Protect only premium access. Never perform checks on audio playback.
internal class SoundboardPremiumSecurity(private val context: Context) {
    private val record = AtomicFile(File(context.noBackupFilesDir, "premium-access-v4"))
    private val alias = "soundboard_premium_access_v4"
    private val aad = (context.packageName + ":premium-access-v4").toByteArray(Charsets.UTF_8)
    private val maxDuration = 48L * 60 * 60 * 1000

    private fun bootCount(): Int = Settings.Global.getInt(context.contentResolver, "boot_count", -1)

    @Suppress("DEPRECATION")
    private fun signatureAllowed(newGrant: Boolean): Boolean {
        val info = context.packageManager.getApplicationInfo(context.packageName, PackageManager.GET_META_DATA)
        val production = info.metaData?.getBoolean("com.soundboardx.PREMIUM_PRODUCTION", false) == true
        if (production && newGrant &&
            ((info.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0 || Debug.isDebuggerConnected() || Debug.waitingForDebugger())) {
            return false
        }
        val pins = info.metaData?.getString("com.soundboardx.PLAY_SIGNING_SHA256")
            .orEmpty().removePrefix("sha256:").split(",").filter { it.isNotBlank() }.toSet()
        // Test builds and unconfigured Play builds intentionally have no pin.
        if (pins.isEmpty()) return true
        val signatures = if (Build.VERSION.SDK_INT >= 28) {
            context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                .signingInfo?.apkContentsSigners
        } else {
            context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_SIGNATURES).signatures
        }
        if (signatures.isNullOrEmpty()) return false
        return signatures.all { signature ->
            val digest = MessageDigest.getInstance("SHA-256").digest(signature.toByteArray())
                .joinToString("") { "%02x".format(it.toInt() and 0xff) }
            digest in pins
        }
    }

    private fun key(create: Boolean): SecretKey? {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = store.getKey(alias, null) as? SecretKey
        if (existing != null || !create) return existing
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build())
        return generator.generateKey()
    }

    private fun encrypt(data: ByteArray, secret: SecretKey): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secret)
        cipher.updateAAD(aad)
        val iv = cipher.iv
        require(iv.size == 12)
        return iv + cipher.doFinal(data)
    }

    private fun decode(secret: SecretKey): JSONObject? {
        if (!record.baseFile.exists() && !File(record.baseFile.path + ".bak").exists()) return null
        val bytes = record.readFully()
        if (bytes.size !in 29..2048) return null
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, secret, GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
        cipher.updateAAD(aad)
        return JSONObject(String(cipher.doFinal(bytes.copyOfRange(12, bytes.size)), Charsets.UTF_8))
    }

    @Synchronized
    fun ready(): Boolean = try {
        // Check before an ad is shown, not after a reward is earned.
        signatureAllowed(true) && bootCount() >= 0 &&
            encrypt(byteArrayOf(1), requireNotNull(key(true))).isNotEmpty() &&
            context.noBackupFilesDir.canWrite()
    } catch (_: Exception) { false }

    @Synchronized
    fun read(): Map<String, Any>? {
        return try {
            if (!signatureAllowed(false)) return null
            val data = decode(key(false) ?: return null) ?: return null
            val boot = bootCount()
            val until = data.getLong("until")
            val now = SystemClock.elapsedRealtime()
            if (boot < 0 || data.getInt("boot") != boot || until <= now || until - now > maxDuration) return null
            mapOf("until" to until, "extended" to data.getBoolean("extended"), "boot" to boot)
        } catch (_: Exception) { null }
    }

    @Synchronized
    fun save(until: Long, extended: Boolean, expectedBoot: Int): Boolean {
        return try {
            if (!signatureAllowed(true)) return false
            val boot = bootCount()
            val now = SystemClock.elapsedRealtime()
            if (boot < 0 || boot != expectedBoot || until <= now || until - now > maxDuration) return false
            val secret = requireNotNull(key(true))
            val data = JSONObject().put("until", until).put("extended", extended).put("boot", boot)
            val bytes = encrypt(data.toString().toByteArray(Charsets.UTF_8), secret)
            val stream = record.startWrite()
            try {
                stream.write(bytes)
                record.finishWrite(stream)
            } catch (_: Exception) {
                record.failWrite(stream)
                return false
            }
            val saved = decode(secret) ?: return false
            saved.getLong("until") == until && saved.getBoolean("extended") == extended && saved.getInt("boot") == boot
        } catch (_: Exception) { false }
    }
}
