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

# Room and WorkManager instantiate generated classes by reflection.
# Keep the database implementation name and constructor under AGP 9 R8 full mode.
-keep class androidx.work.impl.WorkDatabase { *; }
-keep class androidx.work.impl.WorkDatabase_Impl { *; }
-keep class * extends androidx.room.RoomDatabase { <init>(); }

# WorkManager also constructs input mergers and workers reflectively.
-keep class * extends androidx.work.InputMerger { <init>(); }
-keep class * extends androidx.work.ListenableWorker {
    public <init>(android.content.Context, androidx.work.WorkerParameters);
}
