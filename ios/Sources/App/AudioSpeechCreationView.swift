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
    @Published private(set) var error: String?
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
            error = "請輸入 1–300 個字。 / Enter 1–300 characters."
            return
        }
        guard let voice = AVSpeechSynthesisVoice(language: language) else {
            error = "此裝置沒有可用的所選中文語音。 / The selected Chinese voice is unavailable."
            return
        }
        player?.stop()
        result = nil
        error = nil
        working = true
        let id = UUID(); operation = id
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("speech-\(id.uuidString).caf")
        let sink = AudioSpeechFileWriter(url: url) { [weak self] outcome in
            DispatchQueue.main.async {
                if let self { self.finished(outcome, id: id) }
                else if case .success(let url) = outcome { try? FileManager.default.removeItem(at: url) }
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
            self.stop(message: "語音產生逾時，請縮短文字再試。 / Speech generation timed out; try shorter text.")
        }
    }

    private func finished(_ outcome: Result<URL, Error>, id: UUID) {
        guard operation == id, working else {
            if case .success(let url) = outcome { try? FileManager.default.removeItem(at: url) }
            return
        }
        timeout?.cancel(); timeout = nil
        writer = nil; working = false
        switch outcome {
        case .success(let url): result = url
        case .failure:
            synthesizer?.stopSpeaking(at: .immediate)
            error = "無法產生語音，請縮短文字或換個語音再試。 / Could not generate speech; try shorter text or another voice."
        }
        synthesizer = nil
    }

    func stop(message: String? = nil) {
        operation = UUID()
        timeout?.cancel(); timeout = nil
        synthesizer?.stopSpeaking(at: .immediate)
        writer?.cancel(); writer = nil; synthesizer = nil
        player?.stop(); player = nil
        working = false
        error = message
    }

    func play() {
        guard let result else { return }
        do {
            player = try AVAudioPlayer(contentsOf: result)
            guard player?.play() == true else { throw CocoaError(.fileReadUnknown) }
        } catch {
            self.error = "無法播放此檔案。 / Could not play the file."
        }
    }
}

struct AudioSpeechCreationView: View {
    @StateObject private var speech = AudioSpeechCreation()
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        Form {
            Section {
                Text("使用裝置的中文系統語音產生朗讀檔案；這不是歌唱。音色依裝置提供。 / Create spoken audio using an available Chinese system voice, not singing.")
                    .font(.footnote)
                Picker("語音 / Voice", selection: $speech.language) {
                    Text("中文（台灣）").tag("zh-TW")
                    Text("中文（中國大陸）").tag("zh-CN")
                    Text("粵語（香港）").tag("zh-HK")
                }.disabled(speech.working)
                TextEditor(text: $speech.text)
                    .frame(minHeight: 130)
                    .accessibilityLabel("朗讀文字 / Text to speak")
                    .disabled(speech.working)
                Text("\(speech.text.count) / 300")
                    .font(.caption).foregroundStyle(speech.text.count > 300 ? .red : .secondary)
                if speech.working {
                    ProgressView("正在產生語音… / Generating speech…")
                    Button("取消 / Cancel") { speech.stop() }
                } else {
                    Button("產生朗讀 / Generate speech") { speech.render() }
                        .disabled(speech.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || speech.text.count > 300)
                }
                if let error = speech.error { Text(error).foregroundStyle(.red) }
            }
            if let url = speech.result {
                Section {
                    Button("播放 / Play") { speech.play() }
                    Button("停止播放 / Stop playback") { speech.stop() }
                    ShareLink(item: url) { Label("儲存或分享 / Save or share", systemImage: "square.and.arrow.up") }
                    Text("CAF 音訊為暫存檔；請使用分享選單儲存。 / This CAF file is temporary; save it using the share menu.")
                        .font(.footnote)
                }
            }
        }
        .navigationTitle("中文朗讀 / Chinese speech")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { speech.stop() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { speech.stop() } }
    }
}
#endif
