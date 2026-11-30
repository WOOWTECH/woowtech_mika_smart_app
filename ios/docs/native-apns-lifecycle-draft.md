# Native APNs lifecycle: model and draft integration

Status: **draft, disconnected and not registered**. `NativePushLifecycle` is a per-service
state model; `NativePushRecovery` adds a secret-free file ledger and restores
consent and possible cleanup after a process restart. Neither requests permission,
stores a token, sends a request or is wired into the app. A confirmation means
only the future adapter's validated acknowledgement, never delivery. It must
not be presented as working push.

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

### Bearer and app variants

At the pinned upstream revision, [`request-auth.ts`](https://github.com/milind-soni/OpenMausBot/blob/b832de78c43c8d76e92d6f50fb1a8d33be364480/server/request-auth.ts) authenticates an `omb_sess_` bearer for non-cookie-only sessions and
permits the client scope on `/api/push/device`; the route derives the key from
the session. The [route tests](https://github.com/milind-soni/OpenMausBot/blob/b832de78c43c8d76e92d6f50fb1a8d33be364480/server/routes/phone-push.test.ts) exercise a synthetic bearer session. This is source/fixture evidence,
not an authenticated test of the deployed HA instance. The HA Android route
instead requires `via: cookie`, origin proof and a session header.

At PR #85 commit `2722dd7e`, the Store app (`io.woowtech.assistant`) and Bot
app (`io.woowtech.assistant.bot`) both compile the Bot code and share the same
notification delegate. Store Debug and Release disable `WoowFeatureBotPush`
and configure no Firebase app ID; Bot enables that flag and declares its own
Firebase app ID. Both project entitlements currently say development APNs;
release signing and the actual installed app's topic/environment remain to be
verified. The existing delegate passes the APNs callback to the Firebase-based
controller, which excludes native services. A native raw APNs adapter would need
coordinated token ownership with that controller; switching it on now would be
unsafe. Apporo's non-`WOOWTECHBOT` path is referenced by the source, but its
separate app configuration and entitlement were not verified in this audit.

The native retirement path currently attempts logout and then cleans the retired
profile's Keychain entry; it does not retain a credential for a pending native
push revoke. A future integration must resolve that ordering and offline recovery
before it registers anything. The upstream implementation also moves a token
between keys within one server, so multiple pairings to the same server require
explicit ownership and isolation tests.

### Recovery component boundary

The ledger is keyed by a caller-supplied immutable profile UUID and contains only
the UUID, version, explicit opt-in and conservative cleanup marker. Missing
records start opted out; corrupt, unknown-version and wrong-profile records fail
closed. Restore never restores OS authorization, token revision, in-flight work
or a registration confirmation. The wrapper writes the marker before returning
a registration intent and retains in-flight cleanup if a later write fails.
Transport availability is an in-memory gate that defaults closed on every
launch. A future adapter must open it only after validating a native iOS
contract for this identity. Unavailability prevents both registration and
cleanup dispatch without clearing the cleanup marker; losing it during a
registration makes a late success insufficient to confirm registration. This
boolean is a scheduling safeguard, not protocol discovery or a substitute for
identity-bound capability and acknowledgement. No current app code opens it.
Opt-out invalidates in-memory eligibility immediately even when persistence
fails; the caller must report and retry the failed write, since a restart can
otherwise recover the old preference.

`NativePushFileLedger` requires a dedicated app-private directory and serialized,
single-owner access. Atomic file replacement prevents partial records, but no
power-loss durability guarantee or interprocess coordination is claimed. No
network adapter may rely on it as a proven write-ahead log until durable storage,
crash and disk-full behavior are verified on supported iOS versions. No current
App code creates this store or consumes its intents.

The file implementation bounds reads before decoding: it accepts at most
4096 bytes and probes only one additional byte to reject an oversized file.
An oversized write fails before replacing the existing record. This protects
the disconnected recovery model from loading an unbounded damaged ledger; it
does not establish durable consent, relay revocation, or a live push path.

At PR #85 base `91b1070262ec0495918696a4875dfb79a3a1eba4`, a source-only
recheck found the same HA rc.28 source lock and Android cookie-only gate. The
upstream DELETE route calls `remove` and returns the resulting local device
state; `remove` persists local deletion before asking the relay and does not
turn an unsuccessful relay result into a failed DELETE. A successful or absent
local-device response therefore remains insufficient proof of relay cleanup.
This recheck did not contact a running HA service or change its configuration.

## Required integration contract (proposal, not implemented)

Before enabling this model, agree on identity-scoped authenticated discovery,
readiness and a stable, versioned raw APNs registration/revocation protocol for
the actual deployed backend and relay. Bind each request and acknowledgement to
the saved HTTPS origin and current native session; reject redirects and unrelated
origins, constrain responses, and never log credentials, tokens or payloads.
Use a dedicated per-service instance so sign-out, re-pairing and service removal
cannot operate on another identity. Do not turn consent on implicitly or request
system authorization until the person explicitly opts in.

The eventual owner must serialize model access and durably persist its secret-free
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
