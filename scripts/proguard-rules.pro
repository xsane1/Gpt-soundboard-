# Soundboard X application-specific R8 rules.
# Flutter's generated plugin registrant is located by name at runtime.
-keep class io.flutter.plugins.GeneratedPluginRegistrant {
    public static void registerWith(io.flutter.embedding.engine.FlutterEngine);
}

# MainActivity is an Android manifest entry point. Its method-channel handlers,
# backup, audio library and waveform helpers are called directly, not by reflection.
# Android's default rules and R8's reachability analysis handle those classes.
# Flutter, AdMob, Media3/just_audio and other dependencies supply their own
# consumer rules. Do not keep entire SDK packages or disable shrinking,
# optimization, obfuscation or missing-class diagnostics globally.
