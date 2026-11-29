import AssistantModels
import Combine
import Foundation

@MainActor enum VoiceChoiceChanges {
    static let subject = PassthroughSubject<Void, Never>()
}

/// The choices that are actually available on iOS today. Unknown stored values
/// fail closed; they must never silently become a provider or Apple recognition.
enum VoiceChoice: Equatable {
    case automatic, system, off, unavailable
    /// A provider's speech model (b12): the provider's id and the model. Only
    /// while provider speech is on for this edition; otherwise unavailable.
    case provider(UUID, String)
    var allowsDeviceRecognition: Bool { self == .automatic || self == .system }
    /// What the composer records for: the device's recognizer or the provider route.
    var acceptsVoice: Bool {
        if case .provider = self { return true }
        return allowsDeviceRecognition
    }
}

struct VoiceChoiceStore {
    static let key = "speech.choice.v1"
    static let productionSuite = "io.woowtech.assistant.voice-choice.v1"
    private let defaults: UserDefaults
    private let providerSpeech: Bool
    init(defaults: UserDefaults, providerSpeech: Bool) { self.defaults = defaults; self.providerSpeech = providerSpeech }
    var routingDefaults: UserDefaults { defaults }

    struct Snapshot {
        let choice: VoiceChoice
        let revision: String
        var authorization: String? { choice.acceptsVoice ? revision : nil }
    }
    func snapshot() -> Snapshot {
        guard let value = try? SpeechChoiceStore(defaults: defaults, key: Self.key).snapshot() else {
            return Snapshot(choice: .unavailable, revision: "invalid")
        }
        let choice: VoiceChoice
        switch value.choice {
        case .automatic: choice = .automatic
        case .system: choice = .system
        case .off: choice = .off
        case .provider(let selection):
            if providerSpeech, let id = UUID(uuidString: selection.providerID) { choice = .provider(id, selection.model) }
            else { choice = .unavailable }
        }
        return Snapshot(choice: choice, revision: value.revision)
    }
    func load() -> VoiceChoice { snapshot().choice }
    @discardableResult @MainActor func select(_ choice: VoiceChoice) -> Bool {
        guard choice == .system || choice == .off else { return false }
        let saved: SpeechModelChoice = choice == .system ? .system : .off
        let success = (try? SpeechChoiceStore(defaults: defaults, key: Self.key).save(saved)) != nil
        // A failed write may have changed revision or data; notify even then.
        VoiceChoiceChanges.subject.send(())
        return success
    }

    static func suiteName(arguments: [String], debug: Bool) -> String? {
        guard debug else { return productionSuite }
        let modes = [("-UITestMode", "-UITestNamespace"), ("-LiveModelUITest", "-LiveModelUITestNamespace")]
        let hasTestArguments = arguments.contains { $0.hasPrefix("-UITest") || $0.hasPrefix("-Live") }
        guard hasTestArguments else { return productionSuite }
        let selected = modes.filter { arguments.contains($0.0) }
        guard selected.count == 1, let mode = selected.first,
              arguments.filter({ $0 == mode.0 }).count == 1,
              arguments.filter({ $0 == mode.1 }).count == 1,
              !modes.contains(where: { $0.1 != mode.1 && arguments.contains($0.1) }),
              let index = arguments.firstIndex(of: mode.1), arguments.indices.contains(index + 1),
              let namespace = UUID(uuidString: arguments[index + 1]) else { return nil }
        return productionSuite + ".test." + namespace.uuidString
    }
    static func application(arguments: [String] = ProcessInfo.processInfo.arguments) -> VoiceChoiceStore {
        #if DEBUG
        let debug = true
        #else
        let debug = false
        #endif
        guard let suite = suiteName(arguments: arguments, debug: debug),
              let defaults = UserDefaults(suiteName: suite) else {
            preconditionFailure("Voice preferences require an isolated test namespace")
        }
        #if DEBUG
        if arguments.contains("-UITestMode"), arguments.contains("-UITestResetStorage") {
            defaults.removePersistentDomain(forName: suite)
        }
        #endif
        return VoiceChoiceStore(defaults: defaults, providerSpeech: AppEditionFeatures.providerSpeech)
    }
}
