# Firebase Remote Config — banner on/off

1. In Firebase Console, create or select the Soundboard X project. Register Android package `com.audioxpert.soundpad`. Google Analytics is not needed for this global Boolean.
2. Download the matching `google-services.json`. In this repository's Settings > Secrets and variables > Actions > Secrets, create `FIREBASE_GOOGLE_SERVICES_JSON` with the entire JSON file as its value. Do not use a service-account private key.
3. In Firebase Console > Remote Config, create Boolean parameter `ads_enabled`, default `true`, then publish changes. Enable Firebase Remote Config Realtime API if needed.
4. Run the existing manual test APK workflow, install it, and test true / false with sample ads and valid consent. Then build a new signed Play AAB when ready.

`false` removes the banner widget, disposes its loaded ad, cancels retries, and prevents new banner requests. `true` permits normal banner loading only if UMP also allows requests. No ad format or AdMob ID changes. The app reads activated cached values, fetches on startup/resume (15-minute normal fetch interval), and listens to real-time updates while online/foreground. Offline devices keep the previously activated value; the built-in default is true. Builds without the Firebase secret keep the pre-existing consent-controlled ad behavior and cannot receive remote changes. A one-time updated app build and project setup are necessary; subsequent parameter publishes do not need a new release. Real-time delivery is not guaranteed for offline devices or if the Firebase API is unavailable. Review privacy policy and Play data safety disclosures.

Reference: https://firebase.google.com/docs/remote-config/android/get-started
