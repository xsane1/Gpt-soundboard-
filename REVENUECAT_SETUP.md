# Soundboard X — RevenueCat internal payment test

Paid membership now uses RevenueCat for Google Play receipts and entitlement status. The older custom subscription backend is not called by this build. Rewarded premium and existing ad-consent rules remain separate.

## Dashboard setup (required before paid testing)
1. Create a separate RevenueCat project/app for Android package `com.soundboardx`. Do not copy AmpOhm's key or entitlement.
2. Connect Google Play service-account credentials in RevenueCat and verify credentials. Keep the service-account JSON and secret API keys in the dashboard; do not commit them.
3. Import the existing Google Play subscription ID `soundboardx_premium`, base plans `monthly` and `yearly`. Confirm both base plans are active and pricing configured (existing intended prices ₹29/month and ₹199/year). Google Play returns the actual localized price.
4. Create entitlement identifier `soundboardx_premium`; attach both imported base plans to that entitlement.
5. Create/current offering with standard Monthly and Annual packages, linked to the corresponding base plans. The app rejects other products or mismatched package types. The app deliberately purchases only the actual auto-renewing base plan and displays its localized recurring price; promotional/trial offers are not used.
6. Set the Android public SDK key (`goog_...`) in GitHub Settings > Secrets and variables > Actions > Variables as `REVENUECAT_ANDROID_API_KEY`. Only a public SDK key belongs here.
7. Run the Soundboard X Internal Test AAB workflow on `premium-internal-test`. It requires the existing Play signing configuration and RevenueCat key. A successful build does not establish live purchase verification.
8. Upload signed version code 3 only to internal testing (if still unused). Use a Play license tester and install through the internal testing link.

## On-device test checklist
- Actual localized Monthly/Yearly prices, buy both plans on separate test accounts, pending/cancelled checkout never grants access.
- Confirm active entitlement in RevenueCat; banner/rewarded ads disabled while paid; all premium tools enabled.
- Cancel renewal: paid access remains through purchased period. Test renewal, refund/revocation, grace/hold, expiry, and restore on reinstall using the same Play account.
- At expiry, premium UI returns to the selected free theme and new premium DSP playback is blocked; an already-playing song is not stopped. Ads return subject to consent and placement rules. Existing ad reward timer stays independent.
- App restart/resume refreshes status; while disconnected a previously verified in-process lease lasts at most six hours and never beyond entitlement expiry. Old cached status cannot renew it. Reconnect to restore. Client-only checks are not an absolute anti-mod guarantee.
- Update public privacy policy and Play Data Safety for RevenueCat before production rollout; in-app paid subscription disclosure updated with this integration.
