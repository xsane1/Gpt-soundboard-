"""Configure the generated Android Flutter project for AdMob test banners."""
from pathlib import Path
import re
import xml.etree.ElementTree as ET

ANDROID = "http://schemas.android.com/apk/res/android"
ET.register_namespace("android", ANDROID)
attr = lambda name: f"{{{ANDROID}}}{name}"
path = Path("android/app/src/main/AndroidManifest.xml")
tree = ET.parse(path)
root = tree.getroot()
app = root.find("application")
if app is None:
    raise RuntimeError("Android application element not found")
app.set(attr("label"), "Soundboard X")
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
meta.set(attr("value"), "ca-app-pub-3940256099942544~3347511713")
ET.indent(tree, space="    ")
tree.write(path, encoding="utf-8", xml_declaration=True)

# Google Mobile Ads 24.x requires Android API 23 or higher.
kotlin = Path("android/app/build.gradle.kts")
groovy = Path("android/app/build.gradle")
gradle = kotlin if kotlin.exists() else groovy
source = gradle.read_text()
if kotlin.exists():
    source = re.sub(r"(?m)^(\s*minSdk\s*=\s*)flutter\.minSdkVersion\s*$",
                    r"\g<1>maxOf(flutter.minSdkVersion, 23)", source)
else:
    source = re.sub(r"(?m)^(\s*minSdk(?:Version)?\s*(?:=\s*)?)flutter\.minSdkVersion\s*$",
                    r"\g<1>Math.max(flutter.minSdkVersion, 23)", source)
gradle.write_text(source)
print("AdMob sample app ID and internet permission configured.")

# Keep external support links and installed version available without adding
# another Flutter plugin or changing the Android package ID.
activities = list(Path("android/app/src/main/kotlin").rglob("MainActivity.kt"))
if len(activities) != 1:
    raise RuntimeError("Expected one generated Kotlin MainActivity")
activity = activities[0]
package = re.search(r"(?m)^package\s+([\w.]+)", activity.read_text())
if package is None:
    raise RuntimeError("Cannot determine MainActivity package")
activity.write_text("package " + package.group(1) + "\n" + r"""
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.media.MediaExtractor
import android.media.MediaFormat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val backup by lazy { SoundboardBackup(this) }
    private val audioLibrary by lazy { SoundboardAudioLibrary(this) }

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

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "audioxpert/soundboard_support")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "backupCreate", "backupRestore" -> backup.start(call.method, call.arguments as? Map<*, *>, result)
                    "listAudio" -> audioLibrary.list(call.argument<Boolean>("requestPermission") == true, result)
                    "copyLibraryAudio" -> audioLibrary.copy(call.argument<String>("uri"), call.argument<String>("destination"), result)
                    "readWaveform" -> SoundboardWaveform.read(this, call.argument<String>("path"), result)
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
backup_source = re.sub(r"(?m)^package\s+[\w.]+", "package " + package.group(1), backup_source, count=1)
activity.with_name("SoundboardBackup.kt").write_text(backup_source, encoding="utf-8")

library_source = Path("scripts/SoundboardAudioLibrary.kt").read_text(encoding="utf-8")
library_source = re.sub(r"(?m)^package\s+[\w.]+", "package " + package.group(1), library_source, count=1)
activity.with_name("SoundboardAudioLibrary.kt").write_text(library_source, encoding="utf-8")

waveform_source = Path("scripts/SoundboardWaveform.kt").read_text(encoding="utf-8")
waveform_source = re.sub(r"(?m)^package\s+[\w.]+", "package " + package.group(1), waveform_source, count=1)
activity.with_name("SoundboardWaveform.kt").write_text(waveform_source, encoding="utf-8")
