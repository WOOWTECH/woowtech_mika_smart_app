# Native Android push: contract candidate and integration status

Reference: [HA PR #39](https://github.com/WOOWTECH/Woow_ha_woowtechbot_add_on/pull/39), candidate `26f0b3fd08bc7fccd595d771262f1189a20baf3f`, `docs/native-android-push-contract.md`. This is a candidate, not evidence that any HA, PaaS or Podman service has deployed it. The published HA rc.28 supports native pairing/chat but its Android push device endpoint is cookie-only.

## Inventory

- The existing `BotPushHttpApi` and `BotPushConnections` discover a WebView profile's cookie session and require the cookie capability, fixed `/api/woowtech/android-push/device` path, client scope and same captured session. They register through the existing lifecycle and identity-only durable ledger. This is separate from native authentication.
- `BotPairingAttempt` and `BotNativeStore` create and encrypt native connections with a paired access token and session; `BotNativeApi` uses that access token as a Bearer for native chat. The current store has no remove/logout path. The native connections are not in the cookie service registry.
- Firebase token refresh, consent and the registration ledger already exist, but `BotPushConnections`, `BotPushPendingInbox` and `BotPushTapEntry` only resolve cookie-backed services. Thus registering a native connection now could produce notifications the app cannot route or clean up correctly.

## Candidate adapter in this branch

`BotNativePushHttpApi` is deliberately not wired into the app. It requires a captured service UUID, HTTPS origin, native access token, original session ID and original environment ID. Discovery checks Bearer client session and native v1 capability separately from the cookie capability, and rejects changed identities. Its dedicated transport does not send Cookie, Origin or Sec-Fetch-Site and disallows redirects and arbitrary paths. PUT sends the FCM device token in the four-field body; the paired access token appears only in Authorization. Disabled/unready capability prevents PUT; successful registration is an API acknowledgement, not delivery evidence. The existing ledger handles uncertain outcomes; a successful GET with `pending` is not a registration acknowledgement.

The isolated adapter must not be integrated until all of the following are implemented and tested together:

1. Capture and persist the verified session and environment identity without silently rebinding on mismatch; keep the access token in encrypted storage. Handle updates and concurrent native-store access.
2. Include eligible native identities in consent, current-identity checks, token rotation, refresh and the identity-only ledger, without changing the cookie path or allowing one failed service to revoke another.
3. Route native notification acceptance, queueing, previews and taps to the correct native connection and authorized bot/thread, including cold start, duplicate events, revoked sessions and disabled consent.
4. Provide native disconnect/logout: attempt DELETE with the original identity, preserve ambiguous revocation state, and perform secure logout even when DELETE fails; test expired sessions, offline relay, rotation and process death. A local delete or failed DELETE is not remote revocation confirmation.
5. Validate against an explicitly identified backend with this candidate deployed and a separately authorized Firebase configuration, then verify actual FCM registration, delivery, tap, token rotation, logout, offline/reinstall and multi-device behavior. Do not infer success from an API acknowledgement or legacy cookie evidence.

The draft commit uses `[skip ci]` to prevent pull-request workflows from accessing Firebase configuration or running emulator tests. Required GitHub checks may remain pending; the isolated JVM tests do not replace the full Android build and CI suite. Real FCM, device, backend deployment and release are outside this branch's evidence.
