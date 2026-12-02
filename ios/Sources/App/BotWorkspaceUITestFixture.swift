#if DEBUG && targetEnvironment(simulator) && WOOWTECHBOT
import AssistantPersistence
import Foundation

/// Synthetic pre-verification records in the UI test's encrypted workspace only.
/// No credential is installed. Relaunches must read the original vault, never reseed it.
@MainActor enum BotWorkspaceUITestFixture {
    static let flag = "-UITestLegacyServicesFixture"
    static let seedFlag = "-UITestLegacyServicesSeed"
    enum Invalid: Error { case arguments, existingData, missingData, unexpectedRegistry }

    static func prepare(arguments: [String], location: (url: URL, service: String, reset: Bool),
                        vault: EncryptedLearningFile) throws {
        guard arguments.contains(where: { $0.hasPrefix("-UITestLegacyServices") }) else { return }
        let required = [flag, "-UITestMode", "-UITestNamespace"]
        let allowed = required + [seedFlag, "-UITestResetStorage"]
        let seed = arguments.contains(seedFlag)
        guard required.allSatisfy({ item in arguments.filter { $0 == item }.count == 1 }),
              arguments.filter({ $0 == seedFlag }).count <= 1,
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
                try snapshot.validate()
                try vault.save(snapshot)
            } else {
                guard let saved else { throw Invalid.missingData }
                try saved.validate()
                var expectedRegistry = BotServiceRegistry()
                for record in try records() { try expectedRegistry.add(record) }
                // The test may explicitly restore the web fixture; every other field remains exact.
                var restoredRegistry = expectedRegistry
                try restoredRegistry.selectWebProfile(UUID(uuidString: "C8C2FC44-215B-42CD-93A1-3AA5F88850E1")!)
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
