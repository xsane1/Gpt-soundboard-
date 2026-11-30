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
