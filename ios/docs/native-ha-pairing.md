# Native woowtechbot pairing

The woowtechbot service picker provides native QR and manual HTTPS origin plus code entry. Both display the destination before the user confirms. The HA mobile QR is `https://<origin>/pair#code=<one-time-code>`; the fragment stays on the device until confirmation. The app then exchanges the code through `POST /api/auth/pair`, stores the returned session credential in its own Keychain service, and uses bearer authorization for the native text client and its event stream. It does not open the pairing page or use a website cookie.

The legacy `openmausbot://pair` form is accepted only when it carries an HTTPS `address` and either a supported short `code` or the verified `omb_pair_` credential in `token`. The latter is exchanged as `credential` through `/api/pair`, not reinterpreted as a short code. Invitations containing unsupported fields, including E2E or alternate endpoint descriptors, are rejected; they need an implementation of those protections before they can be supported.

This first native client covers text messages and event-driven refresh. Other rich cards, attachments, CSV workflows and native push registration are separate work. In particular, HA rc.28's Android push endpoint requires a cookie session and rejects the native bearer credential; a native push contract must be agreed separately. Do not infer push support from a successful chat session.

## Acceptance still required

- Build and run the native pairing tests and both iOS app variants, then exercise the actual native screens on a simulator.
- On a coordinated physical camera device, scan and cancel; verify both zero exchange requests and an unchanged server session-ID set and local service list. A simulator is not a camera acceptance test.
- With fresh codes, confirm QR and manual pairing, check duplicate taps, expired and already-used codes, TLS and offline errors, restart persistence, bearer-only chat and event-stream recovery.
- Test CSV selection, preview and sharing, Wi-Fi/cellular transitions, and the push-token lifecycle separately from the server access token.

Never include a working QR, pairing code, access token, session identifier or private server response in logs, screenshots or reports.
