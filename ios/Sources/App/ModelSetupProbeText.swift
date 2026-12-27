import AssistantModels
import Foundation

/// What "測試並儲存" and the other test calls say, in the interface language
/// (Android ModelSetupViewModel probeModel's messages and probeNote). Only
/// the App's own words and an HTTP status: never what the provider said
/// (owner, 11/29).
extension AppLocalizer {
    /// Android probeModel's message: why one test call failed, naming the
    /// model. `example` is how this provider's model names look; `listMissing`:
    /// nothing was listed either, so the address may be wrong.
    func probeFailure(_ model: String, _ failure: ModelProbeFailure, example: AppText, listMissing: Bool = false) -> String {
        switch failure {
        case .notFound:
            return text(listMissing ? .modelProbeNotFoundNoList(model: model, example: text(example))
                        : .modelProbeNotFound(model: model, example: text(example)))
        case .timeout:
            return text(.modelProbeTimeout(model: model, seconds: ModelSetupProbe.timeoutSeconds))
        default:
            return text(.modelProbeFailed(model: model, reason: probeReason(failure)))
        }
    }

    /// The short reason a failure gives (Android modelReason and ModelErrorCopy.reason).
    func probeReason(_ failure: ModelProbeFailure) -> String {
        switch failure {
        case .notFound: return text(.modelProbeReasonNotFound)
        case .server(let status): return text(.modelProbeReasonServer(status: "HTTP \(status)"))
        case .refused(let status): return text(.modelProbeReasonRefused(status: "HTTP \(status)"))
        case .authentication: return text(.modelErrorAuth)
        case .rateLimited: return text(.modelErrorRateLimited)
        case .timeout: return text(.modelReasonTimeout)
        case .network: return text(.modelErrorNetwork)
        case .configuration: return text(.modelReasonConfiguration)
        case .redirect: return text(.modelReasonRedirect)
        case .unreadable: return text(.modelReasonUnreadable)
        case .declined: return text(.modelReasonRefused)
        case .credentials: return text(.modelReasonCredentials)
        // Play ModelSetupViewModel.proxyReason.
        case .proxy(.unreachable): return text(.netProxyUnreachable)
        case .proxy(.authFailed): return text(.netProxyAuthFailed)
        }
    }

    /// Android Rejected.reason: why a candidate did not pass. A model that
    /// failed for another reason after the key was proven gives the whole message.
    func probeReason(_ rejection: ModelProbeRejection, example: AppText) -> String {
        switch rejection.outcome {
        case .passed, .noToolCall: return text(.modelProbeReasonNoTools)
        case .failed(let failure):
            return failure.modelSide ? probeReason(failure) : probeFailure(rejection.model, failure, example: example)
        }
    }

    /// Why "測試並儲存" saved nothing, to follow 「連線失敗：」 (Android
    /// ListState.Failed's message).
    func setupBlock(_ block: ModelSetupBlock, example: AppText) -> String {
        switch block {
        case .list(let failure):
            return ModelAccountSignIn.listFailureText(failure)?.text(self) ?? text(.modelsListFailed)
        case .model(let model, let failure, let listMissing, let tried):
            let message = probeFailure(model, failure, example: example, listMissing: listMissing)
            return tried.isEmpty ? message : message + "\n" + text(.modelProbeTried(models: names(tried)))
        }
    }

    /// Android probeNote and model_probe_no_tools: what to tell after a save
    /// that did not go plainly; nil when the first model tried passed.
    func setupNote(_ save: ModelSetupSave, example: AppText) -> String? {
        if save.typedWithoutTools, let model = save.verified.sorted().first { return text(.modelProbeNoTools(model: model)) }
        guard let first = save.rejected.first else { return nil }
        let reason = probeReason(first, example: example)
        let tried = names(save.rejected.map(\.model))
        if let main = save.main { return text(.modelProbeFallback(models: tried, reason: reason, main: main)) }
        let head = text(.modelProbeNoneUsable(model: first.model, reason: reason))
        return save.rejected.count == 1 ? head : head + "\n" + text(.modelProbeTried(models: tried))
    }

    private func names(_ models: [String]) -> String { models.joined(separator: text(.mcpNameSeparator)) }
}

/// How a provider's model names look, for the 「模型「…」不存在」 sentence:
/// xAI's own, otherwise Android's OpenAI-compatible example.
enum ModelNameExample {
    static func of(_ baseURL: URL) -> AppText {
        ModelProviderPresets.preset(forHost: baseURL)?.name == "xAI" ? .modelExampleGrok : .modelExampleCompat
    }
}
