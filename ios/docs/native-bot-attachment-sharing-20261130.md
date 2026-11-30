# Native Bot message attachment sharing — 2026-11-30

Historical implementation note: a later [playback change](native-bot-attachment-playback-20261130.md) adds user-initiated audio playback. The statements below about playback describe the earlier sharing-only candidate.

Base: PR #95 commit `794d1496914a50ba2515c0f36e163078dd522f1a`. Existing project documentation identifies HA rc.28 with OpenMausBot `b832de78c43c8d76e92d6f50fb1a8d33be364480`; this audit examined those pinned sources, not a live HA service.

## Source contract

- The pinned [wire message](https://github.com/milind-soni/OpenMausBot/blob/b832de78c43c8d76e92d6f50fb1a8d33be364480/packages/phone-protocol/src/wire.ts) defines `file` and `audio` attachment `path` and `mime`, with file `name` and optional audio transcript. A path is not a download URL.
- The pinned [thread route](https://github.com/milind-soni/OpenMausBot/blob/b832de78c43c8d76e92d6f50fb1a8d33be364480/server/routes/threads.ts) accepts JSON `POST /api/threads/{threadId}/messages/{messageId}/file` with `path`, checks the actual stored message and attachment, and streams the file with response MIME and length. It permits only text messages; user messages use a separate text-tag check. This UI offers retrieval only for bot text attachment records.
- The pinned [auth policy](https://github.com/milind-soni/OpenMausBot/blob/b832de78c43c8d76e92d6f50fb1a8d33be364480/server/request-auth.ts) accepts non-cookie-only paired Bearer sessions and includes this GET/POST route in the client allowlist. Authorization is still server-dependent and can fail; no live Bearer request was made here.
- The pinned [file type mapping](https://github.com/milind-soni/OpenMausBot/blob/b832de78c43c8d76e92d6f50fb1a8d33be364480/server/message-file.ts) derives response MIME from server file extension; it is not proof of valid contents.

## Implemented boundary

The user explicitly starts retrieval. The request uses the selected verified service origin, a validated thread/message identifier, existing Bearer credential and the reference solely in JSON body. The existing URLSession delegate refuses every redirect. The response must be HTTP 200 from the exact request URL and one of the explicitly mapped MIME types. The code limits both declared length and bytes read to 8 MiB, verifies a minimal signature (or UTF-8 text), detects a mismatched declared length, and cancels on request cancellation/disappearance. It does not log the credential, reference, response body or server errors. No app-created attachment file is written: an iOS share sheet receives typed in-memory bytes. The sheet opening is not proof that the user saved or another app successfully opened the file.

The current allowlist is PDF, UTF-8 plain text, MP3, WAV and M4A/MP4 audio. An audio record accepts only those three audio MIME types. Signature checks are deliberately shallow, not a decoder or proof of playback. Formats including AAC, OGG, Opus, FLAC, office documents, archives, and images are not supported by this sharing slice. Audio playback and generation are not implemented. The existing project notes report problems with some audio downloads on HA rc.28; no format or actual download has been verified against that deployment or a device here.

## Verification and remaining work

`BotNativeAttachmentTests` provides synthetic `URLProtocol` cases for Bearer and body routing, invalid IDs and credentials, reference isolation, status/MIME/magic, declared and actual size limits, truncation, redirect rejection and cancellation. `NativeBotMessageChecks` updates parser fixtures. These are fake-transport tests, not a real HA or device test; neither Swift tests nor the app were compiled or run due the user's disk/build restriction. Lightweight static checks and their outcome belong in the task report, not as execution claims for these tests.

Integration must run those tests and an iOS build, then separately verify cancellation timing, share-sheet data/UTI interoperability and accessibility in each edition, and with authorized real server/device data verify session scope, exact message membership, content-type and failures before claiming actual file delivery. Receiving apps may handle typed data differently or decline it. No audio session/mixing, pairing UI or APNs change is included.
