# Security backend — signature-test stage

This Worker is deliberately separate from the Flutter application. It checks the D1 connection at GET / and verifies AdMob callback signatures at GET /admob/ssv. It does not create sessions, grant premium, verify Play Integrity, or write reward records. Do not configure the live AdMob callback or release the app based on this stage.

Cloudflare Worker: dawn-bird-cc6b. Branch: premium-tools-test. Set the Cloudflare build root to security-backend, leave build command blank, and use npx wrangler deploy as the deploy command. Keep automatic builds disabled until the configuration has been checked; disable non-production branch builds. The Wrangler configuration preserves dashboard variables and the existing D1 binding. No Google or Cloudflare credentials belong in this repository.

After an explicitly authorized deployment, check GET / for status=online, database=connected and mode=signature-test. GET /admob/ssv without a signed query must return 400; a malformed signature must fail. A real AdMob test callback and the full authenticated entitlement flow remain untested. Do not use live ads to test the app.

## Initial deployment

Trigger the configured production-branch build for the signature-test Worker. Verify the health response before proceeding with AdMob setup.

## Staged entitlement API

The new module is deployed with LIVE_ENTITLEMENTS=false. Public session/status routes return 503 and the SSV verifier still never grants rewards. No extra console setting is required for this stage. Before enabling, test with Play-distributed client, verify credentials and matching signing pins, verify both D1 tables and transactional replay behavior, add rate limiting, update privacy disclosures and validate AdMob reward delivery. Do not save live SSV URL yet. Client must use random 32-byte base64url install secret stored privately, UUIDv4 session ID, and SHA-256 base64url request hash of soundboardx:v1:session:<secret>:<sessionId>:<action>. Use the session ID as AdMob custom_data, never the secret. Session/status require POST JSON. Server durations are fixed at current app defaults (2h / +4h once); synchronize the UI with server durations before release, rather than trusting client Remote Config durations. Offline cached grant must not be refreshed using client wall clock; no verification on playback. Local-only features remain patchable. Retention and pending callback recovery must be validated before release.

### Bounded staging readiness probe

GET /health/integrity checks configured bindings, entitlement table columns and service-account OAuth, then submits one deliberately invalid token to Google's decode endpoint. D1 records only a coarse state, limits this probe to one upstream attempt per revision, and never stores or returns secrets or upstream error bodies. An invalid-token rejection is not proof that a genuine Play-issued token works. Remove this staging diagnostic before production activation. LIVE_ENTITLEMENTS remains false.
