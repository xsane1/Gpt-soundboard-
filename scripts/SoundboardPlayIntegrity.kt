package com.soundboardx

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.AtomicFile
import android.util.Base64
import com.google.android.play.core.integrity.IntegrityManagerFactory
import com.google.android.play.core.integrity.StandardIntegrityManager
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.UUID

internal class SoundboardPlayIntegrity(private val context: Context) {
    private val identity = AtomicFile(File(context.noBackupFilesDir, "premium-server-identity-v1"))
    private val main = Handler(Looper.getMainLooper())
    private val manager by lazy { IntegrityManagerFactory.createStandard(context) }
    private var provider: StandardIntegrityManager.StandardIntegrityTokenProvider? = null
    companion object {
        private val identityLock = Any()
        private const val PROJECT = 266508651140L
    }
    private fun encode(bytes: ByteArray) =
        Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
    private fun secret(): String = synchronized(identityLock) {
        if (identity.baseFile.exists() || File(identity.baseFile.path + ".bak").exists()) {
            val data = identity.readFully()
            require(data.size == 32)
            encode(data)
        } else {
            val data = ByteArray(32).also { SecureRandom().nextBytes(it) }
            val stream = identity.startWrite()
            try {
                stream.write(data)
                identity.finishWrite(stream)
            } catch (e: Exception) {
                identity.failWrite(stream)
                throw e
            }
            encode(data)
        }
    }
    fun installation(result: MethodChannel.Result) {
        Thread {
            val value = try { secret() } catch (_: Exception) { null }
            main.post { result.success(value) }
        }.start()
    }
    fun request(action: String?, result: MethodChannel.Result) {
        if (action != "unlock" && action != "extend") {
            result.success(null)
            return
        }
        Thread {
            try {
                val secret = secret()
                val session = UUID.randomUUID().toString()
                val hash = encode(MessageDigest.getInstance("SHA-256").digest(
                    ("soundboardx:v1:session:" + secret + ":" + session + ":" + action).toByteArray(Charsets.UTF_8)))
                main.post { requestToken(secret, session, hash, result) }
            } catch (_: Exception) { main.post { result.success(null) } }
        }.start()
    }
    private fun requestToken(secret: String, session: String, hash: String, result: MethodChannel.Result) {
        fun issue(p: StandardIntegrityManager.StandardIntegrityTokenProvider) {
            try {
                p.request(StandardIntegrityManager.StandardIntegrityTokenRequest.builder()
                    .setRequestHash(hash).build())
                    .addOnSuccessListener { token ->
                        result.success(mapOf("installationSecret" to secret, "sessionId" to session,
                            "integrityToken" to token.token()))
                    }.addOnFailureListener {
                        provider = null
                        result.success(null)
                    }
            } catch (_: Exception) { provider = null; result.success(null) }
        }
        try {
            val ready = provider
            if (ready != null) { issue(ready); return }
            manager.prepareIntegrityToken(StandardIntegrityManager.PrepareIntegrityTokenRequest.builder()
                .setCloudProjectNumber(PROJECT).build())
                .addOnSuccessListener { p -> provider = p; issue(p) }
                .addOnFailureListener { result.success(null) }
        } catch (_: Exception) { result.success(null) }
    }
}
