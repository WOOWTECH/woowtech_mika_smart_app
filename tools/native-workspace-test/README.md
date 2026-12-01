# Candidate workspace callback tests

These offline tests do not register a product handler, contact a server, or use a device.

```sh
JAVA_HOME=/path/to/jdk17 python3 tools/native-workspace-test/run-jvm.py
node tools/native-workspace-test/adapter-wire-test.cjs
```

The JVM runner needs the listed Kotlin 2.1.20, serialization, OkHttp, Okio and JUnit artifacts already in the Gradle cache; it reports missing artifacts without downloading them. `GRADLE_USER_HOME` selects another cache. Its Android/WebKit stubs and queued handler exercise the real candidate callback and gate but cannot establish Android platform behavior. The download and upload tests use synthetic interceptors and staging directories. The Node test executes the unchanged instrumentation adapter asset and checks its wire messages. The Android instrumentation tests exercise the actual WebView and adapter together when run separately on an authorized test device.

The gate retains up to 65,536 admitted or rejected wire IDs per context to prevent queued replies from matching a reused ID. At exhaustion, the callback invalidates that context and cancels its registered work without sending a reply for the unrecorded ID. The fixed adapter does not negotiate this bound, so its pending promises will need to time out or be frozen by the future lifecycle integration.

The candidate dispatcher returns its cancellation function only after dispatch starts. Invalidation or cancel between ticket registration and return of that function can therefore allow work to start before cancellation reaches it. The callback delivers the cancellation once the function becomes available, suppresses late replies, and tests those properties; it does not guarantee that unstarted work never begins. A future dispatcher needs a side-effect-free prepared operation with its own cancellation handle installed before scheduling, and an atomic start-versus-retirement decision shared with lifecycle invalidation. A standalone `isActive` check still leaves a check/start race. The dispatcher must also dispose of a resource created as cancellation wins. Cancellation cannot prove a server mutation was rolled back.

No real broker dispatcher is connected. `download.open` provides a per-call pending handle and `upload.finish` can cancel its transfer handle. A future integration must preserve their individual ownership. `events.read` can be interrupted while waiting, but cancellation racing a completed read may already have consumed bytes; `events.open` has no independent pending handle, and closing its broker retires more than one operation. These cases need explicit resource ownership and race handling before advertising them.
