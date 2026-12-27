#if DEBUG && targetEnvironment(simulator) && WOOWTECHBOT
import AssistantPersistence
import Foundation

/// Synthetic pre-verification records in the UI test's encrypted workspace only.
/// No credential is installed. Relaunches must read the original vault, never reseed it.
@MainActor enum BotWorkspaceUITestFixture {
    static let flag = "-UITestLegacyServicesFixture"
    static let seedFlag = "-UITestLegacyServicesSeed"
    /// With the seed only: the web record is seeded as restored (selectable), and the settings sheet shows a button that
    /// delivers a synthetic notification tap for it, the route BotPushController.open takes after its edition gate. It
    /// checks that a service opened by a tap while the sheet is open is shown once the sheet has gone (B1).
    static let pushTapFlag = "-UITestLegacyServicesPushTap"
    /// With the push tap only: the service's screen (opened by that tap) shows a button that delivers a synthetic tap on a
    /// task notification about the chat, the route TaskNotificationStore takes from the system. Like Play's nav.reset, the
    /// tap closes the service's screen and shows the chat.
    static let taskTapFlag = "-UITestLegacyServicesTaskTap"
    static let webID = UUID(uuidString: "C8C2FC44-215B-42CD-93A1-3AA5F88850E1")!
    enum Invalid: Error { case arguments, existingData, missingData, unexpectedRegistry }

    /// Whether this launch is a valid push-tap fixture launch. The vault check in prepare(...) still runs first: an
    /// invalid launch has no workspace, so the tap opens nothing.
    static func deliversPushTap(_ arguments: [String]) -> Bool {
        arguments.filter { $0 == pushTapFlag }.count == 1 && arguments.contains(flag) && arguments.contains(seedFlag)
    }

    /// Whether this launch is a valid task-tap fixture launch (a push-tap launch with the task tap added).
    static func deliversTaskTap(_ arguments: [String]) -> Bool {
        arguments.filter { $0 == taskTapFlag }.count == 1 && deliversPushTap(arguments)
    }

    /// A tap on a task notification about the chat, as the notification centre adapter reports one.
    static func deliverTaskTap(to store: TaskNotificationStore) {
        guard deliversTaskTap(ProcessInfo.processInfo.arguments) else { return }
        store.openForTesting(.chat)
    }

    /// The tap's route: no resume over it, then the target's explicit profile choice (BotWorkspaceStore.openNotificationTarget).
    /// A fresh event ID each time, as each real notification has its own.
    static func deliverPushTap(to workspace: BotWorkspaceStore) {
        guard deliversPushTap(ProcessInfo.processInfo.arguments),
              let target = try? BotNotificationTarget(fields: [
                  "v": "1", "serviceId": webID.uuidString, "botId": "fixture-bot", "threadId": "fixture-thread",
                  "eventId": "fixture-event-" + UUID().uuidString.lowercased(), "reason": "finished"
              ]) else { return }
        workspace.suppressResume()
        _ = workspace.openNotificationTarget(target)
    }

    static func prepare(arguments: [String], location: (url: URL, service: String, reset: Bool),
                        vault: EncryptedLearningFile) throws {
        guard arguments.contains(where: { $0.hasPrefix("-UITestLegacyServices") }) else { return }
        let required = [flag, "-UITestMode", "-UITestNamespace"]
        let allowed = required + [seedFlag, pushTapFlag, taskTapFlag, "-UITestResetStorage"]
        let seed = arguments.contains(seedFlag)
        let pushTap = arguments.contains(pushTapFlag)
        let taskTap = arguments.contains(taskTapFlag)
        guard required.allSatisfy({ item in arguments.filter { $0 == item }.count == 1 }),
              arguments.filter({ $0 == seedFlag }).count <= 1,
              arguments.filter({ $0 == pushTapFlag }).count <= 1,
              !pushTap || seed,
              arguments.filter({ $0 == taskTapFlag }).count <= 1,
              !taskTap || pushTap,
              arguments.filter({ $0 == "-UITestResetStorage" }).count <= 1,
              arguments.contains("-UITestResetStorage") == seed,
              !arguments.contains(where: { $0.hasPrefix("-Live") }),
              !arguments.contains(where: { $0.hasPrefix("-UITest") && !allowed.contains($0) }),
              let index = arguments.firstIndex(of: "-UITestNamespace"), arguments.indices.contains(index + 1),
              let namespace = UUID(uuidString: arguments[index + 1]),
              namespace.uuidString.lowercased() == arguments[index + 1].lowercased(),
              location.url.lastPathComponent == "conversations.vault",
              location.url.deletingLastPathComponent().lastPathComponent == "test-" + namespace.uuidString,
              location.service == "io.woowtech.assistant.conversations.v1.test-" + namespace.uuidString,
              location.reset == seed else { throw Invalid.arguments }

        try vault.withExclusiveAccess {
            // A failed read throws before any write. Even an existing empty snapshot is preserved.
            let saved = try vault.load(BotWorkspaceSnapshot.self)
            if seed {
                guard saved == nil else { throw Invalid.existingData }
                var snapshot = BotWorkspaceSnapshot()
                for record in try records() { try snapshot.registry.add(record) }
                if pushTap { try snapshot.registry.selectWebProfile(webID) }
                try snapshot.validate()
                try vault.save(snapshot)
            } else {
                guard let saved else { throw Invalid.missingData }
                try saved.validate()
                var expectedRegistry = BotServiceRegistry()
                for record in try records() { try expectedRegistry.add(record) }
                // The test may explicitly restore the web fixture; every other field remains exact.
                var restoredRegistry = expectedRegistry
                try restoredRegistry.selectWebProfile(webID)
                guard saved.registry == expectedRegistry || saved.registry == restoredRegistry else { throw Invalid.unexpectedRegistry }
            }
        }
    }

    private static func records() throws -> [BotServiceRecord] {
        // Omit nativeVerified from both records, and nativePairing from the old web record.
        // Both are enabled so hiding cannot accidentally pass solely because they are disabled.
        let json = """
        [
          {
            "id": "C8C2FC44-215B-42CD-93A1-3AA5F88850E1",
            "name": "Legacy web fixture",
            "origin": "https://legacy-web.invalid",
            "allowHTTPLAN": false,
            "enabled": true,
            "profileID": "B02E514A-0708-4D98-984F-E009FB1BE3D1"
          },
          {
            "id": "C8C2FC44-215B-42CD-93A1-3AA5F88850E2",
            "name": "Legacy native fixture",
            "origin": "https://legacy-native.invalid",
            "allowHTTPLAN": false,
            "enabled": true,
            "profileID": "B02E514A-0708-4D98-984F-E009FB1BE3D2",
            "nativePairing": true
          }
        ]
        """
        return try JSONDecoder().decode([BotServiceRecord].self, from: Data(json.utf8))
    }
}
#endif
