# Soundboard X — Google Play release declarations

Developer: AudioXpert (audioxpert123@gmail.com).

## Before publishing
- Host `docs/privacy-policy.html` at an active, public, non-geofenced, non-editable HTTPS URL. Enter that URL in Play Console. The in-app policy is under SET > Privacy Policy.
- Complete App content > Data safety. This file is a checklist, not a submitted declaration.
- Declare that the app contains ads. Replace sample AdMob IDs with the developer's production IDs and configure appropriate UMP privacy messages before serving production ads.
- Review target audience, content rating, advertising ID declaration, app access, and all other required Play Console forms for the actual release. No Soundboard X login is required.

## Data inventory
- Selected audio, audio metadata, waveform, pad labels, bank settings, and trim settings are processed locally. The optional Android audio-library permission is requested in context; the folder picker works without it. User-initiated ZIP exports go to the user-selected destination. Review Android backup behavior and any provider-specific handling separately.
- Google Mobile Ads and UMP are included. Review the exact resolved Android SDK versions, merged manifest, consent settings, and production configuration. Google Mobile Ads' official disclosure lists automatically collected/shared IP address (approximate location), app interactions, diagnostic information (including crash logs), and device/account identifiers. The documented purposes include advertising, analytics, and fraud prevention. SDK transmissions use TLS.
- In Play Console, review collection/sharing for approximate location, app interactions, crash logs, diagnostics, device or other IDs, and any other applicable fields. Do not claim no collection merely because Soundboard X has no backend. Confirm required/optional, ephemeral processing, purposes, and deletion answers against the actual release.
- Locally stored audio is not transmitted to AudioXpert or AdMob by the app. Do not mark it as off-device collection solely because the app reads it locally. If users choose cloud backup destinations, those providers handle their files under their own terms.
- Users can remove imported audio and banks, clear app storage or uninstall. Exported ZIPs and Android backups are separate. Google processes ad data under its own policies; privacy requests can be sent to the developer email. Do not claim a Google advertising data deletion mechanism that the app does not provide.

- Firebase Remote Config, when configured, uses Firebase installation IDs and technical app/device information for configuration delivery. Review Firebase's SDK disclosure and update the actual Play Data safety form and hosted privacy policy before release. No separate Analytics or Crashlytics SDK was added for this switch.

## Official references
- https://firebase.google.com/docs/android/play-data-disclosure
- https://support.google.com/googleplay/android-developer/answer/10787469
- https://support.google.com/googleplay/android-developer/answer/10144311
- https://developers.google.com/admob/android/privacy/play-data-disclosure
- https://developers.google.com/admob/android/privacy
- https://support.google.com/googleplay/android-developer/answer/9859455

The SDK disclosure page describes the current SDK, not necessarily the version resolved by this app. Verify the final AAB and actual configuration before submitting; this checklist does not certify approval.

## Permissions and device support

The generated Android manifest declares INTERNET and optional shared-audio access:
- READ_MEDIA_AUDIO on Android 13+ (requested only for All Audio).
- READ_EXTERNAL_STORAGE with maxSdkVersion 32 on older supported versions.
- Google Mobile Ads may add ACCESS_NETWORK_STATE, AD_ID and other SDK-specific normal permissions. Review the final merged manifest rather than assuming these are the only permissions.
- Explicitly exclude broad all-files access, write storage, image/video access, microphone, camera, precise/coarse/background location and phone state permissions. IP-based approximate location may still be processed by advertising services.
- Android app storage and the system document picker handle imported sounds and user-selected ZIP backups. Neither requires broad all-files access.
- Android 6.0 (API 23) or later is the intended minimum; SDK and dependencies may impose higher constraints. The generated build explicitly targets API 36.

## Manual release builds

Open Actions > Android APK > Run workflow on main. No build runs automatically on push.
- **test-apk**: sample AdMob IDs, existing APK release download workflow; not for Play upload.
- **play-aab**: requires your existing upload keystore (or a new upload key for an unpublished app), valid production AdMob IDs and a new version code higher than the highest version code already used in Play Console. Do not reuse a previous version code.
- Set GitHub repository Actions secrets: PLAY_KEYSTORE_BASE64 (base64 of the upload keystore), PLAY_KEYSTORE_PASSWORD, PLAY_KEY_ALIAS, PLAY_KEY_PASSWORD. Never commit the keystore or passwords; keep a secure offline backup.
- Set Actions variables ADMOB_APP_ID and ADMOB_BANNER_ID from your AdMob account. Configure UMP messages and Google-optimized banner refresh in AdMob; verify production consent before publishing.
- The signed AAB is uploaded as a short-lived Actions artifact rather than a public GitHub release. If the artifact quota is exhausted, free quota or use the documented signing configuration to build locally.
- APK and AAB builds run 64-bit native ELF segment alignment checks; APK builds also verify 16 KiB ZIP alignment and API target. AAB-generated split APK alignment and actual execution on 16 KiB devices must still be checked.
- Upload the signed AAB to Play internal testing, inspect App Bundle Explorer, the merged permissions and pre-launch report, then fix any issues before production rollout.

