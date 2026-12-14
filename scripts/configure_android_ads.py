"""Configure the generated Android Flutter project for AdMob test banners."""
from pathlib import Path
import os
import re
import json
import xml.etree.ElementTree as ET

ANDROID = "http://schemas.android.com/apk/res/android"
ET.register_namespace("android", ANDROID)
TOOLS = "http://schemas.android.com/tools"
ET.register_namespace("tools", TOOLS)
attr = lambda name: f"{{{ANDROID}}}{name}"
PACKAGE_NAME = "com.soundboardx"
path = Path("android/app/src/main/AndroidManifest.xml")
tree = ET.parse(path)
root = tree.getroot()
app = root.find("application")
if app is None:
    raise RuntimeError("Android application element not found")
app.set(attr("label"), "Soundboard X")
# The Flutter project name remains soundpad; Android identity is independent.
main_activities = [a for a in app.findall("activity")
                   if (a.get(attr("name")) or "").endswith(".MainActivity")]
if len(main_activities) != 1:
    raise RuntimeError("Expected one Android MainActivity")
main_activities[0].set(attr("name"), PACKAGE_NAME + ".MainActivity")
# Install the approved launcher artwork after Flutter generates Android files.
launcher_source = Path("scripts/soundboard_launcher.webp")
launcher_target = Path("android/app/src/main/res/mipmap-nodpi/soundboard_launcher.webp")
launcher_target.parent.mkdir(parents=True, exist_ok=True)
launcher_target.write_bytes(launcher_source.read_bytes())
app.set(attr("icon"), "@mipmap/soundboard_launcher")
app.set(attr("roundIcon"), "@mipmap/soundboard_launcher")
if not any(e.get(attr("name")) == "android.permission.INTERNET"
           for e in root.findall("uses-permission")):
    root.insert(0, ET.Element("uses-permission", {
        attr("name"): "android.permission.INTERNET"
    }))
# Read shared audio only for the optional All Audio picker.
for permission_name, max_sdk in [("android.permission.READ_MEDIA_AUDIO", None),
                                 ("android.permission.READ_EXTERNAL_STORAGE", "32")]:
    existing = next((e for e in root.findall("uses-permission")
                     if e.get(attr("name")) == permission_name), None)
    if existing is None:
        existing = ET.Element("uses-permission", {attr("name"): permission_name})
        root.insert(0, existing)
    if max_sdk is not None:
        existing.set(attr("maxSdkVersion"), max_sdk)
meta = next((e for e in app.findall("meta-data")
             if e.get(attr("name")) == "com.google.android.gms.ads.APPLICATION_ID"), None)
if meta is None:
    meta = ET.SubElement(app, "meta-data")
meta.set(attr("name"), "com.google.android.gms.ads.APPLICATION_ID")
play_build = os.environ.get("SOUNDBOARD_PLAY_BUILD") == "1"
# Pin the Play app-signing certificate, not the upload certificate. Test APKs
# deliberately remain usable with their independently generated debug signer.
if play_build:
    ET.SubElement(app, "meta-data", {
        attr("name"): "com.soundboardx.PREMIUM_PRODUCTION",
        attr("value"): "true",
    })
    pins = [x.strip().replace(":", "").lower() for x in
            os.environ.get("PLAY_APP_SIGNING_SHA256", "").split(",") if x.strip()]
    if pins and not all(re.fullmatch(r"[a-f0-9]{64}", x) for x in pins):
        raise RuntimeError("Invalid Play app-signing SHA-256 certificate fingerprint")
    if pins:
        ET.SubElement(app, "meta-data", {
            attr("name"): "com.soundboardx.PLAY_SIGNING_SHA256",
            attr("value"): "sha256:" + ",".join(pins),
        })
    else:
        print("::warning::Play signing fingerprint not set; runtime certificate pinning is disabled.")
app_id = os.environ.get("ADMOB_APP_ID", "") if play_build else "ca-app-pub-3940256099942544~3347511713"
if not re.fullmatch(r"ca-app-pub-\d{16}~\d{10}", app_id) or (play_build and app_id.startswith("ca-app-pub-3940256099942544~")):
    raise RuntimeError("Configure the production AdMob app ID before building for Play.")
