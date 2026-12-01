# Native workspace renderer/policy interoperability fixture

This standalone check uses the unchanged HA `20261201-renderer-review-1` and
`20261201-renderer-files-2` transport fixtures and compiles the repository's
`NativeWorkspaceRoutePolicy.swift` and `BotServiceModels.swift`. `run.py` checks
all four inputs against reviewed SHA-256 values and the current Git HEAD; a
deliberate source update requires a new review before updating the pins. Each
renderer runs independently and reports its own seven separately named cases.

Run through the shared team queue; this compiles Swift and needs Node:

```sh
python3 /Users/woowtech/Documents/WOOWTECH-iOS-validation/woowtechbot-20261126/team-1129/teamrun.py \
  raw --label native-renderer-swift-policy -- \
  python3 ios/scripts/tests/native-workspace-renderer/run.py
```

The hello, profile, transport responses and session projection are synthetic.
The Swift policy identifies the session route as requiring projection; the
harness models that projection and refuses its own raw-session bypass. This is
not a test of a production broker, actual session projector, WKWebView, real
HTTP, network, server, or device. The seven cases do not exercise download or
SSE, even though the newer renderer includes file functionality. All data is
synthetic.
