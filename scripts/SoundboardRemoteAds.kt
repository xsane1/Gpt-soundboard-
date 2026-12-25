package com.soundboardx

import android.content.Context
import com.google.firebase.FirebaseApp
import com.google.firebase.remoteconfig.ConfigUpdate
import com.google.firebase.remoteconfig.ConfigUpdateListener
import com.google.firebase.remoteconfig.ConfigUpdateListenerRegistration
import com.google.firebase.remoteconfig.FirebaseRemoteConfig
import com.google.firebase.remoteconfig.FirebaseRemoteConfigException
import com.google.firebase.remoteconfig.FirebaseRemoteConfigSettings
import io.flutter.plugin.common.EventChannel

// One global banner switch; Firebase is independent of UMP consent.
class SoundboardRemoteAds(private val context: Context) : EventChannel.StreamHandler {
    private companion object {
        const val KEY = "ads_enabled"
        const val REWARDED = "rewarded_ads_enabled"
    }

    private var sink: EventChannel.EventSink? = null
    private var remote: FirebaseRemoteConfig? = null
    private var registration: ConfigUpdateListenerRegistration? = null
    private var generation = 0
    private var fetching = false
    private val refreshWaiters = mutableListOf<(Boolean) -> Unit>()
    private var initialized = false
    private var lastValue = true
    private var lastRewarded = true
    private fun values() = mapOf("banner" to lastValue, "rewarded" to lastRewarded)

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        close()
        sink = events
        val ticket = generation
        try {
            if (FirebaseApp.getApps(context).isEmpty()) {
                // Development build without project configuration.
                events.success(values())
                return
            }
            val config = FirebaseRemoteConfig.getInstance()
            remote = config
            config.ensureInitialized().addOnCompleteListener {
                if (ticket != generation || sink == null) return@addOnCompleteListener
                // Read the previously activated value before any network request.
                publish(config)
                config.setDefaultsAsync(mapOf<String, Any>(KEY to true, REWARDED to true))
                    .addOnCompleteListener defaults@{
                        if (ticket != generation || sink == null) return@defaults
                        config.setConfigSettingsAsync(FirebaseRemoteConfigSettings.Builder()
                            .setMinimumFetchIntervalInSeconds(900L)
                            .setFetchTimeoutInSeconds(10L)
                            .build()).addOnCompleteListener settings@{
                            if (ticket != generation || sink == null) return@settings
                            initialized = true
                            refresh()
                            try {
                                registration = config.addOnConfigUpdateListener(object : ConfigUpdateListener {
                                    override fun onUpdate(configUpdate: ConfigUpdate) {
                                        if (ticket != generation || configUpdate.updatedKeys.none { it == KEY || it == REWARDED }) return
                                        config.activate().addOnCompleteListener {
                                            if (ticket == generation) publish(config)
                                        }
                                    }
                                    override fun onError(error: FirebaseRemoteConfigException) {
                                        // Retain activated value; normal fetch on resume is the fallback.
                                    }
                                })
                            } catch (_: Exception) {
                                // Real-time connection is optional; fetch on resume still works.
                            }
                        }
                    }
            }
        } catch (_: Exception) {
            events.success(values())
        }
    }

    private fun publish(config: FirebaseRemoteConfig) {
        try {
            val value = config.getValue(KEY)
            lastValue = if (value.source == FirebaseRemoteConfig.VALUE_SOURCE_STATIC) true else value.asBoolean()
            val rewarded = config.getValue(REWARDED)
            lastRewarded = if (rewarded.source == FirebaseRemoteConfig.VALUE_SOURCE_STATIC) true else rewarded.asBoolean()
        } catch (_: Exception) {
            // Invalid remote input must not override a previously disabled switch.
        }
        sink?.success(values())
    }

    private fun finishRefresh(ok: Boolean) {
        fetching = false
        val waiters = refreshWaiters.toList()
        refreshWaiters.clear()
        waiters.forEach { it(ok) }
    }

    fun refresh(onComplete: ((Boolean) -> Unit)? = null) {
        val config = remote
        if (config == null || !initialized || sink == null) {
            onComplete?.invoke(false)
            return
        }
        if (onComplete != null) refreshWaiters.add(onComplete)
        if (fetching) return
        val ticket = generation
        fetching = true
        try {
            config.fetchAndActivate().addOnCompleteListener {
                if (ticket == generation) {
                    publish(config)
                    finishRefresh(it.isSuccessful)
                }
            }
        } catch (_: Exception) {
            finishRefresh(false)
        }
    }

    override fun onCancel(arguments: Any?) = close()

    fun close() {
        generation++
        finishRefresh(false)
        registration?.remove()
        registration = null
        sink = null
        remote = null
        initialized = false
        fetching = false
    }
}
