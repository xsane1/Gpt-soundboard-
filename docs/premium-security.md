# Premium access and release protection (test branch)

Premium Tools unlock after the standard AdMob SDK `onUserEarnedReward` callback and full-screen ad dismissal. An incomplete or failed ad does not unlock premium. Firebase Remote Config, consent, ad units and existing ad loading/caching remain unchanged. The default reward grants 2 hours and one extension adds 4 hours, with the existing Remote Config settings applied.

Premium access is stored in a local atomic no-backup file using Android elapsed realtime and the current boot count. The device's adjustable calendar clock cannot extend access. A force-close/reopen in the same boot restores an unexpired timer and extension state; a reboot starts without premium access. Saved banks, effects, and selected themes are not cleared on expiry. Old encrypted test grants are not migrated to the new local record, so existing testers will need one fresh rewarded unlock.

Removed from the app: runtime signing/debugger checks, Android Keystore reward preflight, Play Integrity SDK/bridge, server session checks, AdMob SSV options, and reward polling. No entitlement backend is contacted. The historical backend in `security-backend/` is not app code or used by any build; its external deployment/configuration is untouched.

Release/API requirements, upload signing, R8 minification and resource shrinking, Dart obfuscation and split-debug symbols remain unchanged. These protections make reverse engineering harder but cannot prevent a determined modified APK from bypassing client-side rewards. Existing test/build and production branch restrictions remain in place; the previous internal AAB version code cannot be reused on Play.
