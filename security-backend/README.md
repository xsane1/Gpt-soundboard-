# Security backend — signature-test stage

This Worker is deliberately separate from the Flutter application. It checks the D1 connection at GET / and verifies AdMob callback signatures at GET /admob/ssv. It does not create sessions, grant premium, verify Play Integrity, or write reward records. Do not configure the live AdMob callback or release the app based on this stage.

Cloudflare Worker: dawn-bird-cc6b. Branch: premium-tools-test. Set the Cloudflare build root to security-backend, leave build command blank, and use npx wrangler deploy as the deploy command. Keep automatic builds disabled until the configuration has been checked; disable non-production branch builds. The Wrangler configuration preserves dashboard variables and the existing D1 binding. No Google or Cloudflare credentials belong in this repository.

After an explicitly authorized deployment, check GET / for status=online, database=connected and mode=signature-test. GET /admob/ssv without a signed query must return 400; a malformed signature must fail. A real AdMob test callback and the full authenticated entitlement flow remain untested. Do not use live ads to test the app.

## Initial deployment

Trigger the configured production-branch build for the signature-test Worker. Verify the health response before proceeding with AdMob setup.