meta.set(attr("value"), app_id)
# Audio import and playback do not need these sensitive permissions, including
# if an optional transitive SDK tries to contribute them.
for permission_name in ("MANAGE_EXTERNAL_STORAGE", "WRITE_EXTERNAL_STORAGE",
                        "READ_MEDIA_IMAGES", "READ_MEDIA_VIDEO", "READ_MEDIA_VISUAL_USER_SELECTED",
                        "RECORD_AUDIO", "CAMERA", "ACCESS_FINE_LOCATION", "ACCESS_COARSE_LOCATION",
                        "ACCESS_BACKGROUND_LOCATION", "READ_PHONE_STATE"):
    name = "android.permission." + permission_name
    for entry in list(root.findall("uses-permission")):
        if entry.get(attr("name")) == name:
            root.remove(entry)
    root.insert(0, ET.Element("uses-permission", {
        attr("name"): name, "{" + TOOLS + "}node": "remove"
    }))
# Expose only temporary shared bank ZIPs, with per-intent read permission.
share_provider = ET.SubElement(app, "provider", {
    attr("name"): "androidx.core.content.FileProvider",
    attr("authorities"): PACKAGE_NAME + ".bankshare",
    attr("exported"): "false",
    attr("grantUriPermissions"): "true",
})
ET.SubElement(share_provider, "meta-data", {
    attr("name"): "android.support.FILE_PROVIDER_PATHS",
    attr("resource"): "@xml/soundboard_bank_share_paths",
})
share_paths = Path("android/app/src/main/res/xml/soundboard_bank_share_paths.xml")
share_paths.parent.mkdir(parents=True, exist_ok=True)
share_paths.write_text('<paths><cache-path name="bank_shares" path="shared_banks/" /></paths>\n', encoding="utf-8")
ET.indent(tree, space="    ")
tree.write(path, encoding="utf-8", xml_declaration=True)

# GMA Next-Gen SDK requires Android API 24 or higher.
kotlin = Path("android/app/build.gradle.kts")
groovy = Path("android/app/build.gradle")
gradle = kotlin if kotlin.exists() else groovy
source = gradle.read_text()
if not kotlin.exists():
    raise RuntimeError("Expected Kotlin Gradle project for Android application ID")
for key in ("namespace", "applicationId"):
    source, count = re.subn(r'(?m)^(\s*' + key + r'\s*=\s*)"[^"]+"[ \t]*$',
                            lambda m: m.group(1) + '"' + PACKAGE_NAME + '"',
                            source, count=1)
    if count != 1:
        raise RuntimeError("Cannot set Android " + key)
if kotlin.exists():
    source = re.sub(r"(?m)^(\s*minSdk\s*=\s*)flutter\.minSdkVersion\s*$",
                    r"\g<1>maxOf(flutter.minSdkVersion, 24)", source)
else:
    source = re.sub(r"(?m)^(\s*minSdk(?:Version)?\s*(?:=\s*)?)flutter\.minSdkVersion\s*$",
                    r"\g<1>Math.max(flutter.minSdkVersion, 24)", source)
# Explicitly pin the Play target rather than rely on Flutter defaults.
if kotlin.exists():
    source, compile_count = re.subn(r"(?m)^(\s*compileSdk\s*=\s*)[^\n]+", r"\g<1>36", source, count=1)
    source, target_count = re.subn(r"(?m)^(\s*targetSdk\s*=\s*)[^\n]+", r"\g<1>36", source, count=1)
else:
    source, compile_count = re.subn(r"(?m)^(\s*compileSdk(?:Version)?\s*(?:=\s*)?)[^\n]+", r"\g<1>36", source, count=1)
    source, target_count = re.subn(r"(?m)^(\s*targetSdk(?:Version)?\s*(?:=\s*)?)[^\n]+", r"\g<1>36", source, count=1)
if compile_count != 1 or target_count != 1:
    raise RuntimeError("Could not pin Android SDK 36")
