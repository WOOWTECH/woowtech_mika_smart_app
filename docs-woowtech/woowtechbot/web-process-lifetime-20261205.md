The API35 accessibility investigation has a reproducible missing-subtree observation in a plain WebView. This remains an unresolved release gate. The current diagnostic does not change the app's WebView lifecycle or claim physical TalkBack acceptance.

Fixed source: `cbe81a0aaa94009dcfff5ec5b71b727024487fc4`. [Run47387850445](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47387850445) uses two fresh API35 emulators, `com.android.webview`124.0.6367.219, and the same APK pair. Each opens and closes eleven synthetic hosts without input, then attempts one textarea ACTION_CLICK in a twelfth host. This is not a replay of the eleven earlier product methods.

| Evidence | Warm host process | Reset host process |
| --- | --- | --- |
| Target result | Readiness failed; zero actions attempted | One click accepted, one composer focus event |
| Target document | Complete, empty composer/editor, no input/focus/submit events | Same idle conditions before action |
| Target AX subtree | Document children0, editables0/buttons0 at admission and after original35-second wait | Document children6, editables2/buttons2 |
| Host lifetime | Same PID and process token throughout | Original PID death observed once; new PID/token before target |
| Cleanup | All12 hosts acknowledged all5 cleanup steps | All12 hosts acknowledged all5 cleanup steps |
| Reader/settings | Reader PID/token/generation and observed settings unchanged within arm | Same invariants within arm |

Both arms met the comparison prerequisites after replaying the source-bound parser against the original instrumentation. ZIP digests, source, APK hashes, provider, fixture and settings were checked. The complete run remains failed because the warm target failed.

The first childless predecessor snapshot occurred in cycle2 in both arms. The reset arm also had childless snapshots at cycles6 and9. Predecessors closed after native/DOM readiness, without requiring editable nodes: these are single observations, not sustained timeouts or passing accessibility actions. Later hosts exposed controls again, so this does not establish a fixed twelfth-host failure or monotonic exhaustion.

Process replacement resets several provider and connection states. This one comparison supports a process-lifetime association, not a specific stale leaf-cache cause. The reset target's initial ready traversal took934ms versus57ms in the warm arm. The150ms JavaScript probe, accessibility traversal and changing native status TextView can perturb timing. This experiment queried the reader's identity, not its root tree; earlier independent-reader root observations must not be attributed to this run.

The prior [run47385409241](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/47385409241), source698499b2, failed both arms during first-host DOM classification before the target. It is ineligible for comparison. Its unexpected active value was not emitted. The cbe correction records incomplete documents as loading within the original35-second bound and retains rejection of malformed completed documents. It does not turn the prior failed run into a pass.

Reproduction inputs:

| Artifact | Bytes | SHA256 |
| --- | --- | --- |
| Isolated app APK | 120401399 | `71e24687435bfd6fd89576bf0eea4cb4503bd5dd3ac5e4e52a1be71cd802bcf9` |
| Matching instrumentation APK | 18514126 | `9692e663f2d41a34158f2f57182fe4d5a85d7543d50ae4d84aa30770cc5d661a` |
| Original APK archive15866774850 | 95637298 | `7c476204436d1b2846601189cd585ca29db60bbc44659a0c80436004376f6ce4` |

The next bounded diagnostic reuses those exact APKs and only runs the warm selector with the existing pinned public Chromium161.0.8199.0 provider on one disposable GitHub emulator. Its workflow runs on the dedicated `codex/android-web-process-provider-1205` branch or manual dispatch; do not dispatch another run when the branch push has already started one. No app build, physical device, production provider replacement or automatic retry is included. The diagnostic records workflow source separately from the fixed APK source, verifies public provider bytes/certificate and unchanged payload after signing with the public emulator test certificate, and verifies the actually selected provider. Provider installation and reboot are additional setup differences; this is not a unique-patch causal test.

A161 pass would mean this fixed stimulus did not reproduce on that provider. An eligible same-phase failure would show that the symptom is not confined to124. Neither result alone proves a product repair, a particular upstream patch, or behavior on POCO's provider. Ineligible setup, cleanup or identity results remain failures with raw evidence retained.
