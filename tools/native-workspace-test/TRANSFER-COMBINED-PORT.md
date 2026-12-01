# Transfer slice on the combined candidate

This worktree ports the transfer experiment through `689402dfd15bb5731225d55c2a43328c82f9b65a` onto `f476622e8cd3dbaa0357cc7df621de81df2eb27e`. It does not register a transfer handler, advertise a capability, or activate product ingress.

The two lines of development overlapped in the gate, prepared operation and WebMessage callback. The port keeps the combined candidate's SSE deferred-start ticket, delivery-aware resource handling, and SSE tests. It adds the transfer experiment's separate worker-claim marker, asynchronous cancellation completion, cleanup-aware control replies, and associated gate/callback tests. These two initiation markers have independent uses; a production adapter must still define and review their shared ownership rather than assuming that they jointly prevent physical I/O after retirement.

`run-jvm.py` includes the transfer suites alongside the combined candidate's callback, JSON, ingress, lifecycle and SSE suites. Tests use synthetic sessions, bytes, network interceptors and test fixtures. See `TRANSFER-INTEGRATION-GAP.md` for the test-only 401 acknowledgement contract, cleanup limits and remaining physical I/O ordering gap. This port is an integration candidate, not evidence from a device or production server.