if play_build:
    if not kotlin.exists():
        raise RuntimeError("Expected Kotlin Gradle project for signed Play release")
    for key in ("PLAY_KEYSTORE_PATH", "PLAY_KEYSTORE_PASSWORD", "PLAY_KEY_ALIAS", "PLAY_KEY_PASSWORD"):
        if not os.environ.get(key):
            raise RuntimeError("Missing signing configuration: " + key)
    marker = "android {"
    debug_signing = 'signingConfig = signingConfigs.getByName("debug")'
    if marker not in source or debug_signing not in source:
        raise RuntimeError("Unexpected generated Gradle signing layout")
    source = source.replace(marker, marker + """
    signingConfigs {
        create("release") {
            storeFile = file(System.getenv("PLAY_KEYSTORE_PATH"))
            storePassword = System.getenv("PLAY_KEYSTORE_PASSWORD")
            keyAlias = System.getenv("PLAY_KEY_ALIAS")
            keyPassword = System.getenv("PLAY_KEY_PASSWORD")
        }
    }
""", 1).replace(debug_signing, 'signingConfig = signingConfigs.getByName("release")', 1)
# Keep the release optimizer enabled and use the app's narrow keep rules.
if not kotlin.exists():
    raise RuntimeError("Expected Kotlin Gradle project for R8 configuration")
release_pattern = r"(?m)^(\s*release\s*\{)[ \t]*$"
if len(re.findall(release_pattern, source)) != 1:
    raise RuntimeError("Unexpected generated release build type")
source = re.sub(release_pattern, lambda match: match.group(1) + """
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )""", source, count=1)
Path("android/app/proguard-rules.pro").write_text(
    Path("scripts/proguard-rules.pro").read_text(encoding="utf-8"), encoding="utf-8"
)
# Flutter 3.50 supports AGP 9 with the compatibility DSL. Existing audio,
# storage and ads plugins still use the legacy Kotlin Gradle plugin.
settings_path = Path("android/settings.gradle.kts")
settings_source = settings_path.read_text(encoding="utf-8")
settings_source, agp_count = re.subn(
    r'(id\("com\.android\.application"\)\s+version\s+")[^"]+(")',
    r'\g<1>9.3.1\g<2>', settings_source, count=1)
if agp_count != 1:
    raise RuntimeError("Cannot configure Android Gradle plugin 9.3.1")
settings_path.write_text(settings_source, encoding="utf-8")
if 'id("org.jetbrains.kotlin.android")' not in source and 'id("kotlin-android")' not in source:
    marker = 'id("dev.flutter.flutter-gradle-plugin")'
    if source.count(marker) != 1:
        raise RuntimeError("Cannot configure compatibility Kotlin plugin")
    source = source.replace(marker, 'id("org.jetbrains.kotlin.android")\n    ' + marker, 1)
properties_path = Path("android/gradle.properties")
properties = properties_path.read_text(encoding="utf-8")
for key in ("android.newDsl", "android.builtInKotlin", "android.r8.optimizedResourceShrinking"):
    properties = re.sub(r"(?m)^[ \t]*" + re.escape(key) + r"[ \t]*=.*$", "", properties)
properties_path.write_text(properties.rstrip() + "\nandroid.newDsl=false\nandroid.builtInKotlin=false\n", encoding="utf-8")
# Optimized resource shrinking is built in to AGP 9. Keep minification and
# resource shrinking enabled above; do not turn off R8 or lint checks.
wrapper_path = Path("android/gradle/wrapper/gradle-wrapper.properties")
wrapper = wrapper_path.read_text(encoding="utf-8")
wrapper, count = re.subn(r"gradle-[0-9.]+-(?:all|bin)\.zip", "gradle-9.5.0-all.zip", wrapper, count=1)
if count != 1:
    raise RuntimeError("Cannot configure Gradle 9.5.0 wrapper")
wrapper_path.write_text(wrapper, encoding="utf-8")
print("AGP 9.3.1, Gradle 9.5.0, optimized R8 and legacy Kotlin compatibility configured.")

