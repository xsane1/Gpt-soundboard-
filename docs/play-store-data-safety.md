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

## Official references
- https://support.google.com/googleplay/android-developer/answer/10787469
- https://support.google.com/googleplay/android-developer/answer/10144311
- https://developers.google.com/admob/android/privacy/play-data-disclosure
- https://developers.google.com/admob/android/privacy
- https://support.google.com/googleplay/android-developer/answer/9859455

The SDK disclosure page describes the current SDK, not necessarily the version resolved by this app. Verify the final AAB and actual configuration before submitting; this checklist does not certify approval.
