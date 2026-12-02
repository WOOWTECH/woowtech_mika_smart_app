# Native workspace transport candidate

Status: historical native transport foundations from 2026-12-01, not a released
capability or a complete workspace. The current product website entry is documented
in [the iOS website workspace handoff](../ios/docs/WEB-WORKSPACE-ENTRY-1202.md).
It uses an explicitly chosen website profile and preserves existing native records;
it does not enable this candidate bridge or convert native credentials to cookies.

This candidate's target is the selected HTTPS service's existing complete web workspace, using a
native transport rather than exposing the Bearer to JavaScript or converting it to a
browser cookie. The sections below describe that separate foundation's scope.

## Version binding and scope

The positive subset is `woow.native-workspace.core.v1.2`, supplied by the HA line for
candidate image `sha256:8975646c412e6bd6db94c7d204d507a06cd44591ec97f7a760bd04531928dc77`
and bundle `27597e567f8a7008205f17fc8d74f6e846e1661f892d2c9062a036d5758bd65a`.
These constants identify the reviewed contract; they are not proof that a remote
service is running that candidate. Formal HA rc.29 does not advertise this renderer
bridge or its limits. A supported authenticated renderer/capability binding is still
required before enabling it. Missing or mismatched support must show an upgrade
requirement without cookie, browser pairing, or ticket fallback.

[NativeWorkspaceRoutePolicy.swift](../ios/Sources/AssistantPersistence/NativeWorkspaceRoutePolicy.swift) validates operation, method, path, decoded query,
request headers and JSON MIME. `/api/auth/session` is marked for native projection;
its raw response must never reach the page. Unknown methods/routes/queries are
rejected, including implicit HEAD/OPTIONS. The generic wire's `/api/attachments`
option is deliberately excluded by this narrower policy. Query form decoding occurs
once and approved values are re-encoded; identifiers in paths do not accept percent
escapes. Route approval is not server scope authorization or identity validation. The caller must supply an independently
verified profile; it is not inferred from renderer arguments. The committed shared
80-vector corpus is pinned to 15,689 UTF-8 bytes and SHA256
`af91d62b6edfecc73a33d80bc0bed72568908da34abdab7e923718d54331f705`.

[NativeWorkspaceContext.swift](../ios/Sources/AssistantPersistence/NativeWorkspaceContext.swift) accepts only a native snapshot of WebView, main frame,
HTTPS origin, document generation, enabled selected service and profile. It mints a
new opaque document context, tracks at most eight pending identifiers, and rejects
stale completions. The runtime owner still has to invalidate before navigation,
switching, removal, logout or WebContent termination and cancel every returned task.
Neither a token nor a server session identifier belongs in these models.

[NativeWorkspaceTransferStore.swift](../ios/Sources/AssistantPersistence/NativeWorkspaceTransferStore.swift) stages private bounded files and gives the renderer
only opaque handles. Initial file limit is locally fixed at 64 MiB with a configured
ceiling of 100 MiB, not a negotiated server limit. The owner must keep at most one
live context per view and close the old context on generation changes. Each context
has two transfer slots, ordered 64 KiB chunks, declared-size checks and 60 second idle
expiry. A native share lease may retain bytes until the OS consumer finishes; that
lease is never serialized to JavaScript. OS share and HTTP transfer integration are
not implemented by this store alone.

## Platform limits that remain explicit

- URLSession/CFNetwork has no public setting for a 16 KiB **pre-parser** HTTP header
  cap. The route helper rejects materialized response headers above 16 KiB after
  parsing and exposes only approved headers, at most 2 KiB each/8 KiB total. This
  does not meet a strict network-parser allocation bound.
- REST output is JSON-only, request body at most 1 MiB and response at most 2 MiB.
  A future broker must enforce limits while receiving, before invoking the policy
  helper, and recheck source/context before replying. It must refuse redirects,
  use normal TLS, disable cookie handling, and never replay mutations automatically.
- A 403 permission denial alone must not log out a saved connection. A 200 pairing
  response alone is not proof of a usable or durably saved connection.
- Binary inline preview needs a separate safe media decision. HTML/SVG are not
  inline media capabilities; an opaque downloadable attachment does not grant script
  execution or arbitrary local filesystem access.

## Outstanding acceptance

No WK message handler, complete renderer, native session projection, generic REST
broker, binary HTTP upload/download, OS share, logout integration, or actual WebView
acceptance is claimed by these foundation modules. SSE pull is a separate candidate
slice. Only implemented and dynamically verified operations may appear in hello's
capabilities. No capability is advertised by the current hello model.

The renderer must install its native facade before session/bootstrap imports, cover
all fetch and EventSource callers, consume SSE incrementally, manage media blob
lifetimes and respect context invalidation. WebSocket/remote desktop/browser streams,
workers, admin routes and remaining initialization/settings routes need individually
reviewed contracts. Same-origin XSS can invoke permitted operations; trusted renderer
CSP and content isolation remain required.

Apple documents the reply handler for JS messages and prohibits registering a custom
handler for WebKit's built-in HTTPS scheme. We do not use an HTTPS scheme handler:
- https://developer.apple.com/documentation/webkit/wkscriptmessagehandlerwithreply
- https://developer.apple.com/documentation/webkit/wkwebviewconfiguration/seturlschemehandler(_:forurlscheme:)

Validation results are recorded by exact commit in the local team evidence ledger.
Run Swift tests through the shared team queue, using `swift test --filter NativeWorkspace`
and the [REST bounds tests](../ios/Tests/AssistantPersistenceTests/BotNativeRESTBoundsTests.swift);
run both app variants when integrating runtime code.
Simulator fixtures and policy unit tests are not physical-camera, HA pairing, APNs,
actual full-workspace or release evidence.