# Remote Config uses the Android SDK; no Flutter dependency or lockfile changes.
# Firebase configuration is supplied from an Actions secret, never committed.
firebase_json = os.environ.get("FIREBASE_GOOGLE_SERVICES_JSON", "").strip()
if firebase_json:
    firebase = json.loads(firebase_json)
    package_name = PACKAGE_NAME
    clients = [client for client in firebase.get("client", [])
               if client.get("client_info", {}).get("android_client_info", {}).get("package_name") == package_name]
    if len(clients) != 1:
        raise RuntimeError("Firebase config must contain exactly one Android client for " + package_name)
    client = clients[0]
    if not firebase.get("project_info", {}).get("project_id") or not client.get("client_info", {}).get("mobilesdk_app_id") or not any(k.get("current_key") for k in client.get("api_key", [])):
        raise RuntimeError("Firebase config is incomplete")
    Path("android/app/google-services.json").write_text(firebase_json, encoding="utf-8")
    settings_path = Path("android/settings.gradle.kts")
    settings_source = settings_path.read_text(encoding="utf-8")
    # The generated Flutter settings has a single top-level plugins block.
    settings_source, count = re.subn(r"(?m)^plugins\s*\{", lambda m: m.group(0) +
        '\n    id("com.google.gms.google-services") version "4.4.4" apply false',
        settings_source, count=1)
    if count != 1:
        raise RuntimeError("Cannot configure Firebase Gradle plugin")
    settings_path.write_text(settings_source, encoding="utf-8")
    source, count = re.subn(r"(?m)^plugins\s*\{", lambda m: m.group(0) +
        '\n    id("com.google.gms.google-services")', source, count=1)
    if count != 1:
        raise RuntimeError("Cannot configure app Firebase Gradle plugin")
else:
    print("Firebase config absent: existing consent-controlled ads remain enabled by default.")
source += '\n\ndependencies {\n    implementation("androidx.core:core:1.17.0")\n    implementation(platform("com.google.firebase:firebase-bom:34.7.0"))\n    implementation("com.google.firebase:firebase-config")\n    implementation("com.google.android.play:integrity:1.6.0")\n}\n'
gradle.write_text(source)
print("Android API 36, audio-only permissions, advertising and R8 configured.")

# Keep external support links and installed version available without adding
# another Flutter plugin.
activities = list(Path("android/app/src/main/kotlin").rglob("MainActivity.kt"))
if len(activities) != 1:
    raise RuntimeError("Expected one generated Kotlin MainActivity")
generated_activity = activities[0]
activity = Path("android/app/src/main/kotlin").joinpath(*PACKAGE_NAME.split("."), "MainActivity.kt")
activity.parent.mkdir(parents=True, exist_ok=True)
if generated_activity != activity:
    generated_activity.unlink()
