import XCTest

/// Simulator-only, local HTML in real product sessions and UUID-scoped persistent
/// WebKit/vault/Keychain storage. No server login, history, TLS or OS-failure claims.
final class BotWebProfileRestartUITests: XCTestCase {
    private let app = XCUIApplication()
    private let namespace = UUID()
    private let nativeAudit = "productReads=0;productMutations=0;native=exact;webCredentials=absent;registry=exact;vault=exact"
    private var fixtureLaunched = false

    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        executionTimeAllowance = 240
        #else
        throw XCTSkip("Closed profile restart fixture requires a disposable simulator")
        #endif
    }

    override func tearDownWithError() throws {
        #if targetEnvironment(simulator)
        // Capture the proof/failure before cleanup. No blanket reset flag, global
        // cookie deletion, or cleanup outside this test's namespace is available.
        if fixtureLaunched {
            let receipt = XCTAttachment(string: app.debugDescription)
            receipt.name = "web-profile-restart-final-receipt"; receipt.lifetime = .keepAlways; add(receipt)
            if app.state == .notRunning { app.launch() }
            let clean = app.buttons["profile.restart.clean"]
            if clean.waitForExistence(timeout: 15) {
                let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: clean)
                if XCTWaiter.wait(for: [enabled], timeout: 50) == .completed {
                    clean.tap()
                    waitForStatus("CLEANED")
                } else { XCTFail("Fixture remained busy; namespace retained for diagnosis: \(namespace)") }
            } else { XCTFail("Fixture cleanup unavailable; namespace retained for diagnosis: \(namespace)") }
        }
        app.terminate()
        #endif
    }

    func testSameOriginSwitchKeepsWebsiteAndNativeStateIsolated() throws {
        let identity = try launchAndSeed()
        try writeBothAndReturnToA(identity: identity)
        // The hidden B session must also retain its own exact state after A was
        // selected again. Neither inspection writes or restores website state.
        try select("B", written: true, identity: identity)
        try select("A", written: true, identity: identity)
    }

    func testProcessRelaunchRecoversExactProfilesAndWebsiteState() throws {
        let identity = try launchAndSeed()
        try writeBothAndReturnToA(identity: identity)
        tap("checkpoint"); waitForStatus("RESTART_READY")
        try assertWebsite("B", written: true)
        assertUnchanged(identity)
        let firstProcess = label("process")

        // This kills the app process, unlike reconstructing objects in the same
        // host. Keep the exact launch arguments/namespace and never seed again.
        let originalArguments = app.launchArguments
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
        app.launch()
        waitForStatus("RESTORED")
        XCTAssertEqual(app.launchArguments, originalArguments)
        XCTAssertNotEqual(label("process"), firstProcess)
        assertUnchanged(identity)
        XCTAssertFalse(app.buttons["profile.restart.seed"].isEnabled)

        // No write control is invoked after relaunch. Compare the actual reads
        // with the original values, including keys unique to each profile.
        try select("A", written: true, identity: identity)
        try select("B", written: true, identity: identity)
        try select("A", written: true, identity: identity)
    }

    private func launchAndSeed() throws -> String {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-UITestMode", "-UITestNamespace", namespace.uuidString, "-UITestBotWebProfileRestart"]
        app.launchEnvironment = [:]
        fixtureLaunched = true
        app.launch()
        waitForStatus("EMPTY")
        tap("seed"); waitForStatus("SEEDED")
        let identity = label("identity")
        let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(identity.utf8)) as? [String: String])
        XCTAssertEqual(fields["namespace"], namespace.uuidString)
        XCTAssertEqual(fields["origin"], origin)
        let ids = try ["AService", "AProfile", "BService", "BProfile", "nativeService", "nativeProfile"].map {
            try XCTUnwrap(fields[$0].flatMap(UUID.init(uuidString:)))
        }
        XCTAssertEqual(Set(ids).count, 6, "All service/profile identities must be distinct")
        XCTAssertEqual(fields["vaultSHA256"]?.count, 64)
        assertUnchanged(identity)
        return identity
    }

    private func writeBothAndReturnToA(identity: String) throws {
        try select("A", written: false, identity: identity)
        tap("write"); waitForStatus("WRITTEN_A")
        try assertWebsite("A", written: true); assertUnchanged(identity)
        try select("B", written: false, identity: identity)
        tap("write"); waitForStatus("WRITTEN_B")
        try assertWebsite("B", written: true); assertUnchanged(identity)
        try select("A", written: true, identity: identity)
    }

    private func select(_ role: String, written: Bool, identity: String) throws {
        tap("select" + role); waitForStatus("SELECTED_" + role)
        XCTAssertTrue(app.webViews.firstMatch.exists, "The selected product WKWebView is mounted")
        try assertWebsite(role, written: written)
        assertUnchanged(identity)
    }

    private var origin: String { "https://web-profile-" + namespace.uuidString.lowercased() + ".example.invalid" }

    private func assertWebsite(_ role: String, written: Bool) throws {
        let report = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(label("website").utf8)) as? [String: Any])
        XCTAssertEqual(report["role"] as? String, role)
        let identity = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(label("identity").utf8)) as? [String: String])
        XCTAssertEqual(report["profileID"] as? String, identity[role + "Profile"], "Read the actual WK data-store identifier")
        let page = try XCTUnwrap(report["page"] as? [String: Any])
        XCTAssertEqual(page["origin"] as? String, origin, "A and B must use the exact same origin")
        let value = role + "-" + namespace.uuidString
        let expected = written ? ["profile_fixture": value, "only_" + role: value] : [:]
        XCTAssertEqual(try XCTUnwrap(page["storage"] as? [String: String]), expected,
                       "Exact key sets detect merged state, native credential transfer, and overwrite")
        let documentCookie = try XCTUnwrap(page["cookie"] as? String)
        let entries = documentCookie.isEmpty ? [] : documentCookie.components(separatedBy: "; ")
        XCTAssertEqual(entries.count, expected.count)
        XCTAssertEqual(Set(entries), Set(expected.map { $0.key + "=" + $0.value }))

        let cookies = try XCTUnwrap(report["cookies"] as? [[String: Any]])
        XCTAssertEqual(cookies.count, expected.count, "Include all domains and paths; do not filter away leaked cookies")
        var observed: [String: String] = [:]
        for cookie in cookies {
            let name = try XCTUnwrap(cookie["name"] as? String)
            XCTAssertNil(observed[name], "No duplicate cookie names at a different domain or path")
            observed[name] = try XCTUnwrap(cookie["value"] as? String)
            let domain = try XCTUnwrap(cookie["domain"] as? String)
            XCTAssertEqual(domain.hasPrefix(".") ? String(domain.dropFirst()) : domain, URL(string: origin)?.host)
            XCTAssertEqual(cookie["path"] as? String, "/")
            XCTAssertEqual(cookie["secure"] as? Bool, true)
            XCTAssertEqual(cookie["persistent"] as? Bool, true)
        }
        XCTAssertEqual(observed, expected)
    }

    private func assertUnchanged(_ identity: String) {
        XCTAssertEqual(label("identity"), identity, "Exact service IDs, profile IDs, origin and encrypted vault bytes survive")
        XCTAssertEqual(label("audit"), nativeAudit, "Product native reads/mutations stay zero; real Keychain bytes are unchanged")
    }

    private func label(_ suffix: String) -> String {
        let element = app.staticTexts["profile.restart." + suffix]
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Missing receipt: \(suffix)")
        return element.label
    }

    private func tap(_ suffix: String) {
        let button = app.buttons["profile.restart." + suffix]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        XCTAssertTrue(button.isEnabled && button.isHittable, "Fixture control unavailable: \(suffix)")
        button.tap()
    }

    private func waitForStatus(_ wanted: String) {
        let status = app.staticTexts["profile.restart.status"]
        let terminal = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            status.exists && (status.label == wanted || status.label.hasPrefix("ERROR_"))
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [terminal], timeout: 60), .completed, "Waiting for \(wanted)")
        XCTAssertEqual(status.label, wanted)
    }
}
