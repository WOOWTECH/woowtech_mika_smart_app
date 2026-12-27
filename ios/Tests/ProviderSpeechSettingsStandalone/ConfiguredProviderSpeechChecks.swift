@testable import AssistantModels
import Combine
import Foundation

private final class LocalRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    func record(_ value: URLRequest) { lock.lock(); defer { lock.unlock() }; requests.append(value) }
    func snapshot() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
}
private final class LocalSpeechURLProtocol: URLProtocol {
    static let recorder = LocalRequestRecorder()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var captured = request
        if captured.httpBody == nil, let stream = captured.httpBodyStream {
            stream.open()
            var body = Data(), chunk = [UInt8](repeating: 0, count: 4096)
            while body.count <= 4_000_000 {
                let count = stream.read(&chunk, maxLength: chunk.count)
                if count <= 0 { break }
                body.append(contentsOf: chunk.prefix(count))
            }
            stream.close()
            captured.httpBody = body
        }
        Self.recorder.record(captured)
        guard let url = request.url else { return }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"text\":\"local transcript\"}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class Credentials: ModelCredentialStoring {
    enum FixtureFailure: Error { case partialRemoval }
    var values: [String: String] = [:]
    var failAfterRemoval = false
    func read(account: String) throws -> String? { values[account] }
    func insert(_ key: String, account: String) throws { values[account] = key }
    func remove(account: String) throws { values.removeValue(forKey: account) }
    func removeAll() throws {
        values.removeAll()
        if failAfterRemoval { throw FixtureFailure.partialRemoval }
    }
}

private final class RepositoryBox: @unchecked Sendable {
    let repository: ModelSettingsRepository
    init(_ repository: ModelSettingsRepository) { self.repository = repository }
}
private final class ChoiceBox: @unchecked Sendable {
    let store: SpeechChoiceStore
    init(_ store: SpeechChoiceStore) { self.store = store }
}
private final class DispatchSignals: @unchecked Sendable {
    let started = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    func waitForDone() -> Bool { done.wait(timeout: .now() + 5) == .success }
}

/// Sleeps until the check moves time on; a cancelled sleep ends at once.
private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var cancelled: Set<UUID> = []
    var sleeping: Int { lock.lock(); defer { lock.unlock() }; return waiting.count }
    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if cancelled.remove(id) != nil { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                waiting[id] = continuation
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let continuation = waiting.removeValue(forKey: id)
            if continuation == nil { cancelled.insert(id) }
            lock.unlock()
            continuation?.resume(throwing: CancellationError())
        }
    }
    func advance() {
        lock.lock(); let all = Array(waiting.values); waiting = [:]; lock.unlock()
        all.forEach { $0.resume() }
    }
}

@MainActor private final class FakeTransport: AuthorizedSpeechProviderTransport {
    struct Reply { let status: Int; let data: Data; let delayed: Bool }
    var replies: [Reply] = []
    var requests: [URLRequest] = []
    var waiting: CheckedContinuation<Void, Never>?
    func enqueue(_ status: Int, _ body: String = "{}", delayed: Bool = false) {
        replies.append(Reply(status: status, data: Data(body.utf8), delayed: delayed))
    }
    var blockBeforeDispatch = false
    var beforeDispatch: CheckedContinuation<Void, Never>?
    var completed = 0
    func send(_ request: URLRequest, permit: SpeechDispatchPermit) async throws -> (Data, Int) {
        defer { completed += 1 }
        if blockBeforeDispatch {
            blockBeforeDispatch = false
            await withCheckedContinuation { beforeDispatch = $0 }
        }
        try permit.dispatch { self.requests.append(request) }
        precondition(!replies.isEmpty, "unexpected request")
        let reply = replies.removeFirst()
        if reply.delayed { await withCheckedContinuation { waiting = $0 } }
        return (reply.data, reply.status)
    }
    func release() { waiting?.resume(); waiting = nil }
    func releaseBeforeDispatch() { beforeDispatch?.resume(); beforeDispatch = nil }
    func isWaiting() -> Bool { waiting != nil }
    func count() -> Int { requests.count }
    func request(_ index: Int) -> URLRequest { requests[index] }
}

@MainActor private final class FixtureLease: VoiceAudioLease, VoiceAudioCoordinating {
    private(set) var held = false
    func acquire(onRevoked: @escaping VoiceAudioRevocation) -> (any VoiceAudioLease)? {
        guard !held else { return nil }
        held = true; return self
    }
    func activateForRecording() -> Bool { held }
    func release() { held = false }
}
@MainActor private final class FixturePCMSource: ProviderPCMSource {
    var buffer: ProviderPCMBuffer?
    var delayPermission = false
    var pendingPermission: (@MainActor (Bool) -> Void)?
    var permissionRequests = 0
    func requestPermission(_ completion: @escaping @MainActor (Bool) -> Void) {
        permissionRequests += 1
        if delayPermission { pendingPermission = completion } else { completion(true) }
    }
    func start(buffer: ProviderPCMBuffer, activate: @escaping @MainActor () -> Bool,
               mayStart: @escaping @MainActor () -> Bool,
               onFailure: @escaping @MainActor () -> Void) throws {
        if mayStart(), activate(), mayStart() { self.buffer = buffer }
    }
    func stop() { buffer = nil }
}
@MainActor private final class FixtureSystemVoice: VoiceInputDriver {
    var starts = 0, cancellations = 0
    var callbacks: [(UUID, (UUID, VoiceInputEvent) -> Void)] = []
    func start(id: UUID, mayContinue: @escaping () -> Bool, emit: @escaping (UUID, VoiceInputEvent) -> Void) {
        if mayContinue() { starts += 1; callbacks.append((id, emit)) }
    }
    func finish(id: UUID) {}
    func cancel(id: UUID) { cancellations += 1 }
}

