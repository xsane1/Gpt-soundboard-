# SoundPad

A native Flutter soundboard for Android phones. Portrait layout with sixteen square frosted-white RGB pads, no rotary knobs.

## Controls

- Tap an empty pad to import an audio file from the phone.
- Tap an assigned pad to play it; tap it again to stop.
- Hold a pad to rename, replace or remove audio, choose its LED colour, or enable looping.
- MIX ON enables simultaneous playback. MIX OFF plays one sound at a time.
- The stop button stops every pad. Imported audio is copied into app storage and settings are saved locally.

## Android build

Use Flutter stable (Dart 3.8 or newer) and the Android SDK. From the repository root, generate the native Android scaffold once:

```sh
flutter create --platforms=android --org com.audioxpert --project-name soundpad .
flutter pub get
flutter analyze
flutter build apk --release
```

Do not use `--overwrite` when generating the Android scaffold. Preserve the existing `lib/main.dart` and `pubspec.yaml`. The generated APK is at `build/app/outputs/flutter-apk/app-release.apk`. For Play Store distribution, configure release signing and build an app bundle separately.

No web app or WebView is used. Device testing is still required.
