#if os(iOS)
import AssistantDocuments
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Local speech rendering is separate from speech recognition and needs no microphone.
@MainActor
private final class AudioSpeechCreation: ObservableObject {
    @Published var text = ""
    @Published var language = "zh-TW"
    @Published private(set) var working = false
    @Published private(set) var mixing = false
    @Published private(set) var cancellingMix = false
    @Published private(set) var result: URL?
    @Published private(set) var error: AppText?
    private static let files = AudioSpeechTemporaryFiles(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent("AudioSpeech", isDirectory: true),
        legacyDirectory: FileManager.default.temporaryDirectory)
    private var pendingURL: URL?
    private var shareURL: URL?
    private var synthesizer: AVSpeechSynthesizer?
    private var writer: AudioSpeechFileWriter?
    private var player: AVAudioPlayer?
    private var operation = UUID()
    private var timeout: Task<Void, Never>?
    private var mixTask: Task<Void, Never>?
    private var closeAfterMix = false
    static let limit = 300

    func render() {
        guard !working else { return }
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, content.count <= Self.limit, content.utf8.count <= 4_000 else {
            error = .audioSpeechInvalidText
            return
        }
        guard let voice = AVSpeechSynthesisVoice(language: language) else {
            error = .audioSpeechVoiceUnavailable
            return
        }
        player?.stop()
        if let old = result {
            result = nil
            guard Self.files.retire(old) else { error = .audioSpeechCleanupFailed; return }
        }
        let url: URL
        do { url = try Self.files.reserve() }
        catch { self.error = .audioSpeechStorageUnavailable; return }
        error = nil
        working = true
        let id = UUID(); operation = id
        pendingURL = url
        let sink = AudioSpeechFileWriter(url: url) { [weak self] outcome in
            DispatchQueue.main.async {
                if let self { self.finished(outcome, id: id) }
                else { Self.files.retire(url) }
            }
        }
        writer = sink
        let synth = AVSpeechSynthesizer()
        synthesizer = synth
        let utterance = AVSpeechUtterance(string: content)
        utterance.voice = voice
        synth.write(utterance) { buffer in sink.append(buffer) }
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            guard !Task.isCancelled, let self, self.operation == id, self.working else { return }
            self.stop(message: .audioSpeechTimedOut)
        }
    }

    private func finished(_ outcome: Result<URL, Error>, id: UUID) {
        guard operation == id, working else {
            if case .success(let url) = outcome { Self.files.retire(url) }
            return
        }
        timeout?.cancel(); timeout = nil
        let urlForFailure = pendingURL
        writer = nil; pendingURL = nil; working = false
        switch outcome {
        case .success(let url): result = url
        case .failure:
            synthesizer?.stopSpeaking(at: .immediate)
            if let urlForFailure { Self.files.retire(urlForFailure) }
            error = .audioSpeechFailed
        }
        synthesizer = nil
    }

    func stop(message: AppText? = nil) {
        operation = UUID()
        if let mixTask {
            mixTask.cancel()
            cancellingMix = true
            player?.stop(); player = nil
            error = message
            return
        }
        timeout?.cancel(); timeout = nil
        synthesizer?.stopSpeaking(at: .immediate)
        writer?.cancel(); writer = nil; synthesizer = nil
        if let pendingURL { Self.files.retire(pendingURL); self.pendingURL = nil }
        player?.stop(); player = nil
        working = false
        error = message
    }

    func cleanExpired() { Self.files.clean() }

    func close() {
        if mixTask != nil { closeAfterMix = true; stop(); return }
        stop()
        if let result { Self.files.retire(result); self.result = nil }
    }

    /// The selected source is read in chunks; do not retire a TTS source until
    /// the worker has stopped using it, including after cancellation.
    func mix(source: URL, fromFiles: Bool = false) {
        guard !working else { return }
        player?.stop(); player = nil
        let output: URL
        do { output = try Self.files.reserve() }
        catch { self.error = .audioSpeechStorageUnavailable; return }
        let id = UUID(); operation = id
        working = true; mixing = true; cancellingMix = false; error = nil
        mixTask = Task.detached(priority: .userInitiated) { [self] in
            let coordinator = fromFiles ? NSFileCoordinator(filePresenter: nil) : nil
            let outcome: Result<URL, Error> = await withTaskCancellationHandler {
                do {
                    try AudioSpeechMixer.mix(source: source, destination: output, coordinator: coordinator,
                                             requireSecurityScope: fromFiles)
                    try Task.checkCancellation()
                    return .success(output)
                } catch { return .failure(error) }
            } onCancel: {
                // cancel() is explicitly thread-safe and unblocks a pending coordination.
                coordinator?.cancel()
            }
            await MainActor.run { self.finishMix(outcome, id: id, output: output) }
        }
    }

    private func finishMix(_ outcome: Result<URL, Error>, id: UUID, output: URL) {
        mixTask = nil; working = false; mixing = false; cancellingMix = false
        if operation != id {
            Self.files.retire(output)
            if !closeAfterMix { error = .audioMixCancelled }
        } else {
            switch outcome {
            case .success:
                if let old = result {
                    result = nil
                    guard Self.files.retire(old) else {
                        Self.files.retire(output)
                        error = .audioSpeechCleanupFailed
                        return
                    }
                }
                result = output
            case .failure:
                Self.files.retire(output)
                error = .audioMixFailed
            }
        }
        if closeAfterMix {
            if let result { Self.files.retire(result); self.result = nil }
            closeAfterMix = false
        }
    }

    func mixCurrent() {
        guard let result else { return }
        mix(source: result)
    }

    func importFailed() { error = .audioMixImportFailed }

    func beginShare() -> URL? {
        guard let result, shareURL == nil else { return nil }
        Self.files.beginShare(result)
        shareURL = result
        return result
    }

    func endShare() {
        guard let shareURL else { return }
        Self.files.endShare(shareURL)
        self.shareURL = nil
    }

    func play() {
        guard let result else { return }
        do {
            player = try AVAudioPlayer(contentsOf: result)
            guard player?.play() == true else { throw CocoaError(.fileReadUnknown) }
        } catch {
            self.error = .audioSpeechPlaybackFailed
        }
    }
}

