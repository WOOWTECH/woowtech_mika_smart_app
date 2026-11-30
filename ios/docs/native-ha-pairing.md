# Native woowtechbot pairing

The woowtechbot service picker provides native QR and manual HTTPS origin plus code entry. Both display the destination before the user confirms. The HA mobile QR is `https://<origin>/pair#code=<one-time-code>`; the fragment stays on the device until confirmation. The app then exchanges the code through `POST /api/auth/pair`, stores the returned session credential in its own Keychain service, and uses bearer authorization for the native text client and its event stream. It does not open the pairing page or use a website cookie.

The legacy `openmausbot://pair` form is accepted only when it carries an HTTPS `address` and either a supported short `code` or the verified `omb_pair_` credential in `token`. The latter is exchanged as `credential` through `/api/pair`, not reinterpreted as a short code. Invitations containing unsupported fields, including E2E or alternate endpoint descriptors, are rejected; they need an implementation of those protections before they can be supported.

The native client covers text messages and event-driven refresh; the current candidate also renders supported activity steps and expandable tool output, with standalone parser checks but no integrated app validation yet. Other rich cards, attachments, CSV workflows and native push registration are separate work. In particular, HA rc.28's Android push endpoint requires a cookie session and rejects the native bearer credential; an iOS APNs contract must be agreed separately. Do not infer push support from a successful chat session.

## Acceptance still required

- Build and run the native pairing tests and both iOS app variants, then exercise the actual native screens on a simulator.
- On a coordinated physical camera device, scan and cancel; verify both zero exchange requests and an unchanged server session-ID set and local service list. A simulator is not a camera acceptance test.
- With fresh codes, confirm QR and manual pairing, check duplicate taps, expired and already-used codes, TLS and offline errors, restart persistence, bearer-only chat and event-stream recovery.
- Test CSV selection, preview and sharing, Wi-Fi/cellular transitions, and the push-token lifecycle separately from the server access token.

Never include a working QR, pairing code, access token, session identifier or private server response in logs, screenshots or reports.

## Debug-only exchange attempt observation

An explicitly instrumented Debug launch with `-UITestNativePairDiagnostics` displays per-process counts of native `POST /api/auth/pair` and `POST /api/pair` attempts. Only fixed categories and counts are retained; origin, code, headers, request and response bodies, tokens and session IDs are not recorded. The counts survive closing and reopening the pairing sheet in the same app process, and reset on process restart. Release builds do not contain this diagnostic.

For a coordinated device acceptance, start a fresh instrumented process, record both zero baselines, scan and cancel, then reopen the sheet and record the counts. In the same process, explicitly confirm a fresh invitation and reopen the sheet to verify that the expected category increased as a positive control. The counter measures attempts at the app transport boundary, including failed responses; it does not independently prove server receipt. Redirects are refused. Combine this with HA's pending invitation and complete session-ID-set comparison; do not expose the QR, secret or session ID. A simulator or a fake transport is not physical camera/server evidence.