## Device and performance release checks (not yet executed)
- Small Android phone (320–360 dp width), tall modern phone with cutout, 3-button navigation and gesture navigation; check no controls or ad overlap system bars.
- Landscape, split-screen and tablet/foldable resizing; scroll all 50 pads and open SET, bank manager, trim and audio picker with the keyboard visible. Large font and display scaling: check settings are readable and hardware labels fit.
- Grant, deny and revoke audio access. Browse folders must continue to work without permission; import valid audio only.
- Repeated pad triggers, MIX mode, STOP, bank switching, loop and trim; verify both playback and LEDs. Check rapid taps and low-memory devices for crashes, ANRs or delayed audio.
- Import multiple audio files, reject duplicates, preview and analyze long tracks, backup and restore without losing user data.
- Test offline playback, network changes, test banners, consent, and foreground/background behavior. Verify actual 16 KiB runtime and 64-bit libraries.
- Review Play pre-launch report and Android vitals; do not claim performance or policy approval until the actual release has passed testing.

Current Play target and native compatibility references:
- https://support.google.com/googleplay/android-developer/answer/11926878
- https://developer.android.com/guide/practices/page-sizes
- https://developer.android.com/about/versions/16/behavior-changes-16

## Local board recovery checks
The app uses flushed, same-directory temporary files and atomic rename for board snapshots, retaining one prior valid snapshot and its referenced audio. Existing preference-based boards migrate without resetting. Failed or corrupt startup does not silently create a fresh board. Imported and restored audio is flushed and validated before the new board is committed; removed audio referenced by a recovery snapshot is retained until a later changed-board commit ages it out. This is local protection, not a substitute for an external ZIP backup.

Before release, test:
- Upgrade an existing 24-pad and 50-pad installation; confirm all bank names, files, trims, colours and volumes survive.
- Force-stop during audio copying, snapshot writing, bank deletion, and restore; reopen and confirm old or fully committed board is intact.
- Exhaust free storage during import, restore and settings changes; confirm no existing assignment is erased.
- Corrupt the current snapshot on a test installation; confirm previous snapshot recovery. Corrupt both and confirm a retry screen instead of a silent reset.
- Restore a truncated ZIP, ZIP with missing audio, and invalid audio content; verify existing banks remain unchanged.
- Remove audio or a bank, make another successful changed-board save, and verify expired recovery-only audio can be reclaimed.
- External ZIP backups are still necessary for uninstall, clear data, device loss and filesystem failure.

These fault-injection checks require a built app and test device; they have not been executed.

## R8 release optimization and deobfuscation

The generated release configuration explicitly enables minification and resource shrinking with Android's optimized default ProGuard rules and `scripts/proguard-rules.pro`. The app's targeted keep rule preserves Flutter plugin registration; dependency consumer rules remain enabled. No broad keep-all or dontwarn rule is added. The release build must produce a nonempty `mapping.txt`. The Play AAB workflow verifies the embedded mapping matches that file and includes both in its download artifact. Download and securely archive the matching mapping for each published version before the artifact expires. Play normally reads the mapping embedded in the AAB; use the matching file if manual deobfuscation upload is needed. This mapping applies to Android Java/Kotlin code, not Dart symbols. Test actual minified release playback, audio import, trim, backup/restore, AdMob, consent and external links before production upload. No R8 build or device validation was run as part of this source change.

## Play upload certificate package
The manual `play-aab` workflow exports `upload_certificate.pem` from the existing persistent upload keystore, checks that the signed AAB's signer matches it, and saves `upload_certificate_fingerprints.txt` and `release-info.txt` (package, version code, commit and AAB SHA-256). These accompany the signed AAB and matching R8 mapping in the private Actions artifact. The PEM is a public upload certificate, not a private key or the Play-managed app-signing certificate. Use it only if Play Console requests the upload certificate; obtain the Play app-signing certificate separately from Play Console when needed. Configure and securely back up the upload key before the first build; never generate a replacement automatically per release or publish the private key. Artifact retention is three days, so download the release package and archive its version-matched mapping promptly. No release build was started by this configuration change.