@main enum Checks {
    @MainActor static func main() async throws {
        var count = 0
        func check(_ condition: Bool, _ label: String) {
            precondition(condition, label); count += 1
        }
        func waitForRequest(_ fake: FakeTransport) async {
            for _ in 0..<100_000 {
                if fake.isWaiting() { return }
                await Task.yield()
            }
            fatalError("fake transport did not receive request")
        }
        func waitBeforeDispatch(_ fake: FakeTransport) async {
            for _ in 0..<100_000 {
                if fake.beforeDispatch != nil { return }
                await Task.yield()
            }
            fatalError("transport did not reach pre-dispatch gate")
        }
        func waitForCompletions(_ fake: FakeTransport, _ expected: Int) async {
            for _ in 0..<100_000 {
                if fake.completed >= expected { return }
                await Task.yield()
            }
            fatalError("transport did not finish")
        }
        func mainProvider(_ repository: ModelSettingsRepository) throws -> UUID {
            guard let id = try repository.document()?.mainProvider?.id else { fatalError("no main provider") }
            return id
        }
        let suite = "configured-speech-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = Credentials()
        let repository = ModelSettingsRepository(defaults: defaults, credentials: credentials)
        let fake = FakeTransport()
        let flow = ConfiguredProviderSpeech(repository: repository, transport: fake)
        let url = "https://speech.invalid/v1"
        _ = try repository.save(baseURL: url, model: "chat-model", newKey: "fixture-key")
        // The speech provider is a saved provider, picked by its id (here the main model's own).
        let providerID = try mainProvider(repository)
        func choice(_ model: String = "speech-model", _ method: SpeechProviderMethod = .chatInputAudio,
                    provider: UUID = providerID) throws -> SpeechProviderSelection {
            try SpeechProviderSelection(providerID: provider.uuidString, model: model, method: method)
        }
        check(fake.count() == 0, "initialization must not contact a provider")
        do { _ = try flow.beginRecording(try choice(provider: UUID())); fatalError("unknown provider") }
        catch ConfiguredProviderSpeech.Failure.unavailable { count += 1 }
        do { _ = try await flow.probe(providerID: UUID(), model: "speech-model"); fatalError("unknown provider probed") }
        catch ConfiguredProviderSpeech.Failure.unavailable { count += 1 }
        check(fake.count() == 0, "an unknown provider is never contacted")
        fake.enqueue(404)
        fake.enqueue(200, "{\"choices\":[{\"message\":{\"content\":\"ok\"}}]}")
        let method = try await flow.probe(providerID: providerID, model: "speech-model")
        check(method == .chatInputAudio, "fallback selects successful method")
        let first = fake.request(0)
        check(first.url?.absoluteString == url + "/audio/transcriptions", "the provider's own saved address, nothing typed again")
        check(first.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key", "uses the provider's stored fixture key")
        check(first.httpBody?.range(of: Data("RIFF".utf8)) != nil, "probe includes WAV")
        let second = fake.request(1)
        check(second.url?.absoluteString == url + "/chat/completions", "fallback endpoint")
        let short = try flow.beginRecording(try choice())
        let empty = try await flow.transcribe(recording: short, samples: [1, -1])
        let afterShort = fake.count()
        check(empty == "" && afterShort == 2, "short recording must not be uploaded")
        let id = try flow.beginRecording(try choice())
        fake.enqueue(200, "{\"choices\":[{\"message\":{\"content\":\" transcript \"}}]}")
        let text = try await flow.transcribe(recording: id, samples: [Int16](repeating: 1, count: 8_000))
        check(text == "transcript", "transcription returned")
        do { _ = try await flow.transcribe(recording: id, samples: [1]); fatalError("reused") }
        catch ConfiguredProviderSpeech.Failure.invalidAttempt { count += 1 }
        fake.enqueue(401)
        do { _ = try await flow.probe(providerID: providerID, model: "other-model"); fatalError("unauthorized") }
        catch SpeechProviderError.unauthorized { count += 1 }
        check(fake.count() == 4, "unauthorized does not fall back")
        let retainedFull = try flow.beginRecording(try choice())
        fake.enqueue(200, "{\"choices\":[{\"message\":{\"content\":\"retained\"}}]}")
        let fullText = try await flow.transcribe(recording: retainedFull, samples: [Int16](repeating: 1, count: 8_000))
        let fullRequest = fake.request(fake.count() - 1)
        check(fullText == "retained" && fullRequest.url?.absoluteString == url + "/chat/completions",
              "a failed probe changes nothing about the chosen model's recordings")
        let fullJSON = try JSONSerialization.jsonObject(with: fullRequest.httpBody!) as? [String: Any]
        check(fullJSON?["model"] as? String == "speech-model", "recording uses the chosen model")
        let old = try flow.beginRecording(try choice())
        let next = try flow.beginRecording(try choice())
        do { _ = try await flow.transcribe(recording: old, samples: [1]); fatalError("superseded") }
        catch ConfiguredProviderSpeech.Failure.invalidAttempt { count += 1 }
        flow.invalidate()
        do { _ = try await flow.transcribe(recording: next, samples: [1]); fatalError("cancelled") }
        catch ConfiguredProviderSpeech.Failure.invalidAttempt { count += 1 }

        // Bound to the provider, not to every settings write: another main
        // model, a vision answer or a new model list keep the choice usable,
        // even while a trial or a recording is on its way.
        fake.enqueue(200, "{\"text\":\"ok\"}", delayed: true)
        let throughEdit = Task { try await flow.probe(providerID: providerID, model: "speech-model") }
        await waitForRequest(fake)
        _ = try repository.save(baseURL: url, model: "changed-chat-model", newKey: "")
        _ = try repository.setSeesImages(true)
        try repository.updateListedModels(providerID: providerID, models: [ListedModel(id: "whisper-1")])
        fake.release()
        let editedMethod = try await throughEdit.value
        check(editedMethod == .audioTranscriptions, "a trial survives settings changes that leave its provider as it was")
        let afterEdit = try flow.beginRecording(try choice("speech-model", .audioTranscriptions))
        fake.enqueue(200, "{\"text\":\"after edit\"}")
        let afterEditText = try await flow.transcribe(recording: afterEdit, samples: [Int16](repeating: 1, count: 8_000))
        check(afterEditText == "after edit", "the choice is still usable after other settings changed")

        fake.enqueue(200, "{\"text\":\"ok\"}", delayed: true)
        let cancelled = Task { try await flow.probe(providerID: providerID, model: "speech-model") }
        await waitForRequest(fake)
        flow.invalidate()
        fake.release()
        do { _ = try await cancelled.value; fatalError("late success accepted") }
        catch is CancellationError { count += 1 }
        let recording = try flow.beginRecording(try choice())
        fake.enqueue(200, "{\"text\":\"late\"}", delayed: true)
        let result = Task { try await flow.transcribe(recording: recording, samples: [Int16](repeating: 1, count: 8_000)) }
        await waitForRequest(fake)
        flow.invalidate()
        fake.release()
        do { _ = try await result.value; fatalError("late transcript accepted") }
        catch is CancellationError { count += 1 }
        let previous = try flow.beginRecording(try choice())
        fake.enqueue(200, "{\"text\":\"old\"}", delayed: true)
        let oldResult = Task { try await flow.transcribe(recording: previous, samples: [Int16](repeating: 1, count: 8_000)) }
        await waitForRequest(fake)
        let newer = try flow.beginRecording(try choice())
        fake.release()
        do { _ = try await oldResult.value; fatalError("superseded result accepted") }
        catch is CancellationError { count += 1 }
        let newText = try await flow.transcribe(recording: newer, samples: [1])
        check(newText.isEmpty, "newer attempt remains usable")

        // A new key is a new Keychain item: work begun with the old one stops;
        // the next recording takes the new key without another trial.
        let beforeKey = try flow.beginRecording(try choice())
        _ = try repository.save(baseURL: url, model: "chat-model", newKey: "replacement-fixture")
        check(!flow.isCurrentSelection(), "a replaced key ends the recording's binding")
        do { _ = try await flow.transcribe(recording: beforeKey, samples: [Int16](repeating: 1, count: 8_000)); fatalError("old key used") }
        catch ConfiguredProviderSpeech.Failure.stale { count += 1 }
        let withNewKey = try flow.beginRecording(try choice())
        fake.enqueue(200, "{\"choices\":[{\"message\":{\"content\":\"new key\"}}]}")
        let newKeyText = try await flow.transcribe(recording: withNewKey, samples: [Int16](repeating: 1, count: 8_000))
        check(newKeyText == "new key" && fake.request(fake.count() - 1).value(forHTTPHeaderField: "Authorization")
              == "Bearer replacement-fixture", "the new key is used at once, without another trial")
        let changing = try flow.beginRecording(try choice())
        fake.enqueue(200, "{\"choices\":[{\"message\":{\"content\":\"old\"}}]}", delayed: true)
        let changingResult = Task { try await flow.transcribe(recording: changing, samples: [Int16](repeating: 1, count: 8_000)) }
        await waitForRequest(fake)
        _ = try repository.save(baseURL: url, model: "chat-model", newKey: "third-fixture")
        fake.release()
        do { _ = try await changingResult.value; fatalError("old credential result accepted") }
        catch ConfiguredProviderSpeech.Failure.stale { count += 1 }
        let geminiChoice = try SpeechProviderSelection(providerID: providerID.uuidString, model: "gemini-fixture", method: .geminiInline)
        do { _ = try flow.beginRecording(geminiChoice); fatalError("Gemini form for an OpenAI-compatible provider") }
        catch ConfiguredProviderSpeech.Failure.unavailable { count += 1 }

        // The 20 seconds cover the whole trial, every form together.
        let clock = FakeClock()
        let timed = ConfiguredProviderSpeech(repository: repository, transport: fake, sleep: { try await clock.sleep($0) })
        fake.enqueue(404)
        fake.enqueue(200, "{\"text\":\"too late\"}", delayed: true)
        let beforeTimeout = fake.count()
        let timing = Task { try await timed.probe(providerID: providerID, model: "slow-model") }
        await waitForRequest(fake)
        for _ in 0..<10_000 where clock.sleeping == 0 { await Task.yield() }
        clock.advance()
        do { _ = try await timing.value; fatalError("silent provider passed") }
        catch SpeechProviderError.timedOut { count += 1 }
        fake.release()
        for _ in 0..<1_000 { await Task.yield() }
        check(fake.count() == beforeTimeout + 2, "nothing more is tried after the deadline")

        // Exercise the actual PCM->WAV->request->response path using only an
        // injected source and transport; this does not wire any product UI.
        let audioChoice = try choice("speech-model", .audioTranscriptions)
        let token = try flow.beginRecording(audioChoice)
        let source = FixturePCMSource(), lease = FixtureLease()
        var final: VoiceInputEvent?
        let driver = ProviderPCMVoiceDriver(source: source, coordinator: lease, mayFinish: { true },
                                            onEnd: { _ in flow.discardUnsentRecording(token) },
                                            transcribe: { _, samples in
            try await flow.transcribe(recording: token, samples: samples)
        })
        let captureID = UUID()
        driver.start(id: captureID, mayContinue: { true }, emit: { _, event in final = event })
        check(source.buffer != nil && lease.held, "fixture source acquired shared lease")
        check(source.buffer!.append([Float](repeating: 0.5, count: 8_000), sampleRate: 16_000, channels: 1) == .accepted,
              "fixture PCM captured")
        fake.enqueue(200, "{\"text\":\"fixture transcript\"}")
        driver.finish(id: captureID)
        for _ in 0..<10_000 where final == nil { await Task.yield() }
        check(final == .final("fixture transcript") && !lease.held, "captured PCM produces parsed transcript")
        let recordedIndex = fake.count() - 1
        let recorded = fake.request(recordedIndex)
        let body = recorded.httpBody!
        guard let riff = body.range(of: Data("RIFF".utf8)) else { fatalError("missing WAV") }
        let firstSample = body.index(riff.lowerBound, offsetBy: 44)
        check(body[firstSample] == 0 && body[body.index(after: firstSample)] == 64,
              "multipart WAV contains converted 16-bit fixture audio")

        // Exercise a real captured-PCM path while the key changes between
        // transport handoff and the authorized dispatch boundary.
        let fencedToken = try flow.beginRecording(audioChoice)
        let fencedRevision = repository.revision
        let fencedSource = FixturePCMSource(), fencedLease = FixtureLease()
        var fencedEvent: VoiceInputEvent?
        let fencedDriver = ProviderPCMVoiceDriver(source: fencedSource, coordinator: fencedLease,
            mayFinish: { repository.revision == fencedRevision },
            onEnd: { _ in flow.discardUnsentRecording(fencedToken) },
            transcribe: { _, samples in try await flow.transcribe(recording: fencedToken, samples: samples) })
        let fencedID = UUID()
        fencedDriver.start(id: fencedID, mayContinue: { true }, emit: { _, event in fencedEvent = event })
        let fencedBuffer = fencedSource.buffer!
        check(fencedBuffer.append([Float](repeating: 0.25, count: 8_000), sampleRate: 16_000, channels: 1) == .accepted,
              "fenced fixture PCM captured")
        fake.blockBeforeDispatch = true
        fake.enqueue(200, "{\"text\":\"must not dispatch\"}")
        let beforeFenced = fake.count(), expectedFencedCompletion = fake.completed + 1
        fencedDriver.finish(id: fencedID)
        check(fencedSource.buffer == nil && !fencedLease.held &&
              fencedBuffer.append([1], sampleRate: 16_000, channels: 1) == .closed,
              "finishing closes audio and releases its lease before transport")
        await waitBeforeDispatch(fake)
        let windowRepository = ModelSettingsRepository(defaults: defaults, credentials: credentials)
        _ = try windowRepository.save(baseURL: url, model: "chat-model", newKey: "window-fixture")
        fake.releaseBeforeDispatch()
        await waitForCompletions(fake, expectedFencedCompletion)
        for _ in 0..<10_000 where fencedEvent == nil { await Task.yield() }
        check(fake.count() == beforeFenced && fencedEvent == .cancelled,
              "a key replaced after capture but before dispatch sends nothing")
        fake.replies.removeAll()

        // The canceled task must close the permit even if its transport is
        // suspended and later returns after cancellation.
        let canceledToken = try flow.beginRecording(audioChoice)
        let canceledSource = FixturePCMSource(), canceledLease = FixtureLease()
        var canceledEvent: VoiceInputEvent?
        let canceledDriver = ProviderPCMVoiceDriver(source: canceledSource, coordinator: canceledLease,
            mayFinish: { true }, onEnd: { _ in flow.discardUnsentRecording(canceledToken) },
            transcribe: { _, samples in try await flow.transcribe(recording: canceledToken, samples: samples) })
        let canceledCaptureID = UUID()
        canceledDriver.start(id: canceledCaptureID, mayContinue: { true }, emit: { _, event in canceledEvent = event })
        let canceledBuffer = canceledSource.buffer!
        check(canceledBuffer.append([Float](repeating: 0.25, count: 8_000), sampleRate: 16_000, channels: 1) == .accepted,
              "cancel fixture PCM captured")
        fake.blockBeforeDispatch = true
        fake.enqueue(200, "{\"text\":\"must not dispatch\"}")
        let beforeCanceledPCM = fake.count(), expectedCanceledCompletion = fake.completed + 1
        canceledDriver.finish(id: canceledCaptureID)
        await waitBeforeDispatch(fake)
        canceledDriver.cancel(id: canceledCaptureID)
        fake.releaseBeforeDispatch()
        await waitForCompletions(fake, expectedCanceledCompletion)
        check(fake.count() == beforeCanceledPCM && canceledEvent == nil && !canceledLease.held &&
              canceledBuffer.append([1], sampleRate: 16_000, channels: 1) == .closed,
              "cancellation before dispatch sends nothing and keeps audio resources closed")
        fake.replies.removeAll()

        // A canceled recording that never reaches transcribe must not leave a
        // reusable one-shot token, and must not clear the provider selection.
        let abandonedToken = try flow.beginRecording(audioChoice)
        let abandonedSource = FixturePCMSource(), abandonedLease = FixtureLease()
        var abandonedEnds = 0
        let abandonedDriver = ProviderPCMVoiceDriver(source: abandonedSource, coordinator: abandonedLease,
            mayFinish: { true }, onEnd: { _ in abandonedEnds += 1; flow.discardUnsentRecording(abandonedToken) },
            transcribe: { _, samples in try await flow.transcribe(recording: abandonedToken, samples: samples) })
        let abandonedID = UUID()
        abandonedDriver.start(id: abandonedID, mayContinue: { true }, emit: { _, _ in })
        let abandonedBuffer = abandonedSource.buffer!
        _ = abandonedBuffer.append([Float](repeating: 0.25, count: 8_000), sampleRate: 16_000, channels: 1)
        let beforeAbandon = fake.count()
        abandonedDriver.cancel(id: abandonedID)
        abandonedDriver.cancel(id: abandonedID)
        check(abandonedEnds == 1 && !abandonedLease.held && abandonedSource.buffer == nil &&
              abandonedBuffer.append([1], sampleRate: 16_000, channels: 1) == .closed,
              "cancel during capture closes audio and ends exactly once")
        do { _ = try await flow.transcribe(recording: abandonedToken, samples: [Int16](repeating: 1, count: 8_000)); fatalError("abandoned token reused") }
        catch ConfiguredProviderSpeech.Failure.invalidAttempt { count += 1 }
        check(fake.count() == beforeAbandon, "abandoned recording cannot dispatch")
        let oldToken = try flow.beginRecording(audioChoice)
        let oldSource = FixturePCMSource(), oldLease = FixtureLease()
        let oldDriver = ProviderPCMVoiceDriver(source: oldSource, coordinator: oldLease,
            mayFinish: { true }, onEnd: { _ in flow.discardUnsentRecording(oldToken) },
            transcribe: { _, samples in try await flow.transcribe(recording: oldToken, samples: samples) })
        let oldCaptureID = UUID()
        oldDriver.start(id: oldCaptureID, mayContinue: { true }, emit: { _, _ in })
        let newToken = try flow.beginRecording(audioChoice)
        oldDriver.cancel(id: oldCaptureID)
        check(!oldLease.held && oldSource.buffer == nil, "old capture releases resources")
        fake.enqueue(200, "{\"text\":\"new recording\"}")
        let recoveredText = try await flow.transcribe(recording: newToken, samples: [Int16](repeating: 1, count: 8_000))
        check(recoveredText == "new recording", "stale cancellation preserves newer recording and provider selection")

        let gate = FakeTransport()
        let guarded = ConfiguredProviderSpeech(repository: repository, transport: gate)
        let otherWindowRepository = ModelSettingsRepository(defaults: defaults, credentials: credentials)
        let beforeChange = try guarded.beginRecording(audioChoice)
        gate.blockBeforeDispatch = true
        gate.enqueue(200, "{\"text\":\"should not send\"}")
        let staged = Task { try await guarded.transcribe(recording: beforeChange, samples: [Int16](repeating: 7, count: 8_000)) }
        await waitBeforeDispatch(gate)
        let priorCount = gate.count()
        _ = try otherWindowRepository.save(baseURL: "https://new.invalid/v1", model: "new-model", newKey: "new-fixture")
        gate.releaseBeforeDispatch()
        do { _ = try await staged.value; fatalError("changed destination dispatched") }
        catch ConfiguredProviderSpeech.Failure.stale { count += 1 }
        check(gate.count() == priorCount, "no dispatch after another window replaces the provider")
        gate.replies.removeAll()
        do { _ = try guarded.beginRecording(audioChoice); fatalError("removed provider bound") }
        catch ConfiguredProviderSpeech.Failure.unavailable { count += 1 }
        // The address came back, as a new provider: the old choice does not follow it.
        _ = try repository.save(baseURL: url, model: "chat-model", newKey: "fresh-fixture")
        let returned = try mainProvider(repository)
        check(returned != providerID, "a provider at the same address again is another provider")
        do { _ = try guarded.beginRecording(audioChoice); fatalError("old choice followed the address") }
        catch ConfiguredProviderSpeech.Failure.unavailable { count += 1 }
        let freshChoice = try choice("speech-model", .audioTranscriptions, provider: returned)
        let canceledID = try guarded.beginRecording(freshChoice)
        gate.blockBeforeDispatch = true
        gate.enqueue(200, "{\"text\":\"should not send\"}")
        let stagedCancel = Task { try await guarded.transcribe(recording: canceledID, samples: [Int16](repeating: 7, count: 8_000)) }
        await waitBeforeDispatch(gate)
        let beforeCancel = gate.count()
        guarded.invalidate()
        gate.releaseBeforeDispatch()
        do { _ = try await stagedCancel.value; fatalError("cancelled request dispatched") }
        catch is CancellationError { count += 1 }
        check(gate.count() == beforeCancel, "explicit invalidation before dispatch sends nothing")
        gate.replies.removeAll()
        let taskCanceledID = try guarded.beginRecording(freshChoice)
        gate.blockBeforeDispatch = true
        gate.enqueue(200, "{\"text\":\"should not send\"}")
        let taskCanceled = Task { try await guarded.transcribe(recording: taskCanceledID, samples: [Int16](repeating: 7, count: 8_000)) }
        await waitBeforeDispatch(gate)
        let beforeTaskCancel = gate.count()
        taskCanceled.cancel()
        gate.releaseBeforeDispatch()
        do { _ = try await taskCanceled.value; fatalError("cancelled task dispatched") }
        catch is CancellationError { count += 1 }
        check(gate.count() == beforeTaskCancel, "task cancellation before dispatch sends nothing")
        gate.replies.removeAll()
        let sentID = try guarded.beginRecording(freshChoice)
        gate.enqueue(200, "{\"text\":\"late\"}", delayed: true)
        let alreadySent = Task { try await guarded.transcribe(recording: sentID, samples: [Int16](repeating: 7, count: 8_000)) }
        await waitForRequest(gate)
        let dispatchedCount = gate.count()
        _ = try repository.save(baseURL: url, model: "chat-model", newKey: "later-fixture")
        gate.release()
        do { _ = try await alreadySent.value; fatalError("stale result accepted") }
        catch ConfiguredProviderSpeech.Failure.stale { count += 1 }
        check(gate.count() == dispatchedCount && dispatchedCount == beforeTaskCancel + 1,
              "request dispatched before a key change cannot be recalled, but its result is dropped")
        gate.blockBeforeDispatch = true
        gate.enqueue(200, "{\"text\":\"should not send\"}")
        let stagedProbe = Task { try await guarded.probe(providerID: returned, model: "another-model") }
        await waitBeforeDispatch(gate)
        let beforeProbeChange = gate.count()
        _ = try repository.save(baseURL: url, model: "chat-model", newKey: "probe-window-fixture")
        gate.releaseBeforeDispatch()
        do { _ = try await stagedProbe.value; fatalError("stale probe dispatched") }
        catch ConfiguredProviderSpeech.Failure.stale { count += 1 }
        check(gate.count() == beforeProbeChange, "stale probe never dispatches or falls back")
        gate.replies.removeAll()
        let removalID = try guarded.beginRecording(freshChoice)
        gate.blockBeforeDispatch = true
        gate.enqueue(200, "{\"text\":\"should not send\"}")
        let removing = Task { try await guarded.transcribe(recording: removalID, samples: [Int16](repeating: 7, count: 8_000)) }
        await waitBeforeDispatch(gate)
        let beforeRemoval = gate.count()
        credentials.failAfterRemoval = true
        do { try repository.remove(); fatalError("fixture removal should fail") }
        catch Credentials.FixtureFailure.partialRemoval { count += 1 }
        credentials.failAfterRemoval = false
        gate.releaseBeforeDispatch()
        do { _ = try await removing.value; fatalError("partially removed credential dispatched") }
        catch ConfiguredProviderSpeech.Failure.stale { count += 1 }
        check(gate.count() == beforeRemoval, "partial credential removal invalidates before dispatch")

        // Deterministically attempt a write on another thread while the
        // synchronous dispatch operation still holds the repository lock.
        let lockSuite = "speech-dispatch-lock-" + UUID().uuidString
        let lockDefaults = UserDefaults(suiteName: lockSuite)!
        defer { lockDefaults.removePersistentDomain(forName: lockSuite) }
        let lockRepository = ModelSettingsRepository(defaults: lockDefaults, credentials: Credentials())
        _ = try lockRepository.save(baseURL: url, model: "first", newKey: "fixture")
        let box = RepositoryBox(lockRepository)
        let signals = DispatchSignals()
        let boundary = SpeechDispatchPermit { dispatch in try ModelSettingsRepository.withSpeechDispatchLock { try dispatch() } }
        try boundary.dispatch {
            DispatchQueue.global().async {
                signals.started.signal()
                _ = try? box.repository.save(baseURL: url, model: "second", newKey: "")
                signals.done.signal()
            }
            check(signals.started.wait(timeout: .now() + 5) == .success, "writer attempted mutation")
            check(signals.done.wait(timeout: .now() + .milliseconds(50)) == .timedOut, "settings write cannot interleave with dispatch")
        }
        check(signals.waitForDone(), "settings write completes after dispatch boundary")
        check(try lockRepository.load()?.model == "second", "concurrent settings change committed")
        let cancelSignals = DispatchSignals()
        let cancelBoundary = SpeechDispatchPermit { dispatch in try dispatch() }
        let cancellationGate = cancelBoundary.cancellation
        try cancelBoundary.dispatch {
            DispatchQueue.global().async {
                cancelSignals.started.signal()
                cancellationGate.cancel()
                cancelSignals.done.signal()
            }
            check(cancelSignals.started.wait(timeout: .now() + 5) == .success, "concurrent cancellation attempted")
            check(cancelSignals.done.wait(timeout: .now() + .milliseconds(50)) == .timedOut,
                  "cancellation cannot split the synchronous dispatch operation")
        }
        check(cancelSignals.waitForDone(), "cancellation completes after dispatch operation")
        let coordinatedChoiceStore = SpeechChoiceStore(defaults: lockDefaults, key: "choice-lock-test")
        try coordinatedChoiceStore.save(.system)
        let choiceSnapshot = try coordinatedChoiceStore.snapshot()
        let choiceBox = ChoiceBox(coordinatedChoiceStore), choiceSignals = DispatchSignals()
        try coordinatedChoiceStore.withUnchanged(choiceSnapshot) {
            DispatchQueue.global().async {
                choiceSignals.started.signal()
                try? choiceBox.store.save(.off)
                choiceSignals.done.signal()
            }
            check(choiceSignals.started.wait(timeout: .now() + 5) == .success, "choice writer attempted mutation")
            check(choiceSignals.done.wait(timeout: .now() + .milliseconds(50)) == .timedOut,
                  "choice mutation cannot split dispatch boundary")
        }
        check(choiceSignals.waitForDone(), "choice write completes after dispatch boundary")
        do { try coordinatedChoiceStore.withUnchanged(choiceSnapshot) {}; fatalError("stale choice accepted") }
        catch SpeechProviderError.invalidConfiguration { count += 1 }

        // Route actual configured provider and PCM driver through synthetic
        // source/transport; no microphone or network service is contacted.
        let routeSuite = "candidate-speech-router-" + UUID().uuidString
        let routeDefaults = UserDefaults(suiteName: routeSuite)!
        defer { routeDefaults.removePersistentDomain(forName: routeSuite) }
        let routeRepo = ModelSettingsRepository(defaults: routeDefaults, credentials: Credentials())
        _ = try routeRepo.save(baseURL: url, model: "chat", newKey: "fixture")
        let routeProvider = try mainProvider(routeRepo)
        let routeTransport = FakeTransport(), routeSource = FixturePCMSource(), routeLease = FixtureLease()
        let routeFlow = ConfiguredProviderSpeech(repository: routeRepo, transport: routeTransport)
        let routeSystem = FixtureSystemVoice()
        let routeStore = SpeechChoiceStore(defaults: routeDefaults, key: "test.speech.choice")
        func makeRouter(_ flow: ConfiguredProviderSpeech, _ store: SpeechChoiceStore, providerSpeech: Bool = true,
                        system: FixtureSystemVoice? = nil) -> CandidateSpeechRouter {
            let system = system ?? routeSystem
            return CandidateSpeechRouter(flow: flow, store: store, providerSpeech: providerSpeech, systemFactory: { system },
                providerFactory: { mayFinish, onEnd, transcribe in
                    ProviderPCMVoiceDriver(source: routeSource, coordinator: routeLease, mayFinish: mayFinish,
                                           onEnd: onEnd, transcribe: transcribe)
                })
        }
        let router = makeRouter(routeFlow, routeStore)
        var routeEvents: [(UUID, VoiceInputEvent)] = []
        func startRoute() -> UUID {
            let id = UUID()
            router.start(id: id, mayContinue: { true }, emit: { routeEvents.append(($0, $1)) })
            return id
        }
        let systemID = startRoute()
        check(routeSystem.starts == 1 && routeSource.permissionRequests == 0, "default choice routes to system speech")
        try router.selectOff()
        let savedOffChoice = try routeStore.load()
        check(routeSystem.cancellations == 1 && savedOffChoice == .off,
              "switching off cancels active system driver and persists choice")
        let offID = startRoute()
        check(routeEvents.last?.0 == offID && routeEvents.last?.1 == .failed(.unavailable) &&
              routeSource.permissionRequests == 0, "off requests no provider permission")
        router.cancel(id: systemID)
        routeTransport.enqueue(200, "{\"text\":\"\"}")
        try await router.selectProvider(providerID: routeProvider, model: "actual-speech-model")
        let actual = try choice("actual-speech-model", .audioTranscriptions, provider: routeProvider)
        check(router.choice == .provider(actual), "successful user probe selects exact provider, model and method")
        let storedChoice = try routeStore.load()
        check(storedChoice == .provider(actual), "successful provider choice persists provider, model and method")
        let choiceData = routeDefaults.data(forKey: "test.speech.choice")!
        check(choiceData.range(of: Data("fixture".utf8)) == nil && choiceData.range(of: Data("speech.invalid".utf8)) == nil,
              "stored choice contains neither credential nor destination")
        // A restart: a new flow and router read the saved choice and record at once.
        let restoredFlow = ConfiguredProviderSpeech(repository: routeRepo, transport: routeTransport)
        let restored = makeRouter(restoredFlow, routeStore)
        check(restored.choice == router.choice, "the provider choice survives a restart")
        let restoredID = UUID()
        var restoredEvent: VoiceInputEvent?
        restored.start(id: restoredID, mayContinue: { true }, emit: { _, event in restoredEvent = event })
        _ = routeSource.buffer!.append([Float](repeating: 0.25, count: 8_000), sampleRate: 16_000, channels: 1)
        routeTransport.enqueue(200, "{\"text\":\"after restart\"}")
        restored.finish(id: restoredID)
        for _ in 0..<10_000 where restoredEvent == nil { await Task.yield() }
        check(restoredEvent == .final("after restart") && routeTransport.count() == 2 && !routeLease.held,
              "after a restart the choice records without another trial")
        let probeRequest = routeTransport.request(0)
        check(probeRequest.url?.absoluteString == "https://speech.invalid/v1/audio/transcriptions" &&
              probeRequest.httpBody?.range(of: Data("actual-speech-model".utf8)) != nil,
              "probe dispatch contains selected model and destination")
        let routedRecording = startRoute()
        check(routeSource.buffer != nil && routeLease.held, "provider selection starts PCM with shared lease")
        _ = routeSource.buffer!.append([Float](repeating: 0.25, count: 8_000), sampleRate: 16_000, channels: 1)
        routeTransport.enqueue(200, "{\"text\":\"actual transcript\"}")
        router.finish(id: routedRecording)
        for _ in 0..<10_000 where routeEvents.last?.0 != routedRecording { await Task.yield() }
        check(routeEvents.last?.0 == routedRecording && routeEvents.last?.1 == .final("actual transcript") &&
              routeTransport.count() == 3 && !routeLease.held, "provider recording dispatches once and delivers transcript")
        routeTransport.enqueue(401)
        do {
            try await router.selectProvider(providerID: routeProvider, model: "failed-model")
            fatalError("failed probe selected")
        } catch SpeechProviderError.unauthorized { count += 1 }
        let afterFailedProbe = try routeStore.load()
        check(router.choice == .provider(actual) && afterFailedProbe == .provider(actual),
              "failed provider probe retains previous choice")
        let beforeCanceledSend = routeTransport.count()
        let canceledRoute = startRoute()
        _ = routeSource.buffer!.append([Float](repeating: 0.25, count: 8_000), sampleRate: 16_000, channels: 1)
        routeTransport.blockBeforeDispatch = true
        routeTransport.enqueue(200, "{\"text\":\"must not send\"}")
        router.finish(id: canceledRoute)
        await waitBeforeDispatch(routeTransport)
        try router.selectOff()
        routeTransport.releaseBeforeDispatch()
        for _ in 0..<1_000 { await Task.yield() }
        check(routeTransport.count() == beforeCanceledSend && !routeLease.held,
              "switching off before dispatch cancels and prevents audio submission")
        routeTransport.replies.removeAll()
        routeTransport.enqueue(200, "{\"text\":\"\"}")
        try await router.selectProvider(providerID: routeProvider, model: "actual-speech-model")
        let changedBeforeDispatch = startRoute()
        _ = routeSource.buffer!.append([Float](repeating: 0.25, count: 8_000), sampleRate: 16_000, channels: 1)
        routeTransport.blockBeforeDispatch = true
        routeTransport.enqueue(200, "{\"text\":\"must not send\"}")
        router.finish(id: changedBeforeDispatch)
        await waitBeforeDispatch(routeTransport)
        let beforeRouteEdit = routeTransport.count()
        _ = try routeRepo.save(baseURL: url, model: "edited-chat", newKey: "edited-fixture")
        routeTransport.releaseBeforeDispatch()
        for _ in 0..<1_000 where routeEvents.last?.0 != changedBeforeDispatch { await Task.yield() }
        check(routeEvents.last?.0 == changedBeforeDispatch && routeEvents.last?.1 == .cancelled &&
              routeTransport.count() == beforeRouteEdit && !routeLease.held,
              "a key change before routed dispatch prevents audio submission")
        routeTransport.replies.removeAll()
        routeTransport.enqueue(200, "{\"text\":\"\"}")
        try await router.selectProvider(providerID: routeProvider, model: "actual-speech-model")
        let savedProviderChoice = try routeStore.load()
        let choiceChangedCapture = startRoute()
        _ = routeSource.buffer!.append([Float](repeating: 0.25, count: 8_000), sampleRate: 16_000, channels: 1)
        routeTransport.blockBeforeDispatch = true
        routeTransport.enqueue(200, "{\"text\":\"must not send\"}")
        router.finish(id: choiceChangedCapture)
        await waitBeforeDispatch(routeTransport)
        let beforeChoiceABA = routeTransport.count()
        let otherWindowChoice = SpeechChoiceStore(defaults: routeDefaults, key: "test.speech.choice")
        try otherWindowChoice.save(.off)
        try otherWindowChoice.save(savedProviderChoice)
        routeTransport.releaseBeforeDispatch()
        for _ in 0..<10_000 where routeEvents.last?.0 != choiceChangedCapture { await Task.yield() }
        check(routeEvents.last?.0 == choiceChangedCapture && routeEvents.last?.1 == .cancelled &&
              routeTransport.count() == beforeChoiceABA,
              "other-window off then restore invalidates staged recording before dispatch")
        routeTransport.replies.removeAll()
        routeTransport.blockBeforeDispatch = true
        routeTransport.enqueue(200, "{\"text\":\"must not send\"}")
        let choiceChangedProbe = Task {
            try await router.selectProvider(providerID: routeProvider, model: "new-speech-model")
        }
        await waitBeforeDispatch(routeTransport)
        let beforeChoiceProbe = routeTransport.count()
        try otherWindowChoice.save(.off)
        routeTransport.releaseBeforeDispatch()
        do { try await choiceChangedProbe.value; fatalError("stale choice probe dispatched") }
        catch SpeechProviderError.invalidConfiguration { count += 1 }
        let otherWindowOff = try routeStore.load()
        check(routeTransport.count() == beforeChoiceProbe && otherWindowOff == .off,
              "other-window off invalidates staged probe before dispatch")
        routeTransport.replies.removeAll()
        routeTransport.enqueue(200, "{\"text\":\"\"}")
        try await router.selectProvider(providerID: routeProvider, model: "actual-speech-model")
        let beforeDelayedPermission = routeTransport.count()
        routeSource.delayPermission = true
        let deniedRoute = startRoute()
        routeSource.pendingPermission!(false)
        check(routeEvents.last?.0 == deniedRoute && routeEvents.last?.1 == .failed(.microphoneDenied) &&
              routeSource.buffer == nil && !routeLease.held, "denied microphone permission releases lease")
        let delayedRoute = startRoute()
        let delayedPermission = routeSource.pendingPermission!
        _ = try routeRepo.save(baseURL: url, model: "chat", newKey: "changed-key")
        delayedPermission(true)
        check(routeEvents.last?.0 == delayedRoute && routeEvents.last?.1 == .cancelled && routeSource.buffer == nil &&
              !routeLease.held && routeTransport.count() == beforeDelayedPermission,
              "a key change before permission cannot start recording or dispatch")
        routeSource.delayPermission = false
        // The provider removed (Android ProviderGone): the choice stays, it just cannot record.
        _ = try routeRepo.save(baseURL: "https://changed.invalid/v1", model: "chat", newKey: "changed")
        let afterRemoval = try routeRepo.document()
        check(afterRemoval?.provider(id: routeProvider) == nil, "the chosen provider is gone")
        let staleRoute = startRoute()
        check(routeEvents.last?.0 == staleRoute && routeEvents.last?.1 == .failed(.unavailable),
              "a provider that is gone does not fall back to system")
        try router.selectSystem()
        let savedSystemChoice = try routeStore.load()
        let replacementSystem = startRoute()
        check(routeSystem.starts == 2 && savedSystemChoice == .system,
              "system speech remains selectable and persists after provider invalidation")
        router.cancel(id: replacementSystem)
        let reused = UUID()
        router.start(id: reused, mayContinue: { true }, emit: { routeEvents.append(($0, $1)) })
        let oldCallback = routeSystem.callbacks.last!.1
        router.start(id: reused, mayContinue: { true }, emit: { routeEvents.append(($0, $1)) })
        let eventCount = routeEvents.count
        oldCallback(reused, .final("stale"))
        check(routeEvents.count == eventCount, "reused ID does not authorize callback from previous system driver")
        routeSystem.callbacks.last!.1(reused, .final("fresh"))
        check(routeEvents.last?.1 == .final("fresh"), "current system driver callback remains usable")
        let otherWindowSystem = UUID()
        router.start(id: otherWindowSystem, mayContinue: { true }, emit: { routeEvents.append(($0, $1)) })
        let systemResult = routeSystem.callbacks.last!.1
        try otherWindowChoice.save(.off)
        systemResult(otherWindowSystem, .final("must be discarded"))
        check(routeEvents.last?.0 == otherWindowSystem && routeEvents.last?.1 == .cancelled,
              "other-window off discards an active system result")
        let staleSystem = startRoute()
        check(routeEvents.last?.0 == staleSystem && routeEvents.last?.1 == .failed(.unavailable),
              "other-window off blocks a new system capture before notification")
        router.reloadChoice()
        check(router.choice == .off, "settings host reloads external off choice")
        try otherWindowChoice.save(.system)
        router.reloadChoice()
        let afterReload = startRoute()
        check(router.choice == .system && routeSystem.starts >= 3,
              "settings host reload restores system driver")
        router.cancel(id: afterReload)

        // Provider speech off for this edition (the App Store app until its
        // privacy policy is updated): a provider choice fails closed.
        let changedProvider = try mainProvider(routeRepo)
        let offSuite = "voice-provider-off-" + UUID().uuidString
        let offDefaults = UserDefaults(suiteName: offSuite)!
        defer { offDefaults.removePersistentDomain(forName: offSuite) }
        let offStore = SpeechChoiceStore(defaults: offDefaults, key: VoiceChoiceStore.key)
        let changedChoice = try choice("whisper-1", .audioTranscriptions, provider: changedProvider)
        try offStore.save(.provider(changedChoice))
        let offTransport = FakeTransport()
        let offRouter = makeRouter(ConfiguredProviderSpeech(repository: routeRepo, transport: offTransport), offStore,
                                   providerSpeech: false)
        var offEvent: VoiceInputEvent?
        offRouter.start(id: UUID(), mayContinue: { true }, emit: { _, event in offEvent = event })
        check(offRouter.choice == .unavailable && offEvent == .failed(.unavailable) && offTransport.count() == 0,
              "with provider speech off a stored provider choice never records")
        do { try await offRouter.selectProvider(providerID: changedProvider, model: "whisper-1"); fatalError("picked while off") }
        catch CandidateSpeechRouter.SelectionError.unavailable { count += 1 }
        check(offTransport.count() == 0, "no trial while provider speech is off")
        check(VoiceChoiceStore(defaults: offDefaults, providerSpeech: false).snapshot().choice == .unavailable &&
              VoiceChoiceStore(defaults: offDefaults, providerSpeech: false).snapshot().authorization == nil,
              "the settings and the composer see it as unavailable")
        let shown = VoiceChoiceStore(defaults: offDefaults, providerSpeech: true).snapshot()
        check(shown.choice == .provider(changedProvider, "whisper-1") && shown.authorization != nil,
              "with provider speech on the composer accepts the provider choice")
        try offStore.save(.provider(try SpeechProviderSelection(providerID: "configured-model", model: "m",
                                                                method: .audioTranscriptions)))
        check(VoiceChoiceStore(defaults: offDefaults, providerSpeech: true).snapshot().choice == .unavailable,
              "an older build's unbound provider choice stays unavailable")

        // Foundation's kinds: Gemini is tried with generateContent alone and its own key
        // header; Anthropic has no speech route at all.
        let kindsSuite = "speech-kinds-" + UUID().uuidString
        let kindsDefaults = UserDefaults(suiteName: kindsSuite)!
        defer { kindsDefaults.removePersistentDomain(forName: kindsSuite) }
        let kindsCredentials = Credentials()
        let geminiAccount = UUID(), anthropicAccount = UUID()
        kindsCredentials.values[geminiAccount.uuidString] = "gemini-fixture-key"
        kindsCredentials.values[anthropicAccount.uuidString] = "anthropic-fixture-key"
        let geminiProvider = ModelProvider(name: "Gemini", kind: .gemini,
            baseURL: URL(string: "https://generativelanguage.googleapis.com")!, credentialAccount: geminiAccount)
        let anthropicProvider = ModelProvider(name: "Anthropic", kind: .anthropic,
            baseURL: URL(string: "https://api.anthropic.com")!, credentialAccount: anthropicAccount)
        kindsDefaults.set(try ModelProvidersDocument(providers: [geminiProvider, anthropicProvider]).encoded(),
                          forKey: ModelSettingsRepository.providersKey)
        let kindsTransport = FakeTransport()
        let kindsFlow = ConfiguredProviderSpeech(repository: ModelSettingsRepository(defaults: kindsDefaults, credentials: kindsCredentials),
                                                 transport: kindsTransport)
        kindsTransport.enqueue(200, "{\"candidates\":[{\"content\":{\"parts\":[]}}]}")
        let geminiMethod = try await kindsFlow.probe(providerID: geminiProvider.id, model: "gemini-fixture")
        let geminiRequest = kindsTransport.request(0)
        check(geminiMethod == .geminiInline && kindsTransport.count() == 1 &&
              geminiRequest.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-fixture:generateContent" &&
              geminiRequest.value(forHTTPHeaderField: "x-goog-api-key") == "gemini-fixture-key",
              "a Gemini provider is tried with generateContent and its own key header")
        let geminiToken = try kindsFlow.beginRecording(
            try SpeechProviderSelection(providerID: geminiProvider.id.uuidString, model: "gemini-fixture", method: .geminiInline))
        kindsTransport.enqueue(200, "{\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"你好\"}]}}]}")
        let geminiText = try await kindsFlow.transcribe(recording: geminiToken, samples: [Int16](repeating: 1, count: 8_000))
        check(geminiText == "你好", "a Gemini recording is transcribed")
        do { _ = try kindsFlow.beginRecording(try choice("whisper-1", .audioTranscriptions, provider: geminiProvider.id)); fatalError("chat form for Gemini") }
        catch ConfiguredProviderSpeech.Failure.unavailable { count += 1 }
        do { _ = try await kindsFlow.probe(providerID: anthropicProvider.id, model: "claude-x"); fatalError("Anthropic tried") }
        catch ConfiguredProviderSpeech.Failure.unavailable { count += 1 }
        check(kindsTransport.count() == 2, "nothing is sent to Anthropic")

        let integratedSuite = "voice-routing-ui-" + UUID().uuidString
        let integratedDefaults = UserDefaults(suiteName: integratedSuite)!
        defer { integratedDefaults.removePersistentDomain(forName: integratedSuite) }
        let integratedPrefs = VoicePreferences(store: VoiceChoiceStore(defaults: integratedDefaults, providerSpeech: true))
        let integratedSystem = FixtureSystemVoice()
        let integratedRouter = makeRouter(routeFlow, SpeechChoiceStore(defaults: integratedDefaults), system: integratedSystem)
        let integratedController = ChatVoiceController(driver: integratedRouter, now: { 10 }, conversation: { "fixture" },
            readDraft: { "" }, writeDraft: { _ in }, voiceAuthorization: { integratedPrefs.authorization })
        let integratedBinding = ChatVoicePreferenceBinding(preferences: integratedPrefs, controller: integratedController,
                                                           onChange: { integratedRouter.reloadChoice() })
        _ = integratedBinding
        integratedController.begin(gestureStartedAt: 9)
        check(integratedSystem.starts == 1, "settings-to-chat host starts the system router")
        let integratedOtherWindow = VoiceChoiceStore(defaults: UserDefaults(suiteName: integratedSuite)!, providerSpeech: true)
        integratedOtherWindow.select(.off)
        check(integratedSystem.cancellations == 1 && integratedController.state == .idle && integratedRouter.choice == .off,
              "other-window settings synchronously cancel the actual routed chat host")
        integratedOtherWindow.select(.system)
        integratedController.begin(gestureStartedAt: 9)
        check(integratedSystem.starts == 2 && integratedRouter.choice == .system,
              "routed chat host starts system again after explicit re-enable")
        integratedController.cancel()
        let reentrantSystem = FixtureSystemVoice()
        var reentrantRouter: CandidateSpeechRouter!
        reentrantRouter = CandidateSpeechRouter(flow: routeFlow,
            store: SpeechChoiceStore(defaults: routeDefaults, key: "test.speech.reentrant"), providerSpeech: true, systemFactory: {
            try? reentrantRouter.selectOff()
            return reentrantSystem
        }, providerFactory: { mayFinish, onEnd, transcribe in
            ProviderPCMVoiceDriver(source: routeSource, coordinator: routeLease, mayFinish: mayFinish,
                                   onEnd: onEnd, transcribe: transcribe)
        })
        reentrantRouter.start(id: UUID(), mayContinue: { true }, emit: { _, _ in })
        check(reentrantRouter.choice == .off && reentrantSystem.starts == 0,
              "reentrant selection during driver creation cannot start the old driver")
        routeTransport.enqueue(200, "{\"text\":\"late probe\"}", delayed: true)
        let delayedProbe = Task {
            try await router.selectProvider(providerID: changedProvider, model: "late-model")
        }
        await waitForRequest(routeTransport)
        try router.selectOff()
        routeTransport.release()
        do { try await delayedProbe.value; fatalError("late probe replaced off choice") }
        catch is CancellationError { count += 1 }
        let postProbeChoice = try routeStore.load()
        check(router.choice == .off && postProbeChoice == .off,
              "late probe result cannot replace off selection")
        routeDefaults.set(Data("invalid".utf8), forKey: "test.speech.corrupt")
        let corruptStore = SpeechChoiceStore(defaults: routeDefaults, key: "test.speech.corrupt")
        let corruptRouter = makeRouter(routeFlow, corruptStore)
        var corruptEvent: VoiceInputEvent?
        corruptRouter.start(id: UUID(), mayContinue: { true }, emit: { _, event in corruptEvent = event })
        check(corruptRouter.choice == .unavailable && corruptEvent == .failed(.unavailable),
              "corrupt stored choice fails closed without system fallback")

        // The speech page's picker (Android pickSpeechModel): a trial, then the
        // choice; failures stay under the group and keep the old choice.
        let pickSuite = "speech-picker-" + UUID().uuidString
        let pickDefaults = UserDefaults(suiteName: pickSuite)!
        defer { pickDefaults.removePersistentDomain(forName: pickSuite) }
        let pickRepo = ModelSettingsRepository(defaults: pickDefaults, credentials: Credentials())
        _ = try pickRepo.save(baseURL: url, model: "chat", newKey: "pick-fixture")
        let pickProvider = try mainProvider(pickRepo)
        let pickTransport = FakeTransport(), pickClock = FakeClock()
        let pickStore = SpeechChoiceStore(defaults: pickDefaults, key: VoiceChoiceStore.key)
        var routersMade = 0
        let picker = SpeechProviderPicker(makeRouter: {
            routersMade += 1
            return CandidateSpeechRouter(flow: ConfiguredProviderSpeech(repository: pickRepo, transport: pickTransport,
                                                                        sleep: { try await pickClock.sleep($0) }),
                                         store: pickStore, providerSpeech: true,
                                         systemFactory: { FixtureSystemVoice() },
                                         providerFactory: { _, _, _ in FixtureSystemVoice() })
        })
        var notified = 0
        let changes = VoiceChoiceChanges.subject.sink { _ in notified += 1 }
        defer { changes.cancel() }
        func settle() async { for _ in 0..<10_000 where picker.testing != nil { await Task.yield() } }
        check(routersMade == 0 && pickTransport.count() == 0, "the page contacts nobody until a pick")
        for _ in 0..<4 { pickTransport.enqueue(404) }
        picker.pick(pickProvider, model: " broken-asr ")
        check(picker.testing == pickProvider, "a pick shows its provider as being tried")
        picker.pick(pickProvider, model: "whisper-1")
        await settle()
        check(picker.problems[pickProvider] == .failed(.notFound) && pickTransport.count() == 4 && routersMade == 1,
              "every form not found: the reason, under the group; a second pick while trying is ignored")
        let afterFailedPick = try pickStore.load()
        check(afterFailedPick == .automatic && notified == 0, "a failed pick keeps the old choice")
        pickTransport.enqueue(401)
        picker.pick(pickProvider, model: "whisper-1")
        await settle()
        check(picker.problems[pickProvider] == .failed(.authentication), "a key problem says so")
        pickTransport.enqueue(200, "{\"text\":\"\"}")
        picker.typed[pickProvider] = "whisper-1"
        picker.pick(pickProvider, model: "whisper-1")
        check(picker.problems[pickProvider] == nil, "a new pick clears the last reason")
        await settle()
        let picked = try choice("whisper-1", .audioTranscriptions, provider: pickProvider)
        let afterPick = try pickStore.load()
        check(afterPick == .provider(picked) && notified == 1 && picker.problems.isEmpty
              && picker.typed[pickProvider] == nil, "a trial that passes saves the choice and tells the settings")
        pickTransport.enqueue(200, "{\"text\":\"\"}", delayed: true)
        picker.pick(pickProvider, model: "whisper-2")
        await waitForRequest(pickTransport)
        for _ in 0..<10_000 where pickClock.sleeping == 0 { await Task.yield() }
        pickClock.advance()
        await settle()
        let afterTimeout = try pickStore.load()
        check(picker.problems[pickProvider] == .timedOut(model: "whisper-2") && afterTimeout == .provider(picked),
              "no answer in 20 seconds: said so, and the old choice stays")
        pickTransport.release()
        pickTransport.enqueue(200, "{\"text\":\"\"}", delayed: true)
        picker.pick(pickProvider, model: "whisper-3")
        await waitForRequest(pickTransport)
        picker.cancel()
        pickTransport.release()
        for _ in 0..<1_000 { await Task.yield() }
        let afterLeaving = try pickStore.load()
        check(picker.testing == nil && picker.problems.isEmpty && afterLeaving == .provider(picked),
              "leaving the page stops a trial, which changes nothing")
        picker.pick(pickProvider, model: "")
        check(picker.testing == nil && pickTransport.count() == 8, "a blank name is not tried")
        picker.opened()
        check(picker.problems.isEmpty, "opening the page forgets earlier trials")
        check(SpeechProviderPicker.problem(SpeechProviderError.provider(status: 503), model: "m") == .failed(.server) &&
              SpeechProviderPicker.problem(SpeechProviderError.provider(status: 402), model: "m") == .failed(.rejected) &&
              SpeechProviderPicker.problem(SpeechProviderError.rateLimited, model: "m") == .failed(.rateLimited) &&
              SpeechProviderPicker.problem(SpeechProviderError.invalidResponse, model: "m") == .failed(.response) &&
              SpeechProviderPicker.problem(ModelSettingsError.missingKey, model: "m") == .failed(.credentials) &&
              SpeechProviderPicker.problem(ConfiguredProviderSpeech.Failure.stale, model: "m") == nil &&
              SpeechProviderPicker.problem(CancellationError(), model: "m") == nil,
              "Android's reasons, without the provider's own words")
        // Play speechFailure: a trial that failed at the network proxy says the proxy's sentence (proxyReason).
        check(SpeechProviderPicker.problem(SpeechProviderError.proxy(.unreachable), model: "m") == .failed(.proxy(.unreachable)) &&
              SpeechProviderPicker.problem(SpeechProviderError.proxy(.authFailed), model: "m") == .failed(.proxy(.authFailed)),
              "a proxy failure is the proxy's")

        // Exercise the real URLSession task/resume boundary using an
        // intercepting protocol for every URL; no DNS or external network.
        let urlConfiguration = URLSessionConfiguration.ephemeral
        urlConfiguration.protocolClasses = [LocalSpeechURLProtocol.self]
        urlConfiguration.urlCache = nil
        urlConfiguration.httpCookieStorage = nil
        urlConfiguration.urlCredentialStorage = nil
        let isolatedSession = URLSession(configuration: urlConfiguration)
        defer { isolatedSession.invalidateAndCancel() }
        let sessionFlow = ConfiguredProviderSpeech(repository: routeRepo,
            transport: URLSessionSpeechTransport(session: isolatedSession))
        let sessionSource = FixturePCMSource(), sessionLease = FixtureLease()
        let sessionRouter = CandidateSpeechRouter(flow: sessionFlow,
            store: SpeechChoiceStore(defaults: routeDefaults, key: "test.speech.session"), providerSpeech: true,
            systemFactory: { FixtureSystemVoice() },
            providerFactory: { mayFinish, onEnd, transcribe in
                ProviderPCMVoiceDriver(source: sessionSource, coordinator: sessionLease, mayFinish: mayFinish,
                                       onEnd: onEnd, transcribe: transcribe)
            })
        let interceptedBefore = LocalSpeechURLProtocol.recorder.snapshot().count
        try await sessionRouter.selectProvider(providerID: changedProvider, model: "selected-session-model")
        let sessionID = UUID()
        var sessionEvent: VoiceInputEvent?
        sessionRouter.start(id: sessionID, mayContinue: { true }, emit: { _, event in sessionEvent = event })
        _ = sessionSource.buffer!.append([Float](repeating: 0.125, count: 8_000), sampleRate: 16_000, channels: 1)
        sessionRouter.finish(id: sessionID)
        for _ in 0..<200 where sessionEvent == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        let intercepted = LocalSpeechURLProtocol.recorder.snapshot()
        check(sessionEvent == .final("local transcript") && intercepted.count == interceptedBefore + 2,
              "real URLSession task dispatches probe and synthetic recording through local interceptor")
        let sentRequest = intercepted.last!
        check(sentRequest.url?.absoluteString == "https://changed.invalid/v1/audio/transcriptions" &&
              sentRequest.httpBody?.range(of: Data("selected-session-model".utf8)) != nil &&
              sentRequest.httpBody?.range(of: Data("RIFF".utf8)) != nil &&
              sentRequest.value(forHTTPHeaderField: "Authorization") == "Bearer changed" &&
              !sentRequest.httpShouldHandleCookies && !sessionLease.held,
              "actual dispatch uses selected destination/model, WAV and credential with cookies disabled")
        print("PASS configured provider flow: \(count) checks; isolated defaults, fixture credentials and fake transport")
    }
}
