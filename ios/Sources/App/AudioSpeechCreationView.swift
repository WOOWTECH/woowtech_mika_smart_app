#if os(iOS)
import AssistantDocuments
import AVFoundation
import SwiftUI

/// Local speech rendering is separate from speech recognition and needs no microphone.
@MainActor
private final class AudioSpeechCreation: ObservableObject {
    @Published var text = ""
    @Published var language = "zh-TW"
    @Published private(set) var working = false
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
        stop()
        if let result { Self.files.retire(result); self.result = nil }
    }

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
                    ProgressView(localizer.text(.audioSpeechGenerating))
                    Button(localizer.text(.audioSpeechCancel)) { speech.stop() }
                } else {
                    Button(localizer.text(.audioSpeechGenerate)) { speech.render() }
                        .disabled(speech.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || speech.text.count > 300)
                }
                if let error = speech.error { Text(verbatim: localizer.text(error)).foregroundStyle(.red) }
            }
            if speech.result != nil {
                Section {
                    Button(localizer.text(.audioSpeechPlay)) { speech.play() }
                    Button(localizer.text(.audioSpeechStop)) { speech.stop() }
                    Button {
                        if let url = speech.beginShare() { share = SpeechShareTarget(url: url) }
                    } label: { Label(localizer.text(.audioSpeechShare), systemImage: "square.and.arrow.up") }
                    Text(verbatim: localizer.text(.audioSpeechTemporary))
                        .font(.footnote)
                }
            }
        }
        .navigationTitle(localizer.text(.audioSpeechTitle))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $share, onDismiss: { speech.endShare() }) { target in
            DocumentSharePicker(url: target.url) { _, _ in share = nil }
        }
        .onAppear { speech.cleanExpired() }
        .onDisappear { speech.close() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { speech.stop() } }
    }
}
#endif
