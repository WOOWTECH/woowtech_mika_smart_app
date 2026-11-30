# Native APNs lifecycle: model and draft integration

Status: **draft, disconnected**. `NativePushLifecycle` is a per-service, in-memory
state model. It requests no permission, stores no token, sends no request and is
not wired into the app. A confirmation means only the future adapter's validated
acknowledgement, never delivery. It must not be presented as working push.

## Evidence checked 2026-11-30

* HA [rc.28 config](https://github.com/WOOWTECH/Woow_ha_woowtechbot_add_on/blob/638c235acfdd60d7181f524bbabf5c511b9ce7e6/config.yaml) identifies version 0.1.7-rc.28; its
  [source lock](https://github.com/WOOWTECH/Woow_ha_woowtechbot_add_on/blob/638c235acfdd60d7181f524bbabf5c511b9ce7e6/source.lock.json) pins OpenMausBot `b832de78c43c8d76e92d6f50fb1a8d33be364480`. The deployment version is reported in
  `android-followup-20261130.md`; no live authenticated deployment was tested here.
* HA's [Android patch](https://github.com/WOOWTECH/Woow_ha_woowtechbot_add_on/blob/638c235acfdd60d7181f524bbabf5c511b9ce7e6/patches/0018-android-push.patch) adds `/api/woowtech/android-push/device`, accepts an FCM token and requires
  a same-origin cookie session plus matching session header. Its tests reject
  bearer-only requests. This is not the native raw APNs route.
* The pinned upstream [route](https://github.com/milind-soni/OpenMausBot/blob/b832de78c43c8d76e92d6f50fb1a8d33be364480/server/routes/phone-push.ts) and [schema/implementation](https://github.com/milind-soni/OpenMausBot/blob/b832de78c43c8d76e92d6f50fb1a8d33be364480/server/phone-push.ts) define `GET`, `PUT`, `DELETE /api/push/device` for a live paired phone.
  `PUT` accepts `platform: apns`, a hex token, `environment` and optional pairing
  tag and kinds. Identity comes from authentication, not the body; the
  [phone key](https://github.com/milind-soni/OpenMausBot/blob/b832de78c43c8d76e92d6f50fb1a8d33be364480/server/routes/phones.ts) rejects cookie-only sessions. `PUT` can report relay `registered`, `pending`
  or `off`, and GET reports device metadata and server status without the token.
  The [upstream document](https://github.com/milind-soni/OpenMausBot/blob/b832de78c43c8d76e92d6f50fb1a8d33be364480/docs/phone-push.md) says this feature is switched off until configured.
* The pinned implementation removes the server's local record before calling
  the relay; relay failure returns null or a non-success response without making
  DELETE fail. Thus a 200/absent response does **not** prove relay revocation.
  Source availability and a route do not prove the deployed relay, Apple topic,
  configuration, bearer pairing compatibility, or end-to-end delivery.
* Existing `BotPushController` intentionally excludes native pairings. The
  separate `woowtechbot-ios-push-contract.md` describes a proposed cookie-based
  FCM-to-APNs route, not this native API and not verified deployment support.

## Required integration contract (proposal, not implemented)

Before enabling this model, agree on identity-scoped authenticated discovery,
readiness and a stable, versioned raw APNs registration/revocation protocol for
the actual deployed backend and relay. Bind each request and acknowledgement to
the saved HTTPS origin and current native session; reject redirects and unrelated
origins, constrain responses, and never log credentials, tokens or payloads.
Use a dedicated per-service instance so sign-out, re-pairing and service removal
cannot operate on another identity. Do not turn consent on implicitly or request
system authorization until the person explicitly opts in.

The owner must serialize model access and persist its secret-free
`mayExistOnServer` marker *before* sending registration. After restart restore
that marker for the same identity; retain the ability to authenticate cleanup
before deleting credentials. If cleanup cannot be authenticated or the network is
unavailable, keep it pending and explain the limitation. A credential lifecycle,
durable ledger and UX for this are still needed. Raw tokens must remain in
appropriate protected memory/storage only as necessary and must not be persisted
in this model. Token revision UUIDs are local, random and non-secret; issue a new
one on rotation. Clear local eligibility immediately on opt-out, authorization
loss, logout or removal. Serialize network effects: reconcile ambiguous PUTs by
revoking before registering again, ignore stale callbacks, and retry failures with
bounded backoff. A process crash between revocation and persistence is safe only
if the eventual protocol guarantees idempotent revoke.

Only a validated identity-bound response with authoritative relay registration
can confirm a register; only authoritative removal from all senders can confirm
a revoke. The current upstream DELETE does not meet that bar. Until the backend
provides durable relay cleanup and a verifiable acknowledgement, do not pass its
absent response to `finish(..., confirmed: true)` for revocation. Generic alerts,
server-side session revocation, APNs sandbox/production topic and credentials,
signing/entitlements, permission handling, token rotation, and physical-device
delivery and revoked/offline behavior need separate implementation and evidence.
