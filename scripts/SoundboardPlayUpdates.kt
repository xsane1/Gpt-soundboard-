package com.soundboardx

import android.app.Activity
import com.google.android.play.core.appupdate.AppUpdateManagerFactory
import com.google.android.play.core.appupdate.AppUpdateOptions
import com.google.android.play.core.install.InstallStateUpdatedListener
import com.google.android.play.core.install.model.AppUpdateType
import com.google.android.play.core.install.model.InstallStatus
import com.google.android.play.core.install.model.UpdateAvailability
import io.flutter.plugin.common.MethodChannel

// Play owns package identity, release eligibility, download and installation.
// Never download an APK or request permission to install unknown apps.
class SoundboardPlayUpdates(private val activity: Activity, private val channel: MethodChannel) {
    private val manager = AppUpdateManagerFactory.create(activity.applicationContext)
    private val options = AppUpdateOptions.newBuilder(AppUpdateType.FLEXIBLE).build()
    private var closed = false
    private var flowRunning = false
    private val listener = InstallStateUpdatedListener { state ->
        if (!closed) {
            val status = when (state.installStatus()) {
                InstallStatus.DOWNLOADED -> "ready"
                InstallStatus.DOWNLOADING, InstallStatus.PENDING -> "downloading"
                InstallStatus.INSTALLING -> "installing"
                InstallStatus.FAILED, InstallStatus.CANCELED -> "failed"
                else -> "changed"
            }
            val data = mapOf("status" to status, "bytes" to state.bytesDownloaded(),
                "total" to state.totalBytesToDownload())
            activity.runOnUiThread { if (!closed) channel.invokeMethod("state", data) }
        }
    }
    init {
        manager.registerListener(listener)
        channel.setMethodCallHandler { call, result ->
            if (closed) result.error("closed", "Update service closed", null)
            else when (call.method) {
                "check" -> check(result)
                "start" -> start(result)
                "complete" -> complete(result)
                else -> result.notImplemented()
            }
        }
    }
    private fun check(result: MethodChannel.Result) {
        try {
            manager.appUpdateInfo.addOnSuccessListener { info ->
                val availability = info.updateAvailability()
                val status = when (info.installStatus()) {
                    InstallStatus.DOWNLOADED -> "ready"
                    InstallStatus.DOWNLOADING, InstallStatus.PENDING -> "downloading"
                    InstallStatus.INSTALLING -> "installing"
                    else -> when {
                        availability == UpdateAvailability.UPDATE_AVAILABLE && info.isUpdateTypeAllowed(options) -> "available"
                        availability == UpdateAvailability.UPDATE_AVAILABLE -> "store"
                        availability == UpdateAvailability.UPDATE_NOT_AVAILABLE -> "none"
                        else -> "unknown"
                    }
                }
                val version = if (availability == UpdateAvailability.UPDATE_AVAILABLE ||
                    availability == UpdateAvailability.DEVELOPER_TRIGGERED_UPDATE_IN_PROGRESS ||
                    status == "ready" || status == "downloading") info.availableVersionCode() else 0
                result.success(mapOf("status" to status, "version" to version,
                    "bytes" to info.bytesDownloaded(), "total" to info.totalBytesToDownload()))
            }.addOnFailureListener { result.error("play_check", "Google Play update check unavailable", null) }
        } catch (_: Exception) { result.error("play_check", "Google Play update check unavailable", null) }
    }
    private fun start(result: MethodChannel.Result) {
        if (flowRunning) { result.success("busy"); return }
        flowRunning = true
        fun finish(value: String) { flowRunning = false; result.success(value) }
        try {
            manager.appUpdateInfo.addOnSuccessListener { info ->
                if (closed || activity.isFinishing || activity.isDestroyed || !activity.hasWindowFocus() ||
                    info.updateAvailability() != UpdateAvailability.UPDATE_AVAILABLE ||
                    !info.isUpdateTypeAllowed(options)) { finish("unavailable"); return@addOnSuccessListener }
                try {
                    manager.startUpdateFlow(info, activity, options)
                        .addOnSuccessListener { code -> finish(if (code == Activity.RESULT_OK) "accepted" else if (code == Activity.RESULT_CANCELED) "cancelled" else "failed") }
                        .addOnFailureListener { finish("failed") }
                } catch (_: Exception) { finish("failed") }
            }.addOnFailureListener { finish("failed") }
        } catch (_: Exception) { finish("failed") }
    }
    private fun complete(result: MethodChannel.Result) {
        try {
            manager.appUpdateInfo.addOnSuccessListener { info ->
                if (closed || activity.isFinishing || activity.isDestroyed || !activity.hasWindowFocus() ||
                    info.installStatus() != InstallStatus.DOWNLOADED) {
                    result.success(false)
                    return@addOnSuccessListener
                }
                manager.completeUpdate().addOnSuccessListener { result.success(true) }
                    .addOnFailureListener { result.success(false) }
            }.addOnFailureListener { result.success(false) }
        } catch (_: Exception) { result.success(false) }
    }
    fun close() {
        closed = true
        channel.setMethodCallHandler(null)
        try { manager.unregisterListener(listener) } catch (_: Exception) {}
    }
}
