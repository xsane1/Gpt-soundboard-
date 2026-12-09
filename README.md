# SoundPad

A native Flutter soundboard for Android phones. Portrait layout with twenty-four frosted RGB pads in a full-height 4 × 6 grid, no rotary knobs.

## Controls

- Tap an empty pad to import an audio file from the phone.
- Tap an assigned pad to play it; tap it again to restart from the beginning.
- Hold a pad to rename, replace or remove audio, choose its LED colour, or enable looping.
- MIX ON enables simultaneous playback. MIX OFF plays one sound at a time.
- The stop button stops every pad. Empty pads have no plus icon; tap the pad itself to import audio. Imported audio is copied into app storage and settings are saved locally.

## Android build

Use Flutter stable (Dart 3.8 or newer) and the Android SDK. From the repository root, generate the native Android scaffold once:

```sh
flutter create --platforms=android --org com.audioxpert --project-name soundpad .
python3 scripts/configure_android_ads.py
flutter pub get
flutter analyze
flutter build apk --release --dart-define=USE_NEXT_GEN_SDK=true
```

Do not use `--overwrite` when generating the Android scaffold. Preserve the existing `lib/main.dart` and `pubspec.yaml`. The Android application ID is `com.soundboardx` (set by the configuration script; the Dart project name remains `soundpad`). The generated APK is at `build/app/outputs/flutter-apk/app-release.apk`. For Play Store distribution, configure release signing and build an app bundle separately with `--dart-define=USE_NEXT_GEN_SDK=true`. Android API 24 or newer is required.

No web app or WebView is used. Device testing is still required.

## Banner ads (test only)

A single Android AdMob test banner is anchored below the bank pad grid and reused when switching banks. The generated Android manifest is configured using `scripts/configure_android_ads.py`. Replace the sample app ID and banner unit IDs and configure applicable consent requirements before production monetization.
