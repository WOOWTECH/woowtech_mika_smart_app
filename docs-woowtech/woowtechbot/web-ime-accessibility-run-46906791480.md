# Website IME/accessibility emulator evidence

Run [46906791480](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/46906791480), head `f80e4835688a2adb29b1424b72df25b4b93a9a3e`, used the same `BotWebImeAccessibilityDeviceTest.kt` as commit `a940e617`. The original run and its artifacts are not replaced by the test change.

* [API 35 job](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/46906791480/job/143555882852): all three tests passed.
* [API 36 job](https://github.com/WOOWTECH/woowtech_mika_smart_app/actions/runs/46906791480/job/143555882915): all three tests failed before IME input, after `ACTION_CLICK` returned true. The error was `composer did not receive focus` twice and `editor did not receive focus` once. The failure did not establish why the click failed to focus the DOM.

The fixture includes a textarea, which the product startup classifier recognizes as a form. The host initially covers the page, then reveals it and composes its native switch button. The original test waited only for an editable accessibility node, which can appear before this transition finishes; it did not record the overlay, window focus, DOM event trace, or active element on failure. An early action is a plausible timing problem, not a proven explanation of the API 36 result.

The updated test waits for the host switch button, an attached and shown WebView with window focus, and a visible editable node before making the same accessibility click. It still requires the requested DOM element to become active before obtaining an input connection; it does not call DOM focus, fall back to a different click, skip the API, or retry the failed click. A failure now reports window/view/node state, DOM active element and focus/click event trace. A new run on both API levels is needed to establish whether readiness resolves the original failure or exposes a real focus problem.