struct AudioSpeechCreationView: View {
    @StateObject private var speech = AudioSpeechCreation()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appLocalizer) private var localizer
    @State private var share: SpeechShareTarget?
    @State private var importingAudio = false
    private struct SpeechShareTarget: Identifiable {
        let url: URL
        var id: URL { url }
    }
    var body: some View {
        Form {
            Section {
                Text(verbatim: localizer.text(.audioSpeechHint))
                    .font(.footnote)
                Picker(localizer.text(.audioSpeechVoice), selection: $speech.language) {
                    Text(verbatim: localizer.text(.audioSpeechTaiwan)).tag("zh-TW")
                    Text(verbatim: localizer.text(.audioSpeechMainland)).tag("zh-CN")
                    Text(verbatim: localizer.text(.audioSpeechCantonese)).tag("zh-HK")
                }.disabled(speech.working)
                TextEditor(text: $speech.text)
                    .frame(minHeight: 130)
                    .accessibilityLabel(localizer.text(.audioSpeechText))
                    .disabled(speech.working)
                Text("\(speech.text.count) / 300")
                    .font(.caption).foregroundStyle(speech.text.count > 300 ? .red : .secondary)
                if speech.working {
                    ProgressView(localizer.text(speech.cancellingMix ? .audioMixCancelling :
                                                    (speech.mixing ? .audioMixWorking : .audioSpeechGenerating)))
                    Button(localizer.text(.audioSpeechCancel)) { speech.stop() }.disabled(speech.cancellingMix)
                } else {
                    Button(localizer.text(.audioSpeechGenerate)) { speech.render() }
                        .disabled(speech.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || speech.text.count > 300)
                }
                if let error = speech.error { Text(verbatim: localizer.text(error)).foregroundStyle(.red) }
            }
            Section {
                Text(verbatim: localizer.text(.audioMixHint)).font(.footnote)
                Button(localizer.text(.audioMixImport)) { importingAudio = true }
                    .disabled(speech.working)
                if speech.result != nil {
                    Button(localizer.text(.audioMixCurrent)) { speech.mixCurrent() }
                        .disabled(speech.working)
                }
            }
            if speech.result != nil {
                Section {
                    Button(localizer.text(.audioSpeechPlay)) { speech.play() }.disabled(speech.working)
                    Button(localizer.text(.audioSpeechStop)) { speech.stop() }.disabled(speech.working)
                    Button {
                        if let url = speech.beginShare() { share = SpeechShareTarget(url: url) }
                    } label: { Label(localizer.text(.audioSpeechShare), systemImage: "square.and.arrow.up") }
                    .disabled(speech.working)
                    Text(verbatim: localizer.text(.audioSpeechTemporary))
                        .font(.footnote)
                }
            }
        }
        .navigationTitle(localizer.text(.audioSpeechTitle))
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $importingAudio, allowedContentTypes: [.audio]) { selection in
            switch selection {
            case .success(let url): speech.mix(source: url, fromFiles: true)
            case .failure: speech.importFailed()
            }
        }
        .sheet(item: $share, onDismiss: { speech.endShare() }) { target in
            DocumentSharePicker(url: target.url) { _, _ in share = nil }
        }
        .onAppear { speech.cleanExpired() }
        .onDisappear { speech.close() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { speech.stop() } }
    }
}
#endif
