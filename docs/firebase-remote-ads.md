# Firebase Remote Config — banner on/off

1. In Firebase Console, create or select the Soundboard X project. Register Android package `com.soundboardx`. Google Analytics is not needed for this global Boolean.
2. Download the matching `google-services.json`. In this repository's Settings > Secrets and variables > Actions > Secrets, create `FIREBASE_GOOGLE_SERVICES_JSON` with the entire JSON file as its value. Do not use a service-account private key.
3. In Firebase Console > Remote Config, create Boolean parameter `ads_enabled`, default `true`, then publish changes. Enable Firebase Remote Config Realtime API if needed.
4. Run the existing manual test APK workflow, install it, and test true / false with sample ads and valid consent. Then build a new signed Play AAB when ready.

`false` removes the banner widget, disposes its loaded ad, cancels retries, and prevents new banner requests. `true` permits normal banner loading only if UMP also allows requests. No ad format or AdMob ID changes. The app reads activated cached values, fetches on startup/resume (15-minute normal fetch interval), and listens to real-time updates while online/foreground. Offline devices keep the previously activated value; the built-in default is true. Builds without the Firebase secret keep the pre-existing consent-controlled ad behavior and cannot receive remote changes. A one-time updated app build and project setup are necessary; subsequent parameter publishes do not need a new release. Real-time delivery is not guaranteed for offline devices or if the Firebase API is unavailable. Review privacy policy and Play data safety disclosures.

Reference: https://firebase.google.com/docs/remote-config/android/get-started


## Premium Tools (test branch)

Create three additional Remote Config parameters:
- Boolean `rewarded_ads_enabled`, default `true`.
- Number `premium_initial_hours`, default `2`.
- Number `premium_extend_hours`, default `4`.

The earlier `premium_unlock_hours` parameter is no longer read by this test branch, so any previously published six-hour value cannot override the new two-hour default. Both new values accept 1–24 hours. One optional extension is available per active unlock period; earned remaining time is retained. The local expiry and extension-used flag are saved together. The native reward record also stores a Google Play Services TrustedTime UTC deadline. Same-boot playback uses elapsed realtime; after a reboot the app rebases the unchanged UTC deadline and restores the extension-used flag. If a trusted time signal is unavailable, the saved reward stays pending and Settings offers Retry Restore; the app does not request another reward ad for that pending grant. No trusted-time service is queried on the playback path. A valid legacy grant is migrated while still in its original boot; an old grant that already crossed a reboot before migration cannot be reconstructed. Review Time API data disclosures before production.

The existing `ads_enabled` continues controlling only banners. Disabling rewarded ads does not revoke already-earned time or delete settings. Firebase and UMP are independent controls. Test APKs use Google's rewarded test ID; for production create a separate Rewarded ad unit under Soundboard X in AdMob and set the repository Actions variable `ADMOB_REWARDED_ID`. No production rewarded requests are made if it is empty. Do not use a banner ID or test ID for production.

Premium preferences are saved in the board snapshot and full backups; the local reward expiration is not exported. Pitch, speed and three-band EQ are per pad. Equalizer uses the actual Android audio session and supported frequency bands with gain limits and volume headroom. Unsupported devices fall back to safe playback. Echo and reverb are not implemented in this branch; they require a separately validated audio processing path. No free feature is gated.

## Release verification (required)

- Run Android APK workflow on `premium-tools-test` (test-apk). Confirm analyze/build success.
- Verify normal playback, immediate restart, trim, mix and all free tools before earning a reward.
- Unlock or extend only when all sounds are stopped; already unlocked controls remain accessible during playback. Close an ad without earning: no unlock or extension. Complete the first test ad: two hours. Immediately extend: approximately six hours total; verify a second extension is unavailable, even after restart. No automatic ad on expiry. Check footer status above the banner and confirm expiration does not interrupt playback.
- Test independently changing pitch at 1x speed and speed at zero semitones. Play calibrated tones and compare EQ frequency response on real Android hardware (speaker, wired/Bluetooth routing as applicable); exercise unsupported EQ and many simultaneous pads. Check release of audio sessions and playback latency.
- Verify app restart and phone reboot retain the remaining reward time and extension-used flag; move the phone clock forward/backward, reboot with airplane mode, then reconnect and verify recovery without watching another ad. Verify a fully expired grant does not return. On older supported devices check Google Play Services time availability before any rewarded ad. Verify app restart retains settings and expiration, expiry while playing leaves sound and appearance unchanged until idle, unlock restores settings, ZIP export/restore retains settings without granting access, and original files remain unchanged.
- Verify remote switches independently and offline defaults. Check disclosure, Play data safety and ad placement before release. Do not merge into main until test APK is verified.

Metal Console replaces the earlier Metallic colour-only skin. It uses vector-painted metal, screws only around the header and bank section, a compact LCD bank key, matte pads and a green recessed playback indicator (one-second smooth blink; steady when reduced motion is enabled). All skins use the original responsive grid and default pad size. The earlier two/four-column premium layout selector is removed; old snapshots with a premiumLayout field are accepted but that field no longer affects the board. Setup and the banner area retain the existing controls and sizing. Echo/reverb are intentionally omitted. Validate Metal Console on a real device before release.