activity.write_text("package " + PACKAGE_NAME + "\n" + r"""
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Build
import android.view.WindowManager
import androidx.core.view.WindowCompat
import android.media.AudioManager
import android.media.MediaExtractor
import android.media.MediaFormat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    private val backup by lazy { SoundboardBackup(this) }
    private val premiumSecurity by lazy { SoundboardPremiumSecurity(applicationContext) }
    private val playIntegrity by lazy { SoundboardPlayIntegrity(applicationContext) }
    private val audioLibrary by lazy { SoundboardAudioLibrary(this) }
    private val premiumEqs = mutableMapOf<Int, android.media.audiofx.AudioEffect>()
    private var remoteAdsChannel: EventChannel? = null
    private var remoteAds: SoundboardRemoteAds? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // API 35+ enforces edge-to-edge for our target SDK. The AndroidX
        // helper handles compatibility on older Android releases.
        if (Build.VERSION.SDK_INT < 35) WindowCompat.enableEdgeToEdge(window)
        else WindowCompat.setDecorFitsSystemWindows(window, false)
        volumeControlStream = AudioManager.STREAM_MUSIC
        applyKeepScreenAwake(screenPreferences().getBoolean("keep_awake", false))
    }

    private fun screenPreferences() = getSharedPreferences("soundboard_screen", MODE_PRIVATE)

    private fun applyKeepScreenAwake(enabled: Boolean) {
        if (enabled) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (!audioLibrary.onPermissions(requestCode, grantResults)) {
            super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        }
    }

    @Deprecated("Legacy document picker callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!backup.onResult(requestCode, resultCode, data)) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        premiumEqs.values.forEach { try { it.release() } catch (_: Exception) {} }
        premiumEqs.clear()
        remoteAdsChannel?.setStreamHandler(null)
        remoteAds?.close()
        remoteAdsChannel = null
        remoteAds = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onResume() {
        super.onResume()
        remoteAds?.refresh()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val remote = SoundboardRemoteAds(applicationContext)
        remoteAds = remote
        remoteAdsChannel = EventChannel(flutterEngine.dartExecutor.binaryMessenger, "soundboard/remote_ads").also {
            it.setStreamHandler(remote)
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "audioxpert/soundboard_support")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "backupCreate", "backupRestore", "backupShare" -> backup.start(call.method, call.arguments as? Map<*, *>, result)
                    "isMediaMuted" -> {
                        try {
                            val audio = getSystemService(AUDIO_SERVICE) as AudioManager
                            val stream = AudioManager.STREAM_MUSIC
                            val muted = audio.getStreamVolume(stream) == 0 ||
                                (Build.VERSION.SDK_INT >= 23 && audio.isStreamMute(stream))
                            result.success(muted)
                        } catch (_: Exception) {
                            result.success(null)
                        }
                    }
                    "getKeepScreenAwake" -> result.success(screenPreferences().getBoolean("keep_awake", false))
                    "setKeepScreenAwake" -> {
                        val enabled = call.argument<Boolean>("enabled")
                        if (enabled == null) result.error("invalid", "Missing screen preference.", null)
                        else {
                            val saved = screenPreferences().edit().putBoolean("keep_awake", enabled).commit()
                            if (saved) applyKeepScreenAwake(enabled)
                            result.success(saved)
                        }
                    }
                    "availableAudioStorage" -> {
                        try {
                            result.success(android.os.StatFs(filesDir.absolutePath).availableBytes)
                        } catch (_: Exception) {
                            result.success(null)
                        }
                    }
                    "listAudio" -> audioLibrary.list(call.argument<Boolean>("requestPermission") == true, result)
                    "copyLibraryAudio" -> audioLibrary.copy(call.argument<String>("uri"), call.argument<String>("destination"), result)
                    "premiumServerInstallation" -> playIntegrity.installation(result)
                    "requestPremiumIntegrity" -> playIntegrity.request(call.argument<String>("action"), result)
                    "premiumSecurityReady" -> {
                        Thread {
                            val ready = premiumSecurity.ready()
                            runOnUiThread { result.success(ready) }
                        }.start()
                    }
                    "readPremiumAccess" -> {
                        Thread {
                            val access = premiumSecurity.read()
                            runOnUiThread { result.success(access) }
                        }.start()
                    }
                    "savePremiumAccess" -> {
                        val until = call.argument<Number>("until")?.toLong()
                        val extended = call.argument<Boolean>("extended")
                        val boot = call.argument<Number>("boot")?.toInt()
                        if (until == null || extended == null || boot == null) result.success(false)
                        else Thread {
                            val saved = premiumSecurity.save(until, extended, boot)
                            runOnUiThread { result.success(saved) }
                        }.start()
                    }
                    "getPremiumClock" -> {
                        val boot = try { android.provider.Settings.Global.getInt(contentResolver, "boot_count", -1) } catch (_: Exception) { -1 }
                        result.success(mapOf("elapsed" to android.os.SystemClock.elapsedRealtime(), "boot" to boot))
                    }
                    "setPremiumEq" -> {
                        val session = call.argument<Int>("session") ?: 0
                        val bass = (call.argument<Double>("bass") ?: 0.0).coerceIn(-6.0, 6.0)
                        val mid = (call.argument<Double>("mid") ?: 0.0).coerceIn(-6.0, 6.0)
                        val treble = (call.argument<Double>("treble") ?: 0.0).coerceIn(-6.0, 6.0)
                        var effect: android.media.audiofx.AudioEffect? = null
                        fun gainAt(hz: Double): Double = when {
                            hz <= 250 -> bass
                            hz >= 4000 -> treble
                            hz <= 1000 -> bass + (mid - bass) * (kotlin.math.ln(hz / 250.0) / kotlin.math.ln(4.0))
                            else -> mid + (treble - mid) * (kotlin.math.ln(hz / 1000.0) / kotlin.math.ln(4.0))
                        }
                        try {
                            require(session > 0)
                            val flat = bass == 0.0 && mid == 0.0 && treble == 0.0
                            if (flat) {
                                premiumEqs[session]?.let {
                                    check(it.setEnabled(false) == android.media.audiofx.AudioEffect.SUCCESS)
                                }
                                result.success(1.0)
                            } else {
                                // Use the Android native DSP chain where available.
                                // No input attenuation, makeup gain or multiband compression.
                                var nativeApplied = false
                                if (Build.VERSION.SDK_INT >= 28 && premiumEqs[session] !is android.media.audiofx.Equalizer) {
                                    try {
                                        val frequencies = floatArrayOf(80f, 160f, 250f, 500f, 1000f, 2000f, 4000f, 8000f, 12000f, 16000f)
                                        val dp = (premiumEqs[session] as? android.media.audiofx.DynamicsProcessing)
                                            ?: android.media.audiofx.DynamicsProcessing(0, session,
                                                android.media.audiofx.DynamicsProcessing.Config.Builder(
                                                    android.media.audiofx.DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION,
                                                    2, true, frequencies.size, false, 0, false, 0, true
                                                ).setPreferredFrameDuration(5f).build())
                                        effect = dp
                                        check(dp.hasControl())
                                        dp.setInputGainAllChannelsTo(0f)
                                        for (i in frequencies.indices) {
                                            val hz = frequencies[i]
                                            dp.setPreEqBandAllChannelsTo(i, android.media.audiofx.DynamicsProcessing.EqBand(true, hz, gainAt(hz.toDouble()).toFloat()))
                                        }
                                        val boost = maxOf(bass, mid, treble) > 0.0
                                        dp.setLimiterAllChannelsTo(android.media.audiofx.DynamicsProcessing.Limiter(true, boost, 0, 1f, 60f, 100f, -1f, 0f))
                                        if (!dp.enabled) check(dp.setEnabled(true) == android.media.audiofx.AudioEffect.SUCCESS)
                                        premiumEqs[session] = dp
                                        nativeApplied = true
                                    } catch (_: Exception) {
                                        premiumEqs.remove(session)
                                        try { effect?.release() } catch (_: Exception) {}
                                        effect = null
                                    }
                                }
                                if (nativeApplied) {
                                    result.success(1.0)
                                } else {
                                    // Older/unsupported devices retain the original safe EQ fallback.
                                    val eq = (premiumEqs[session] as? android.media.audiofx.Equalizer)
                                        ?: android.media.audiofx.Equalizer(0, session)
                                    effect = eq
                                    val range = eq.bandLevelRange
                                    require(eq.numberOfBands > 0 && eq.hasControl())
                                    for (i in 0 until eq.numberOfBands.toInt()) {
                                        val hz = eq.getCenterFreq(i.toShort()) / 1000.0
                                        val level = (gainAt(hz) * 100).toInt().coerceIn(range[0].toInt(), range[1].toInt()).toShort()
                                        eq.setBandLevel(i.toShort(), level)
                                    }
                                    if (!eq.enabled) check(eq.setEnabled(true) == android.media.audiofx.AudioEffect.SUCCESS)
                                    premiumEqs[session] = eq
                                    result.success(Math.pow(10.0, -maxOf(0.0, bass, mid, treble) / 20.0))
                                }
                            }
                        } catch (_: Exception) {
                            val previous = premiumEqs.remove(session)
                            try { (effect ?: previous)?.release() } catch (_: Exception) {}
                            result.success(null)
                        }
                    }
                    "releasePremiumEq" -> {
                        val session = call.argument<Int>("session") ?: 0
                        try { premiumEqs.remove(session)?.release() } catch (_: Exception) {}
                        result.success(null)
                    }
                    "readWaveform" -> SoundboardWaveform.read(this, call.argument<String>("path"), result)
                    "readMeter" -> SoundboardWaveform.readMeter(this, call.argument<String>("path"), (call.argument<Number>("startMs") ?: 0).toLong(), result, call.argument<Boolean>("fast") == true)
                    "validateAudio" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) {
                            result.success(false)
                        } else {
                            Thread {
                                val extractor = MediaExtractor()
                                val valid = try {
                                    extractor.setDataSource(path)
                                    val audioTracks = (0 until extractor.trackCount).filter {
                                        extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)
                                            ?.startsWith("audio/") == true
                                    }
                                    val hasVideo = (0 until extractor.trackCount).any {
                                        extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)
                                            ?.startsWith("video/") == true
                                    }
                                    audioTracks.isNotEmpty() && !hasVideo && audioTracks.any {
                                        extractor.selectTrack(it)
                                        val hasSample = extractor.readSampleData(java.nio.ByteBuffer.allocate(1024 * 1024), 0) > 0
                                        extractor.unselectTrack(it)
                                        hasSample
                                    }
                                } catch (_: Exception) {
                                    false
                                } finally {
                                    extractor.release()
                                }
                                runOnUiThread { result.success(valid) }
                            }.start()
                        }
                    }
                    "version" -> {
                        @Suppress("DEPRECATION")
                        val info = packageManager.getPackageInfo(packageName, 0)
                        result.success(info.versionName)
                    }
                    "open" -> {
                        val uri = when (call.argument<String>("target")) {
                            "instagram" -> "https://www.instagram.com/audio_xpert/"
                            "youtube" -> "https://www.youtube.com/@audioxpertt"
                            "email" -> "mailto:audioxpert123@gmail.com"
                            "google-privacy" -> "https://policies.google.com/privacy"
                            "google-partners" -> "https://policies.google.com/technologies/partner-sites"
                            else -> null
                        }
                        if (uri == null) {
                            result.error("unknown_target", "Unknown support link", null)
                        } else {
                            try {
                                val action = if (uri.startsWith("mailto:")) Intent.ACTION_SENDTO else Intent.ACTION_VIEW
                                startActivity(Intent(action, Uri.parse(uri)))
                                result.success(true)
                            } catch (e: ActivityNotFoundException) {
                                result.success(false)
                            } catch (e: SecurityException) {
                                result.success(false)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
""", encoding="utf-8")
print("Support links and installed app version channel configured.")

