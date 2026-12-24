# Complimentary reviewer access (internal testing)

This is not a purchase and does not switch the normal RevenueCat SDK identity.
The separate, unlinked entitlement `soundboardx_review_access` grants the same
local tools and ad-free use. The code is a dedicated random customer ID, not
a RevenueCat secret key or a payment credential.

1. Generate a private random 32-character lowercase hexadecimal value (128 bits)
   in a password manager. Prefix it with `sx-review-`. Never commit the value.
2. In the next internal test build, Settings > Connect & Support > Redeem access
   code, enter that value. The first lookup creates its dedicated customer in
   RevenueCat; a not-yet-granted code does not unlock anything.
3. In the Soundboard X RevenueCat dashboard, Customers, find that exact customer
   ID and grant the **soundboardx_review_access** entitlement (lifetime or a
   sufficiently long renewable grant). Do not attach products, purchases or
   personal information to that customer. Retry after the local 15-second
   cooldown; the grant must be verified before access activates.
4. Test fresh installation, invalid code, paid subscription, rewarded access,
   ad suppression, expiry/revocation, and restarting the app. Re-enter the
   reusable code after process restart. End complimentary access in Settings.
5. Only after testing give the code and instructions privately in Play Console.
   Update privacy wording to explain the optional dedicated ID lookup before
   production rollout.

The public Android SDK key is used only for RevenueCat's HTTPS GET-or-create
customer endpoint, not to grant/revoke access. No login/restore/purchase is
executed against the shared ID. Unknown well-formed codes may create empty
customer records; attempts are locally throttled. The code is a bearer-style
identifier, not authentication; keep it private and revoke if disclosed.
A valid result is leased for at most 15 minutes and refreshed every five
minutes while active, and on resume. Network failures never extend the lease.
The code and lease are kept in memory; no local paid flag or code persistence.
This lookup uses HTTPS transport, not the SDK's signed CustomerInfo mechanism;
the strict Google Play paid entitlement verification remains unchanged.
No Cloudflare or secret API key is required.
