package com.soundboardx

import android.content.Context
import android.os.Bundle
import com.google.firebase.FirebaseApp
import com.google.firebase.analytics.FirebaseAnalytics
import io.flutter.plugin.common.MethodChannel

// Explicit opt-in, separate from UMP advertising eligibility.
// Only allow fixed event names, bounded error codes and fixed source labels.
class SoundboardRewardAnalytics(context: Context, private val channel: MethodChannel) {
    private val app = context.applicationContext
    private val prefs = app.getSharedPreferences("reward_analytics_choice", Context.MODE_PRIVATE)
    private val allowed = setOf("reward_unlock_tap", "reward_extend_tap", "reward_load_ok", "reward_load_fail", "reward_ad_shown", "reward_show_fail", "reward_earned", "reward_unlock_ok", "reward_extend_ok", "reward_fallback_ok", "reward_unlock_failed", "reward_extend_failed", "reward_unlock_cancelled", "reward_extend_cancelled", "reward_ad_not_completed", "reward_save_failed")
    private val sources = setOf("preload", "watch", "settings", "pad", "effects", "appearance")
    private fun sdk(): FirebaseAnalytics? = try {
        if (FirebaseApp.getApps(app).isEmpty()) null else FirebaseAnalytics.getInstance(app)
    } catch (_: Exception) { null }
    private fun enabled() = prefs.getBoolean("enabled", false)
    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "enabled" -> result.success(enabled() && sdk() != null)
                    "setEnabled" -> {
                        val desired = call.arguments as? Boolean
                        val analytics = sdk()
                        if (desired == null || analytics == null) result.success(false)
                        else if (!prefs.edit().putBoolean("enabled", desired).commit()) result.success(false)
                        else {
                            analytics.setAnalyticsCollectionEnabled(desired)
                            if (!desired) analytics.resetAnalyticsData()
                            result.success(true)
                        }
                    }
                    "event" -> {
                        val name = call.argument<String>("name")
                        if (enabled() && name != null && name in allowed) {
                            val bundle = Bundle()
                            val source = call.argument<String>("source")
                            if (source != null && source in sources) bundle.putString("entry_source", source)
                            val code = call.argument<Number>("code")?.toLong()
                            if (code != null && code in -1000L..1000L) bundle.putLong("sdk_error_code", code)
                            sdk()?.logEvent(name, bundle)
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                // Do not propagate SDK failures to playback or reward logic.
                if (call.method == "event") result.success(null) else result.success(false)
            }
        }
    }
    fun close() { channel.setMethodCallHandler(null) }
}
