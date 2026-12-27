import XCTest

/// Synthetic invitations only; this does not validate a real camera
/// or prove that an actual server received zero requests.
final class BotNativePairingUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
    }

    override func tearDownWithError() throws {
        if testRun?.hasSucceeded == false {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "synthetic-chat-hierarchy"; hierarchy.lifetime = .keepAlways; add(hierarchy)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "synthetic-chat-failure"; screenshot.lifetime = .keepAlways; add(screenshot)
        }
        app.terminate()
    }

    func testDiagnosticsWithoutSyntheticDisablesNativePairingAndStorage() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding",
                               "-UITestNativePairDiagnostics"]
        app.launchEnvironment = [:]
        app.launch()
        // Invalid fixture intent raises the storage notice before the switcher.
        // Dismiss it explicitly: tapping the dimmed switcher only dismisses
        // the notice backdrop and does not present the services sheet.
        tap("bot.notice.ok")
        XCTAssertTrue(app.buttons["bot.notice.ok"].waitForNonExistence(timeout: 5))
        openInbox(in: app)
        tap("bot.serviceSwitcher")
        XCTAssertTrue(app.staticTexts["bot.services.error"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["bot.services.add"].exists)
        XCTAssertFalse(app.scrollViews["bot.nativePair.scroll"].exists)
        XCTAssertFalse(app.textFields["bot.nativePair.origin"].exists)
        XCTAssertFalse(app.webViews.firstMatch.exists)
        tap("bot.services.local")
    }

    func testManualConfirmationCancelDoesNotAddService() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding",
                               "-UITestNativePairDiagnostics", "-UITestNativePairSynthetic"]
        app.launchEnvironment = [:]
        app.launch()
        openInbox(in: app)
        tap("bot.serviceSwitcher")
        // Play: 新增服務 opens the entry directly (the fixture keeps its native entry).
        tap("bot.services.add")
        XCTAssertTrue(app.scrollViews["bot.nativePair.scroll"].waitForExistence(timeout: 15))

        let origin = app.textFields["bot.nativePair.origin"]
        XCTAssertTrue(origin.waitForExistence(timeout: 15))
        reveal(origin, pairingField: true)
        origin.tap()
        origin.typeText("https://bot.example.com")
        dismissKeyboard()
        let code = app.secureTextFields["bot.nativePair.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        reveal(code, pairingField: true)
        code.tap()
        code.typeText("23456789ABCD")
        dismissKeyboard()
        XCTAssertFalse(app.buttons["bot.nativePair.confirm"].exists, "Dismissing the keyboard does not start pairing")
        tap("bot.nativePair.manual")
        XCTAssertTrue(app.staticTexts["https://bot.example.com"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bot.nativePair.continue"].exists)
        let counts = app.staticTexts["bot.nativePair.attemptCounts"].firstMatch
        XCTAssertTrue(counts.waitForExistence(timeout: 10))
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")
        tap("bot.nativePair.confirmCancel")
        XCTAssertTrue(counts.waitForExistence(timeout: 10))
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")
        tap("bot.nativePair.cancel")
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["https://bot.example.com"].exists)
        tap("bot.services.done")
        tap("bot.serviceSwitcher")
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["https://bot.example.com"].exists)
    }

    func testSyntheticCancelThenConfirmPersistsAfterRelaunch() {
        let namespace = UUID().uuidString
        let origin = "https://pairing.example.invalid"
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", namespace, "-UITestResetStorage", "-WoowSkipOnboarding",
                               "-UITestNativePairDiagnostics", "-UITestNativePairSynthetic"]
        app.launchEnvironment = [:]
        app.launch()
        openInbox(in: app)
        tap("bot.serviceSwitcher")
        XCTAssertEqual(serviceRows.count, 0)
        openManualPairing()
        enterSyntheticInvitation(origin: origin)
        tap("bot.nativePair.manual")
        XCTAssertTrue(app.staticTexts[origin].waitForExistence(timeout: 10))
        let counts = app.staticTexts["bot.nativePair.attemptCounts"].firstMatch
        XCTAssertTrue(counts.waitForExistence(timeout: 10))
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")
        tap("bot.nativePair.confirmCancel")
        reveal(counts)
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")
        tap("bot.nativePair.cancel")
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
        XCTAssertEqual(serviceRows.count, 0)

        openManualPairing()
        enterSyntheticInvitation(origin: origin)
        tap("bot.nativePair.manual")
        XCTAssertTrue(app.staticTexts[origin].waitForExistence(timeout: 10))
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")
        tap("bot.nativePair.confirm")
        let success = app.descendants(matching: .any)["bot.nativePair.success"].firstMatch
        XCTAssertTrue(success.waitForExistence(timeout: 30))
        // The counter remains below the success card in this same view. Read
        // this process's result before closing it, rather than opening a third
        // pairing form solely to inspect the unchanged diagnostic object.
        XCTAssertTrue(counts.waitForExistence(timeout: 10))
        reveal(counts)
        XCTAssertEqual(counts.label, "authPair=1 legacyPair=0")
        tap("bot.nativePair.cancel")
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
        assertSingleSyntheticService()
        tap("bot.services.done")
        tap("bot.serviceSwitcher")
        assertSingleSyntheticService()

        app.terminate()
        app.launchArguments.removeAll { $0 == "-UITestResetStorage" }
        app.launch()
        openInbox(in: app)
        tap("bot.serviceSwitcher")
        assertSingleSyntheticService()
    }

    func testNativePairingContinuesToWebsiteProfileSelector() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding",
                               "-UITestNativePairDiagnostics", "-UITestNativePairSynthetic"]
        app.launchEnvironment = [:]
        app.launch()
        openInbox(in: app); tap("bot.serviceSwitcher"); openManualPairing()
        enterSyntheticInvitation(origin: "https://pairing.example.invalid")
        tap("bot.nativePair.manual"); tap("bot.nativePair.confirm")
        XCTAssertTrue(app.descendants(matching: .any)["bot.nativePair.success"].firstMatch.waitForExistence(timeout: 30))
        tap("bot.nativePair.continue")
        XCTAssertTrue(app.buttons["bot.webProfile.new"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["bot.webProfile.close"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["bot.native.draft"].exists)
        XCTAssertFalse(app.webViews["bot.webview"].exists)
        app.buttons["bot.webProfile.close"].tap()
        tap("bot.serviceSwitcher"); assertSingleSyntheticService()
    }

    func testSyntheticPairingContinuesToNativeChatAndReceivesReply() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding",
                               "-UITestNativePairDiagnostics", "-UITestNativePairSynthetic", "-UITestNativeChatSynthetic"]
        app.launchEnvironment = [:]
        app.launch()
        openInbox(in: app)
        tap("bot.serviceSwitcher")
        openManualPairing()
        enterSyntheticInvitation(origin: "https://pairing.example.invalid")
        tap("bot.nativePair.manual")
        tap("bot.nativePair.confirm")
        XCTAssertTrue(app.descendants(matching: .any)["bot.nativePair.success"].firstMatch.waitForExistence(timeout: 30))
        tap("bot.nativePair.continue")

        let messages = app.scrollViews["bot.native.messages"].firstMatch
        XCTAssertTrue(messages.waitForExistence(timeout: 20))
        let draft = app.descendants(matching: .any)["bot.native.draft"].firstMatch
        let send = app.buttons["bot.native.send"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 15))
        XCTAssertTrue(send.waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["Synthetic reply confirmed"].exists)
        draft.tap()
        draft.typeText("Hello native fixture")
        let ready = expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: send)
        wait(for: [ready], timeout: 15)
        send.tap()
        XCTAssertTrue(app.staticTexts["Hello native fixture"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Synthetic reply confirmed"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["bot.native.error"].exists)
    }

    func testLongNativeHistoryKeepsReplyAboveKeyboardAndRestoresLatestAfterRelaunch() {
        // This case verifies keyboard geometry and a real process relaunch.
        // Prepare only its fixed fake input, then use the normal confirmation,
        // exchange and save. Manual typing is covered by the pairing cases;
        // all history/keyboard/relaunch assertions and180s remain unchanged.
        launchLongHistory(preparedInvitation: true)
        assertMessageVisible("History message 50")
        let draft = app.descendants(matching: .any)["bot.native.draft"].firstMatch
        draft.tap(); draft.typeText("Hello native fixture")
        app.buttons["bot.native.send"].tap()
        assertMessageVisible("Synthetic reply confirmed", timeout: 30)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let reply = app.staticTexts["Synthetic reply confirmed"].firstMatch
        XCTAssertLessThanOrEqual(reply.frame.maxY, draft.frame.minY)
        app.buttons["bot.native.keyboardDone"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        assertMessageVisible("Synthetic reply confirmed")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.terminate()
        app.launchArguments.removeAll { $0 == "-UITestResetStorage" }
        app.launch()
        assertMessageVisible("Synthetic reply confirmed", timeout: 30)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "Hello native fixture")).count, 1)
        XCTAssertFalse(app.staticTexts["bot.native.error"].exists)
    }

    func testIncomingNativeReplyDoesNotMoveOlderHistoryAndLatestButtonReachesIt() throws {
        launchLongHistory(manualReply: true)
        let draft = app.descendants(matching: .any)["bot.native.draft"].firstMatch
        draft.tap(); draft.typeText("Hello native fixture")
        app.buttons["bot.native.send"].tap()
        assertMessageVisible("Hello native fixture")
        app.buttons["bot.native.keyboardDone"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        let scroll = app.scrollViews["bot.native.messages"].firstMatch
        scroll.swipeDown()
        let latest = app.buttons["bot.native.latest"].firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        // Inspect one immutable AX tree for this screen, rather than resolving
        // every history row's label/frame separately through the test runner.
        // A snapshot has no hittability: keep that check on the real element.
        let before = snapshotElements(try app.snapshot())
        let beforeScroll = try XCTUnwrap(before.first {
            $0.elementType == .scrollView && $0.identifier == "bot.native.messages"
        })
        let candidate = before.first {
            $0.elementType == .staticText && $0.label.hasPrefix("History message ") &&
                fullyVisible($0.frame, in: beforeScroll.frame) &&
                app.staticTexts.matching(NSPredicate(format: "label == %@", $0.label)).firstMatch.isHittable
        }
        guard let candidate else { return XCTFail("A real older message must be visible after scrolling") }
        // The 50-message page drops its first row on arrival. An index-bound
        // element can then refer to the next message. Bind the observed unique
        // label before release, and compare the same message after rollover.
        let olderLabel = candidate.label
        let matchingOlder = app.staticTexts.matching(NSPredicate(format: "label == %@", olderLabel))
        XCTAssertEqual(matchingOlder.count, 1)
        let older = matchingOlder.firstMatch
        let originalY = candidate.frame.minY
        print("NATIVE_HISTORY_ANCHOR before label=\(olderLabel) y=\(originalY) viewport=\(beforeScroll.frame)")
        XCTAssertFalse(app.staticTexts["Synthetic reply confirmed"].firstMatch.exists,
                       "The fixture must not publish before the reader is positioned")
        XCTAssertFalse(latest.label.contains("有新訊息"))
        let release = app.buttons["bot.native.fixture.releaseReply"]
        XCTAssertTrue(release.exists && release.isHittable)
        release.tap()
        XCTAssertTrue(app.staticTexts["Synthetic reply confirmed"].firstMatch.waitForExistence(timeout: 30))
        let arrived = expectation(for: NSPredicate(format: "label CONTAINS %@", "有新訊息"), evaluatedWith: latest)
        wait(for: [arrived], timeout: 30)
        XCTAssertEqual(matchingOlder.count, 1)
        XCTAssertEqual(older.label, olderLabel)
        // The release changes the document: take a fresh tree, and find the
        // same unique label, never an index or geometry cached before arrival.
        let after = snapshotElements(try app.snapshot())
        let afterScroll = try XCTUnwrap(after.first {
            $0.elementType == .scrollView && $0.identifier == "bot.native.messages"
        })
        let afterOlder = try XCTUnwrap(after.first { $0.elementType == .staticText && $0.label == olderLabel })
        let afterReply = try XCTUnwrap(after.first {
            $0.elementType == .staticText && $0.label == "Synthetic reply confirmed"
        })
        print("NATIVE_HISTORY_ANCHOR after label=\(afterOlder.label) y=\(afterOlder.frame.minY) viewport=\(afterScroll.frame)")
        XCTAssertTrue(fullyVisible(afterOlder.frame, in: afterScroll.frame) && older.isHittable)
        XCTAssertEqual(afterOlder.frame.minY, originalY, accuracy: 10, "Incoming reply preserves the reader's position")
        XCTAssertFalse(fullyVisible(afterReply.frame, in: afterScroll.frame) &&
            app.staticTexts["Synthetic reply confirmed"].firstMatch.isHittable)
        XCTAssertTrue(latest.isHittable)
        latest.tap()
        assertMessageVisible("Synthetic reply confirmed")
    }

    private func launchLongHistory(manualReply: Bool = false, preparedInvitation: Bool = false) {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding",
                               "-UITestNativePairDiagnostics", "-UITestNativePairSynthetic",
                               "-UITestNativeChatSynthetic", "-UITestNativeLongHistory"]
        if manualReply { app.launchArguments.append("-UITestNativeManualReply") }
        if preparedInvitation { app.launchArguments.append("-UITestNativeHistoryInvitationPreset") }
        app.launchEnvironment = [:]
        app.launch()
        openInbox(in: app)
        tap("bot.serviceSwitcher")
        openManualPairing()
        enterSyntheticInvitation(origin: "https://pairing.example.invalid", prepared: preparedInvitation)
        tap("bot.nativePair.manual"); tap("bot.nativePair.confirm")
        XCTAssertTrue(app.descendants(matching: .any)["bot.nativePair.success"].firstMatch.waitForExistence(timeout: 30))
        tap("bot.nativePair.continue")
        XCTAssertTrue(app.scrollViews["bot.native.messages"].waitForExistence(timeout: 20))
    }

    private func fullyVisible(_ element: XCUIElement, in scroll: XCUIElement) -> Bool {
        guard element.exists, element.isHittable, scroll.exists else { return false }
        return fullyVisible(element.frame, in: scroll.frame)
    }

    private func fullyVisible(_ frame: CGRect, in viewport: CGRect) -> Bool {
        frame.height > 0 && frame.minY >= viewport.minY - 1 && frame.maxY <= viewport.maxY + 1
    }

    private func snapshotElements(_ root: XCUIElementSnapshot) -> [XCUIElementSnapshot] {
        [root] + root.children.flatMap { snapshotElements($0) }
    }

    private func assertMessageVisible(_ text: String, timeout: TimeInterval = 15) {
        let element = app.staticTexts[text].firstMatch
        var observations = 0
        var readErrors = 0
        var lastObservation = "No complete native tree"
        let visible = expectation(for: NSPredicate { _, _ in
            // Reply arrival replaces rows. Geometry/exists queries from
            // different AX generations cannot prove one visible message.
            // Empty or failed trees remain an unsuccessful observation.
            guard let root = try? self.app.snapshot() else { readErrors += 1; return false }
            let nodes = self.snapshotElements(root)
            observations += 1
            guard let scroll = nodes.first(where: {
                $0.elementType == .scrollView && $0.identifier == "bot.native.messages"
            }), let message = nodes.first(where: {
                $0.elementType == .staticText && $0.label == text
            }) else { lastObservation = "Required message or scroll absent"; return false }
            lastObservation = "message=\(message.frame); scroll=\(scroll.frame)"
            return self.fullyVisible(message.frame, in: scroll.frame) && element.isHittable
        }, evaluatedWith: app)
        let result = XCTWaiter.wait(for: [visible], timeout: timeout)
        let observation = XCTAttachment(string: "observations=\(observations); readErrors=\(readErrors); \(lastObservation)")
        observation.name = "native-message-visibility"; observation.lifetime = .keepAlways; add(observation)
        XCTAssertEqual(result, .completed, "Message must be fully visible and hittable: \(lastObservation)")
    }

    private func assertSingleSyntheticService() {
        XCTAssertEqual(serviceRows.count, 1)
        XCTAssertTrue(serviceRows.firstMatch.label.contains("pairing.example.invalid"))
    }

    private var serviceRows: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "bot.service.", ".open"))
    }

    private func openManualPairing() {
        // Play: 新增服務 opens the entry directly (the fixture keeps its native entry).
        tap("bot.services.add")
        XCTAssertTrue(app.scrollViews["bot.nativePair.scroll"].waitForExistence(timeout: 15))
    }

    private func enterSyntheticInvitation(origin: String, prepared: Bool = false) {
        let address = app.textFields["bot.nativePair.origin"]
        XCTAssertTrue(address.waitForExistence(timeout: 15))
        let code = app.secureTextFields["bot.nativePair.code"]
        if prepared {
            XCTAssertEqual(address.value as? String, origin, "The isolated history fixture prepares only its exact synthetic origin")
            XCTAssertTrue(code.waitForExistence(timeout: 10))
            XCTAssertFalse(app.keyboards.firstMatch.exists, "Prepared input must not open the keyboard")
        } else {
            reveal(address, pairingField: true); address.tap(); address.typeText(origin); dismissKeyboard()
            XCTAssertTrue(code.waitForExistence(timeout: 10))
            reveal(code, pairingField: true); code.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), "Open the real keyboard before entering the synthetic code")
            code.typeText("23456789ABCD"); dismissKeyboard()
        }
        XCTAssertFalse(app.buttons["bot.nativePair.confirm"].exists)
    }

    func testLinkRequiresConfirmationAndRejectsUnsupportedInvitation() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding",
                               "-UITestNativePairDiagnostics", "-UITestNativePairSynthetic"]
        app.launchEnvironment = [:]
        app.launch()
        openInbox(in: app)
        tap("bot.serviceSwitcher")
        // Play: 新增服務 opens the entry directly (the fixture keeps its native entry).
        tap("bot.services.add")
        XCTAssertTrue(app.scrollViews["bot.nativePair.scroll"].waitForExistence(timeout: 15))

        XCTAssertTrue(app.descendants(matching: .any)["bot.nativePair.scannerCard"].firstMatch.waitForExistence(timeout: 15))
        let link = app.secureTextFields["bot.nativePair.link"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        reveal(link, pairingField: true)
        link.tap()
        // Synthetic, never issued by a server. Typing exercises the same path
        // as the system Paste action without reading the device clipboard.
        link.typeText("https://bot.example.com/pair#code=23456789ABCD")
        dismissKeyboard()
        XCTAssertFalse(app.buttons["bot.nativePair.confirm"].exists, "Dismissing the keyboard does not start pairing")
        tap("bot.nativePair.useLink")
        XCTAssertTrue(app.staticTexts["https://bot.example.com"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bot.nativePair.continue"].exists)
        let counts = app.staticTexts["bot.nativePair.attemptCounts"].firstMatch
        XCTAssertTrue(counts.waitForExistence(timeout: 10))
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")
        tap("bot.nativePair.confirmCancel")
        reveal(counts)
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")

        reveal(link, pairingField: true)
        link.tap()
        link.typeText("https://bot.example.com/pair#code=23456789ABCD&e2e=unsupported")
        dismissKeyboard()
        XCTAssertFalse(app.buttons["bot.nativePair.confirm"].exists, "Dismissing the keyboard does not start pairing")
        tap("bot.nativePair.useLink")
        XCTAssertTrue(app.staticTexts["bot.nativePair.error"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bot.nativePair.confirm"].exists)
        XCTAssertFalse(app.buttons["bot.nativePair.continue"].exists)
        reveal(counts)
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")
    }

    private func reveal(_ element: XCUIElement, pairingField: Bool = false) {
        // Callers already know whether this is a typed field or a button/text.
        // A reachable non-field needs neither a scroll lookup nor type queries.
        if !pairingField, element.exists, element.isHittable { return }
        let scroll = app.scrollViews["bot.nativePair.scroll"].firstMatch
        let inPairingPage = scroll.exists
        let fieldIdentifier = inPairingPage && pairingField ? element.identifier : nil
        func reachable() -> Bool {
            guard element.exists, element.isHittable else { return false }
            // On iOS 18 a text field extending below the SE viewport was
            // reported hittable, yet its tap did not give it keyboard focus.
            guard inPairingPage, pairingField else { return true }
            guard let identifier = fieldIdentifier, !identifier.isEmpty,
                  let root = try? app.snapshot() else { return false }
            let nodes = snapshotElements(root)
            guard let field = nodes.first(where: { $0.identifier == identifier }),
                  let viewport = nodes.first(where: {
                      $0.elementType == .scrollView && $0.identifier == "bot.nativePair.scroll"
                  }) else { return false }
            return pairingFieldFullyVisible(field.frame, scrollFrame: viewport.frame, appFrame: root.frame)
        }
        for attempt in 0..<8 {
            if reachable() { return }
            if inPairingPage {
                XCTAssertTrue(scroll.exists, "Pairing page must remain open while scrolling")
                let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: attempt < 4 ? 0.75 : 0.25))
                let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: attempt < 4 ? 0.25 : 0.75))
                start.press(forDuration: 0.05, thenDragTo: end)
            } else if attempt < 4 { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(reachable(), "Element must be fully visible and reachable")
    }

    private func dismissKeyboard() {
        let done = app.buttons["bot.nativePair.keyboardDone"]
        XCTAssertTrue(done.exists || done.waitForExistence(timeout: 10), "Focused pairing field offers a keyboard dismiss action")
        XCTAssertTrue(done.isHittable)
        done.tap()
        var keyboardAbsent = false
        var doneAbsent = false
        let dismissed = expectation(for: NSPredicate { _, _ in
            // Use both real queries, not absence from a potentially partial
            // app snapshot, within the same original10-second boundary.
            keyboardAbsent = !self.app.keyboards.firstMatch.exists
            doneAbsent = !done.exists
            return keyboardAbsent && doneAbsent
        }, evaluatedWith: app)
        let result = XCTWaiter.wait(for: [dismissed], timeout: 10)
        let observation = XCTAttachment(string: "result=\(result); keyboardAbsent=\(keyboardAbsent); doneAbsent=\(doneAbsent)")
        observation.name = "native-pairing-keyboard-dismissal"; observation.lifetime = .keepAlways; add(observation)
        XCTAssertEqual(result, .completed)
        XCTAssertTrue(keyboardAbsent, "Done dismisses the keyboard")
        XCTAssertTrue(doneAbsent, "The focused-field Done action disappears")
    }

    private func tap(_ identifier: String) {
        let button = app.buttons[identifier].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 15), "Missing \(identifier)")
        var hittable = button.isHittable
        if !hittable { reveal(button); hittable = button.isHittable }
        XCTAssertTrue(hittable, "Not hittable: \(identifier)")
        button.tap()
    }
}
