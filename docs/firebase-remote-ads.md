# Firebase Remote Config — banner on/off

1. In Firebase Console, create or select the Soundboard X project. Register Android package `com.soundboardx`. Google Analytics is not needed for this global Boolean.
2. Download the matching `google-services.json`. In this repository's Settings > Secrets and variables > Actions > Secrets, create `FIREBASE_GOOGLE_SERVICES_JSON` with the entire JSON file as its value. Do not use a service-account private key.
3. In Firebase Console > Remote Config, create Boolean parameter `ads_enabled`, default `true`, then publish changes. Enable Firebase Remote Config Realtime API if needed.
4. Run the existing manual test APK workflow, install it, and test true / false with sample ads and valid consent. Then build a new signed Play AAB when ready.

`false` removes the banner widget, disposes its loaded ad, cancels retries, and prevents new banner requests. `true` permits normal banner loading only if UMP also allows requests. No ad format or AdMob ID changes. The app reads activated cached values, fetches on startup/resume (15-minute normal fetch interval), and listens to real-time updates while online/foreground. Offline devices keep the previously activated value; the built-in default is true. Builds without the Firebase secret keep the pre-existing consent-controlled ad behavior and cannot receive remote changes. A one-time updated app build and project setup are necessary; subsequent parameter publishes do not need a new release. Real-time delivery is not guaranteed for offline devices or if the Firebase API is unavailable. Review privacy policy and Play data safety disclosures.

Reference: https://firebase.google.com/docs/remote-config/android/get-started


## Premium Tools (test branch)

Create two additional Remote Config parameters:
- Boolean `rewarded_ads_enabled`, default `true`.
- Number `premium_unlock_hours`, default `6`. App accepts 1–24 hours; changes apply to the next rewarded unlock, never shorten a reward already earned.

The existing `ads_enabled` continues controlling only banners. Disabling rewarded ads does not revoke already-earned time or delete settings. Firebase and UMP are independent controls. Test APKs use Google's rewarded test ID; for production create a separate Rewarded ad unit under Soundboard X in AdMob and set the repository Actions variable `ADMOB_REWARDED_ID`. No production rewarded requests are made if it is empty. Do not use a banner ID or test ID for production.

Premium preferences are saved in the board snapshot and full backups; the local reward expiration is not exported. Pitch, speed and three-band EQ are per pad. Equalizer uses the actual Android audio session and supported frequency bands with gain limits and volume headroom. Unsupported devices fall back to safe playback. Echo and reverb are not implemented in this branch; they require a separately validated audio processing path. No free feature is gated.

## Release verification (required)

- Run Android APK workflow on `premium-tools-test` (test-apk). Confirm analyze/build success.
- Verify normal playback, immediate restart, trim, mix and all free tools before earning a reward.
- Open Premium Tools only when all sounds stopped. Cancel/close an ad without earning: no unlock. Complete a test ad: one unlock, six-hour local expiration; no automatic ad on expiry.
- Test independently changing pitch at 1x speed and speed at zero semitones. Play calibrated tones and compare EQ frequency response on real Android hardware (speaker, wired/Bluetooth routing as applicable); exercise unsupported EQ and many simultaneous pads. Check release of audio sessions and playback latency.
- Verify app restart retains settings and expiration, expiry while playing leaves sound and appearance unchanged until idle, unlock restores settings, ZIP export/restore retains settings without granting access, and original files remain unchanged.
- Verify remote switches independently and offline defaults. Check disclosure, Play data safety and ad placement before release. Do not merge into main until test APK is verified.

Metal Console replaces the earlier Metallic colour-only skin. It uses vector-painted metal, screws only around the header and bank section, a compact LCD bank key, matte pads and a green recessed playback indicator (one-second smooth blink; steady when reduced motion is enabled). All skins use the original responsive grid and default pad size. The earlier two/four-column premium layout selector is removed; old snapshots with a premiumLayout field are accepted but that field no longer affects the board. Setup and the banner area retain the existing controls and sizing. Echo/reverb are intentionally omitted. Validate Metal Console on a real device before release.
