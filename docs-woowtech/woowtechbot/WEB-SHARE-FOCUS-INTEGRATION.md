# Website sharing and editable accessibility focus

This slice implements two Android website-host follow-ups to the `.37` source:
sharing through Android's chooser and editable focus after an accessibility click.
The integration branch starts at `92e4c080c3040ee52efe638662dc7ab036c0221c`.

## Acceptance

Sharing must start through the product `BotServiceActivity`, with a registered
service's isolated profile and a real WebView message callback. The selected,
visible top-level website and an explicit native confirmation authorize sharing.
Page-provided origins, generation numbers, or gesture flags are not native proof.
An old confirmation cannot launch after navigation, service selection changes,
backgrounding, or destruction. The chooser may pause the host; files already
offered to the chooser must remain readable for their bounded lease.

Test text/URL, image, and document payloads, cancellation followed by another
request, invalid iframe/oversize input, navigation/background invalidation, and
file expiry/cleanup. File grants are read-only. Opening the chooser is distinct
from selecting a receiver and from the receiver actually reading identical bytes.

Editable accessibility tests must call `ACTION_CLICK` on the original virtual
node and observe the corresponding DOM input focus. A test that uses
`ACTION_FOCUS` or JavaScript `focus()` instead cannot replace that assertion.
Keep independent touch and `ACTION_FOCUS` controls, textarea/contenteditable
composition, and non-editable button activation. InputConnection composition
does not validate a particular Chinese IME candidate UI or TalkBack speech.

## Reproduction and evidence

`.github/workflows/direct-web-share-focus.yml` builds the app and test APK from
one exact commit, then runs API 35 and 36 independently. The runner requires a
disposable GitHub emulator and the isolated package. The checked-in method list
must match executed methods; missing, duplicate, skipped, or failed tests cannot
produce a passing receipt. Each result records the commit, system image,
WebView version, individual methods, and problems.

Record new results separately from the earlier API 36 failures on both the
product and plain WebView. A successful new run will not erase those records.
No old simulator result, unrelated iOS result, or POCO result applies to this
new integration until it is executed on that source.

Current status: implementation in progress; no passing integrated run yet.