backup_source = Path("scripts/SoundboardBackup.kt").read_text(encoding="utf-8")
backup_source = re.sub(r"(?m)^package\s+[\w.]+", "package " + PACKAGE_NAME, backup_source, count=1)
activity.with_name("SoundboardBackup.kt").write_text(backup_source, encoding="utf-8")

library_source = Path("scripts/SoundboardAudioLibrary.kt").read_text(encoding="utf-8")
library_source = re.sub(r"(?m)^package\s+[\w.]+", "package " + PACKAGE_NAME, library_source, count=1)
activity.with_name("SoundboardAudioLibrary.kt").write_text(library_source, encoding="utf-8")

waveform_source = Path("scripts/SoundboardWaveform.kt").read_text(encoding="utf-8")
waveform_source = re.sub(r"(?m)^package\s+[\w.]+", "package " + PACKAGE_NAME, waveform_source, count=1)
activity.with_name("SoundboardWaveform.kt").write_text(waveform_source, encoding="utf-8")

remote_ads_source = Path("scripts/SoundboardRemoteAds.kt").read_text(encoding="utf-8")
remote_ads_source = re.sub(r"(?m)^package\s+[\w.]+", "package " + PACKAGE_NAME, remote_ads_source, count=1)
activity.with_name("SoundboardRemoteAds.kt").write_text(remote_ads_source, encoding="utf-8")

security_source = Path("scripts/SoundboardPremiumSecurity.kt").read_text(encoding="utf-8")
activity.with_name("SoundboardPremiumSecurity.kt").write_text(security_source, encoding="utf-8")
play_integrity_source = Path("scripts/SoundboardPlayIntegrity.kt").read_text(encoding="utf-8")
activity.with_name("SoundboardPlayIntegrity.kt").write_text(play_integrity_source, encoding="utf-8")
