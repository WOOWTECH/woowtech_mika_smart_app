import Foundation

@main struct BotWebMediaChecks {
    @MainActor static func main() {
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ name: String) {
            count += 1
            guard value() else { fatalError("FAIL: \(name)") }
        }
        func allowedOrigin(_ url: URL) -> Bool {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
            return parts.scheme == "https" && parts.host?.lowercased() == "example.test" && (parts.port ?? 443) == 443
        }
        check(BotWebMediaOrigin.matches(scheme: "HTTPS", host: "example.test", port: 0, allows: allowedOrigin), "default HTTPS port")
        check(BotWebMediaOrigin.matches(scheme: "https", host: "example.test", port: 443, allows: allowedOrigin), "explicit HTTPS port")
        check(!BotWebMediaOrigin.matches(scheme: "http", host: "example.test", port: 80, allows: allowedOrigin), "HTTP denied")
        check(!BotWebMediaOrigin.matches(scheme: "https", host: "evil.example.test", port: 443, allows: allowedOrigin), "cross origin denied")
        check(!BotWebMediaOrigin.matches(scheme: "https", host: "example.test", port: 444, allows: allowedOrigin), "different port denied")
        check(!BotWebMediaOrigin.matches(scheme: "https", host: "", port: 443, allows: allowedOrigin), "opaque origin denied")
        check(!BotWebMediaOrigin.matches(scheme: "https", host: "example.test", port: -1, allows: allowedOrigin), "invalid port denied")
        let gate = BotWebMediaGate()
        func allowed(_ generation: UUID, _ selected: Bool = true, _ view: Bool = true,
                     _ main: Bool = true, _ origins: Bool = true, _ type: Bool = true) -> Bool {
            gate.permits(generation: generation, selected: selected, correctView: view,
                         mainFrame: main, validOrigins: origins, knownType: type)
        }
        let initial = gate.document
        check(!allowed(initial), "unknown scene and uncommitted document deny")
        gate.setVisible(true); gate.setScene(.active); gate.navigationCommitted(initial)
        check(allowed(initial), "selected visible committed document admits")
        check(!allowed(initial, false), "unselected service denied")
        check(!allowed(initial, true, false), "wrong WebView denied")
        check(!allowed(initial, true, true, false), "subframe denied")
        check(!allowed(initial, true, true, true, false), "untrusted origins denied")
        check(!allowed(initial, true, true, true, true, false), "unknown capture type denied")
        gate.setScene(.inactive)
        check(!allowed(initial), "system prompt inactive blocks new requests")
        gate.setScene(.active)
        check(allowed(initial), "active scene retains document after temporary inactive")
        let stopA = gate.beginStop(), stopB = gate.beginStop()
        gate.finishedStop(stopA, device: 0); gate.finishedStop(stopA, device: 0)
        gate.finishedStop(stopB, device: 0); gate.finishedStop(stopB, device: 1)
        check(!allowed(initial), "duplicate and overlapping stops cannot clear pending microphone")
        gate.finishedStop(stopA, device: 1)
        check(allowed(initial), "both devices and all stops completed")
        gate.navigationStarted()
        let next = gate.document
        gate.navigationCommitted(initial)
        check(!allowed(next), "late commit cannot revive old document")
        gate.navigationCommitted(next)
        check(!allowed(initial) && allowed(next), "only current generation admitted")
        gate.issuedPrompt(); gate.discardedDocument()
        check(!gate.prompted && !allowed(next), "discard retires the prompted document")
        check(gate.needsReload, "discard queues recovery of the website root")
        gate.explicitNavigation()
        check(!gate.needsReload && !allowed(gate.document), "new pairing destination supersedes recovery without authorizing capture")
        gate.setVisible(false); gate.setScene(.background)
        gate.navigationCommitted(gate.document)
        check(!allowed(gate.document), "background and invisible deny")
        gate.end(); gate.setVisible(true); gate.setScene(.active); gate.navigationCommitted(gate.document)
        check(!allowed(gate.document), "ended session cannot revive")

        let requests = BotWebMediaRequests<String>(denied: "deny")
        var answers: [String] = []
        let generation = UUID()
        let first = requests.begin(generation: generation) { answers.append($0) }!
        check(requests.begin(generation: generation) { answers.append("second-" + $0) } == nil,
              "concurrent request fails closed")
        requests.cancel(); requests.cancel()
        requests.finish(first, generation: generation, allowed: true, prompt: "prompt")
        check(answers == ["second-deny", "deny"], "cancel and late finish resolve exactly once")
        let stale = requests.begin(generation: generation) { answers.append($0) }!
        requests.finish(stale, generation: UUID(), allowed: true, prompt: "prompt")
        check(answers.last == "deny", "changed generation denies")
        let cancelled = requests.begin(generation: generation) { answers.append($0) }!
        check(requests.begin(generation: generation) { answers.append($0) } == nil && answers.last == "deny", "overlap denied")
        requests.cancel()
        requests.finish(cancelled, generation: generation, allowed: true, prompt: "prompt")
        check(answers.filter { $0 == "prompt" }.isEmpty, "cancel suppresses late completion")
        let fresh = requests.begin(generation: generation) { value in
            answers.append(value); requests.cancel()
        }!
        requests.finish(fresh, generation: generation, allowed: true, prompt: "prompt")
        requests.finish(fresh, generation: generation, allowed: false, prompt: "prompt")
        check(answers.filter { $0 == "prompt" }.count == 1, "reentrant and duplicate completion are inert")
        print("Bot web media gate: \(count) assertions; no WebKit or system permission UI exercised")
    }
}
