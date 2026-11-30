# Android conversation follow-up, 2026-11-30

Source: owner-requested Omnigent conversation `7fbd02a11b0040fea07b556c4f5d4c4d`, including its release candidate PR #91 and chat/settings PR #83. Android and iOS work are independent candidates; Android release status is not evidence of an iOS release.

| Area | Android candidate | iOS candidate and remaining evidence |
| --- | --- | --- |
| Native HA pairing | QR and manual entry; physical camera exchange was not completed in the reported HA window. | PR #85 provides both entries, confirmation and Keychain bearer storage. Both editions passed a synthetic manual-cancel simulator test. Actual camera, request count, live exchange, restart and stream require joint device/server validation. |
| Chat appearance | Site-style header, bubbles, Markdown, composer, execution details, cards and long-message expansion. | Existing local-assistant views and basic native text/Markdown use shared palette components. Native service long user messages now have expansion for text exceeding 600 characters or eight explicit lines; visual wrapping alone is not yet detected. Execution details, interactive cards, attachments and complete screenshot comparison remain. |
| Settings and notifications | Site-style settings sheet, subpages and notification UI. | Existing shared bot-style sheets are present in both editions; visual comparison and operation remain incomplete. Native iOS APNs backend contract, registration, delivery and lifecycle are independent of Android FCM and not complete. |
| Audio | Bounded offline instrumental WAV generation; no natural voice or imported-recording mix. | PR #87 has bounded WAV generation and two tests; both editions built for simulator. Actual playback, sharing, Mandarin speech, imported audio mixing and ducking remain. No text-to-music model is claimed. |

HA's deployed rc.28 is not the proposed Android FCM or audio attachment MIME changes. M4A/OGG/FLAC attachment downloads are reported broken there; its TTS preparation reports not ready. Do not use candidate-server tests as evidence of production or device behavior.

The prior Android/HA physical QR attempt stopped before a baseline and actual QR scan; it is unexecuted, not a pass or a product failure. For iOS cancellation, a real device test also needs a privacy-preserving count of both `/api/auth/pair` and `/api/pair`, with a successful exchange as a positive control, as well as the HA pending/session-set comparison. Until those are captured, report the POST count as not measured.
