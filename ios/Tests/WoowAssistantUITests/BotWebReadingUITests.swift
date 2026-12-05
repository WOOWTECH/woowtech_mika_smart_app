import XCTest

/// Real product WK surface, native gestures, software keyboard and lifecycle;
/// the closed page's buttons/content are synthetic, never server reply evidence.
final class BotWebReadingUITests: XCTestCase {
    private let app = XCUIApplication()
    private let namespace = UUID()
    private let unsent = "Unsent website draft 42.\nKeep spacing: A  B."

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
        #if !targetEnvironment(simulator)
        throw XCTSkip("Closed reading fixture requires a disposable simulator")
        #endif
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
            "-UITestNamespace", namespace.uuidString, "-UITestBotWebReading"]
        app.launchEnvironment = [:]
        app.launch()
        // The native WK shell can exist before WebKit publishes its page AX
        // subtree (47284161880). Spend the existing existence budget on actual
        // page content, then keep the separate visible/hittable geometry check.
        XCTAssertTrue(pageButton("Read code middle").waitForExistence(timeout: 60))
        XCTAssertTrue(web.exists)
        try ready(.button, named: "Read code middle")
        XCTAssertTrue(app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH 'bot.surface.'")).firstMatch.exists,
                      "Require the product BotWebSurface container")
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount > 0 || run.unexpectedExceptionCount > 0 {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "bot-web-reading-failure-hierarchy"; tree.lifetime = .keepAlways; add(tree)
            capture("bot-web-reading-failure")
        }
        app.terminate()
        if XCUIDevice.shared.orientation != .portrait {
            XCUIDevice.shared.orientation = .portrait
        }
    }

    func testLongWebsiteHistoryScrollsAndLatestIsReachable() throws {
        let initial = try snapshot("initial-28-messages-200-lines")
        XCTAssertEqual(initial.messages, 28)
        XCTAssertEqual(initial.codeLines, 200)
        XCTAssertGreaterThan(initial.nativeContentHeight, initial.nativeHeight * 5)
        XCTAssertTrue(try XCTUnwrap(initial.native).fullyVisible(.staticText, "SYNTHETIC_MESSAGE_001"))
        let reading = try readCodeWithNativeGesture()
        assertDocument(reading, equals: initial, draft: "")

        // This is an explicit local DOM append, not a received service reply.
        try tapPage("Append synthetic item")
        let appended = try snapshot("synthetic-append-while-reading")
        XCTAssertEqual(appended.messages, 29)
        assertHeld(appended, against: reading)
        assertDocument(appended, equals: initial, draft: "")
        XCTAssertFalse(try XCTUnwrap(appended.native).fullyVisible(.button, "READING_LATEST_029"))

        try tapPage("Return to latest")
        // No page action separated the visibility wait and this receipt. Keep
        // visibility, enabled state and real hittability on the same NEW tree,
        // bracketed by the two complete live receipt reads, as in the keyboard case.
        let latest = try snapshot("latest-after-long-code", requiring: {
            self.latestVisibleMatches("READING_LATEST_029", in: $0)
        })
        XCTAssertGreaterThan(latest.nativeOffsetY, reading.nativeOffsetY + 1_000)
        assertDocument(latest, equals: initial, draft: "")
        // The assertions above inspect only this observation's immutable values.
        // With no intervening input, touch the control just proved hittable by
        // that observation; do not perform another remote tree/hittability pass.
        try touchPage("READING_LATEST_029", in: XCTUnwrap(latest.native))
        XCTAssertEqual(try snapshot("latest-real-tap").tailTaps, 1,
                       "The visible tail must receive a real XCUI tap")
        capture("long-website-latest-visible")
    }

    func testWebsiteKeyboardDismissAndRefocusPreserveDraftAndReadingPosition() throws {
        let reading = try readCodeWithNativeGesture()
        let readingViewportHeight = try XCTUnwrap(reading.native?.visibleWebFrame).height
        try focusDraft("keyboard-initial", from: reading)
        try typeExactDraft()
        let typing = try snapshot("keyboard-show-exact-multiline-draft", requiring: keyboardGeometryMatches)
        assertDocument(typing, equals: reading, draft: unsent)
        assertHeld(typing, against: reading)
        XCTAssertTrue(typing.focused)
        XCTAssertLessThan(try XCTUnwrap(typing.native?.visibleWebFrame).height, readingViewportHeight - 40,
                          "The actual readable viewport must shrink above the keyboard and its accessory row")

        dismissKeyboard()
        let dismissed = try snapshot("keyboard-dismiss-held")
        assertDocument(dismissed, equals: reading, draft: unsent)
        assertHeld(dismissed, against: reading)
        XCTAssertFalse(dismissed.focused)
        XCTAssertEqual(dismissed.nativeHeight, reading.nativeHeight, accuracy: 2)
        XCTAssertEqual(try XCTUnwrap(dismissed.native?.visibleWebFrame).height, readingViewportHeight, accuracy: 2)

        // No action separated the old after-focus/geometry/held observations.
        // Require all their conditions on one fresh bracketed receipt/tree.
        let refocused = try focusDraft("keyboard-refocus", from: dismissed, requiring: keyboardGeometryMatches)
        assertDocument(refocused, equals: reading, draft: unsent)
        assertHeld(refocused, against: reading)
        XCTAssertTrue(refocused.focused)

        try tapPage("Return to latest")
        let latest = try snapshot("latest-above-real-keyboard", requiring: { geometry in
            self.latestVisibleMatches("READING_LATEST_028", in: geometry) && self.keyboardGeometryMatches(geometry)
        })
        assertDocument(latest, equals: reading, draft: unsent)
        XCTAssertTrue(latest.focused, "The page's explicit latest action must keep the draft focused")
        XCTAssertGreaterThan(latest.nativeOffsetY, reading.nativeOffsetY + 1_000)
        XCTAssertTrue(keyboard.exists)
        capture("website-latest-and-draft-above-keyboard")
    }

    func testWebsiteRotationAndBackgroundPreserveReadingPositionAndDocument() throws {
        try focusDraft("rotation-setup")
        try typeExactDraft()
        dismissKeyboard()
        let reading = try readCodeWithNativeGesture()
        XCTAssertEqual(reading.draft, unsent)
        let portraitWidth = try XCTUnwrap(reading.native?.web).frame.width
        XCUIDevice.shared.orientation = .landscapeLeft
        // The packaged product permits iPad rotation; iPhone is portrait only.
        // Never treat a device-orientation assignment as proof the WK view rotated.
        if reading.isPad {
            let rotated = waitForNativeGeometry("landscape-width") { geometry in
                guard let frame = geometry.web?.frame else { return false }
                return frame.width > portraitWidth + 40
            }
            XCTAssertEqual(rotated, .completed, "Actual iPad WK bounds must rotate")
        }
        let landscape = try snapshot(reading.isPad ? "ipad-landscape-held" : "iphone-portrait-lock-held")
        assertDocument(landscape, equals: reading, draft: unsent)
        assertHeld(landscape, against: reading, tolerance: 24)
        if reading.isPad {
            XCTAssertGreaterThan(landscape.nativeWidth, reading.nativeWidth + 40)
        } else {
            XCTAssertEqual(landscape.nativeWidth, reading.nativeWidth, accuracy: 2)
            XCTAssertGreaterThan(web.frame.height, web.frame.width, "iPhone must retain the product portrait lock")
        }
        XCTAssertFalse(keyboard.exists)
        capture(reading.isPad ? "website-ipad-landscape-reading" : "website-iphone-portrait-lock")

        XCUIDevice.shared.orientation = .portrait
        let returned = waitForNativeGeometry("portrait-width") { geometry in
            guard let frame = geometry.web?.frame else { return false }
            return abs(frame.width - portraitWidth) <= 2
        }
        XCTAssertEqual(returned, .completed, "Actual WK bounds must return to portrait")
        let portrait = try snapshot("portrait-held")
        assertDocument(portrait, equals: reading, draft: unsent)
        assertHeld(portrait, against: reading, tolerance: 24)

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10), "Must actually leave the foreground")
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        try ready(.button, named: "Read code middle")
        let resumed = try snapshot("actual-background-return-held")
        assertDocument(resumed, equals: reading, draft: unsent)
        assertHeld(resumed, against: portrait)
        XCTAssertGreaterThan(resumed.hiddenEvents, reading.hiddenEvents)
        XCTAssertGreaterThan(resumed.visibleEvents, reading.visibleEvents)
        XCTAssertFalse(keyboard.exists)
        try tapPage("Return to latest")
        let latest = try snapshot("resumed-latest", requiring: {
            self.latestVisibleMatches("READING_LATEST_028", in: $0)
        })
        assertDocument(latest, equals: reading, draft: unsent)
        capture("website-background-return-latest")
    }

    private var web: XCUIElement { app.webViews["bot.webview"].firstMatch }
    private var draft: XCUIElement { app.textViews["Website reading draft"].firstMatch }
    private var keyboard: XCUIElement { app.keyboards.firstMatch }
    private func pageButton(_ label: String) -> XCUIElement { app.buttons[label].firstMatch }

    private func readCodeWithNativeGesture() throws -> Snapshot {
        try tapPage("Read code middle") // Deterministic starting point, not gesture evidence.
        let before = try snapshot("code-before-native-drag")
        XCTAssertEqual(before.firstCodeLine, 100)
        // This line stays inside the viewport on both sides of the bounded drag.
        let marker = "CODE_108 let sample = 108;"
        let beforeGeometry = try XCTUnwrap(before.native)
        XCTAssertTrue(beforeGeometry.fullyVisible(.staticText, marker))
        let markerY = try XCTUnwrap(beforeGeometry.element(.staticText, marker)).frame.minY
        let frame = try XCTUnwrap(beforeGeometry.web).frame
        let top = try XCTUnwrap(beforeGeometry.element(.button, "Read code middle")).frame.maxY + 20
        let bottom = try XCTUnwrap(beforeGeometry.element(.textView, "Website reading draft")).frame.minY - 20
        XCTAssertGreaterThan(bottom - top, 140)
        let endY = top + 16, startY = endY + 96
        // Both endpoints use this action's fresh native tree. App-root
        // coordinates avoid re-resolving the WebView for each screenPoint;
        // validate the actual screen points against that same WK/app viewport.
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: frame.midX - beforeGeometry.appFrame.minX,
                                              dy: startY - beforeGeometry.appFrame.minY))
        let end = origin.withOffset(CGVector(dx: frame.midX - beforeGeometry.appFrame.minX,
                                            dy: endY - beforeGeometry.appFrame.minY))
        let startPoint = start.screenPoint, endPoint = end.screenPoint
        XCTAssertTrue(frame.contains(startPoint) && frame.contains(endPoint)
                      && beforeGeometry.visibleWebFrame?.contains(startPoint) == true
                      && beforeGeometry.visibleWebFrame?.contains(endPoint) == true)
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        let after = try snapshot("code-after-native-drag")
        XCTAssertGreaterThan(after.nativeOffsetY, before.nativeOffsetY + 32,
                             "A real gesture must move the product UIScrollView")
        XCTAssertGreaterThan(after.scrollY, before.scrollY + 32)
        XCTAssertGreaterThan(after.firstCodeLine, before.firstCodeLine)
        XCTAssertLessThan(after.firstCodeLine, 190)
        let afterGeometry = try XCTUnwrap(after.native)
        XCTAssertTrue(afterGeometry.fullyVisible(.staticText, marker))
        XCTAssertLessThan(try XCTUnwrap(afterGeometry.element(.staticText, marker)).frame.minY,
                          markerY - 32, "Native AX geometry must move with the document")
        let label = String(format: "CODE_%03d let sample = %d;", after.firstCodeLine, after.firstCodeLine)
        XCTAssertTrue(afterGeometry.fullyVisible(.staticText, label))
        return after
    }

    @discardableResult
    private func focusDraft(_ phase: String, from previous: Snapshot? = nil,
                            requiring afterFocus: ((NativeGeometry) -> Bool)? = nil) throws -> Snapshot {
        let geometry: NativeGeometry
        if previous != nil {
            // The caller has just observed the document after its last action.
            // Use that only as a comparison baseline; read NEW native geometry
            // and hittability for this touch, never coordinates from the baseline.
            geometry = try ready(.textView, named: "Website reading draft")
        } else {
            let before = try snapshot(phase + "-before-focus", requiring: { geometry in
                guard let field = geometry.element(.textView, "Website reading draft"), field.isEnabled,
                      geometry.fullyVisible(.textView, "Website reading draft") else { return false }
                return self.app.descendants(matching: .textView)["Website reading draft"].firstMatch.isHittable
            })
            geometry = try XCTUnwrap(before.native)
        }
        XCTAssertTrue(draft.isHittable)
        let field = try XCTUnwrap(geometry.element(.textView, "Website reading draft"))
        let webFrame = try XCTUnwrap(geometry.web).frame
        XCTAssertTrue(field.isEnabled)
        XCTAssertTrue(geometry.fullyVisible(.textView, "Website reading draft"))
        let frame = field.frame
        XCTAssertTrue(webFrame.intersection(geometry.appFrame).contains(frame),
                      "Coordinate focus requires the entire original textarea to be visible")
        // A real screen touch avoids resolving the textarea again for tap().
        // CI 47005336896 logged no explicit auto-scroll; this isolates that
        // targeting path without assuming it caused the observed focus jump.
        let touch = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
            dx: frame.midX - geometry.appFrame.minX, dy: frame.midY - geometry.appFrame.minY))
        let point = touch.screenPoint
        XCTAssertTrue(frame.insetBy(dx: 1, dy: 1).contains(point)
                      && webFrame.contains(point) && geometry.appFrame.contains(point),
                      "The actual touch must stay inside the textarea, WK surface and app")
        touch.tap()
        expect("Real software keyboard must appear") { self.keyboard.exists && self.keyboard.frame.height > 100 }
        let after = try snapshot(phase + "-after-focus-before-input", requiring: afterFocus)
        if let previous { assertDocument(after, equals: previous, draft: previous.draft) }
        return after
    }

    private func typeExactDraft() throws {
        // CI 46997180096 retained all 44 characters but bulk typeText placed
        // the newline at offset 9/12 instead of 24. Deliver each line and Return
        // separately, requiring exact native readback before the next event.
        let field = draft
        var expected = ""
        func typeAndReadBack(_ chunk: String, phase: String) throws {
            field.typeText(chunk)
            expected += chunk
            var observed: String?
            let result = waitForNativeGeometry(phase) { geometry in
                observed = geometry.element(.textView, "Website reading draft")?.value as? String
                return observed == expected
            }
            // The waiter already attaches each exact native readback. CI
            // 47061599927 spent about 8s on each additional Read state action.
            // Capture DOM diagnostics on the first bad stage, before failing;
            // the final typing observation still asserts exact DOM and AX text.
            if result != .completed { _ = try snapshot(phase) }
            XCTAssertEqual(result, .completed,
                           "Native input must equal \(expected.debugDescription); last waiter value \(observed.debugDescription). No retyping repair.")
        }
        for (index, line) in unsent.components(separatedBy: "\n").enumerated() {
            if index > 0 { try typeAndReadBack("\n", phase: "input-newline-after-line-\(index)") }
            try typeAndReadBack(line, phase: "input-line-\(index + 1)")
        }
    }

    private func dismissKeyboard() {
        app.buttons["reading.keyboardDone"].tap()
        expect("Real software keyboard must dismiss") { !self.keyboard.exists }
    }

    private func keyboardGeometryMatches(_ geometry: NativeGeometry) -> Bool {
        guard let keyboardFrame = geometry.keyboard?.frame,
              let viewport = geometry.visibleWebFrame, let obscured = geometry.keyboardObscuredFrame else { return false }
        return keyboardFrame.height > 100 && geometry.appFrame.intersects(keyboardFrame)
            && viewport.height > 0 && viewport.maxY <= obscured.minY + 2
            && geometry.fullyVisible(.textView, "Website reading draft") && draft.isHittable
            && geometry.fullyVisible(.button, "Return to latest")
            && pageButton("Return to latest").isHittable
    }

    private func latestVisibleMatches(_ label: String, in geometry: NativeGeometry) -> Bool {
        guard let tail = geometry.element(.button, label), tail.isEnabled,
              let draftFrame = geometry.element(.textView, "Website reading draft")?.frame else { return false }
        return geometry.fullyVisible(.button, label) && pageButton(label).isHittable
            && tail.frame.maxY <= draftFrame.minY - 4
    }

    private func waitForNativeGeometry(_ phase: String,
                                       beforeRead: (() -> Bool)? = nil,
                                       matching condition: @escaping (NativeGeometry) -> Bool) -> XCTWaiter.Result {
        // CI 47017217984: a partial AX draft and a transitional WK frame each
        // triggered expensive live-element debug descriptions inside a 10s wait.
        // Poll one fresh tree with no live predicate object; keep the same deadline
        // and record only values actually observed by this waiter, without repair.
        let started = Date()
        var samples: [String] = []
        var count = 0
        var readErrors = 0
        var lastReadError: String?
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            if let beforeRead, !beforeRead() { return false }
            // CI 47053914315: the line-2 snapshot was interrupted at the
            // waiter's deadline. Keep that failed observation in the receipt;
            // do not abort inside the predicate before its result is attached.
            guard let geometry = self.nativeGeometry(onReadError: { error in
                readErrors += 1
                lastReadError = "t=\(Date().timeIntervalSince(started)); \(error)"
            }) else { return false }
            count += 1
            if samples.count < 16 {
                let value = geometry.element(.textView, "Website reading draft")?.value as? String
                samples.append("t=\(Date().timeIntervalSince(started)); app=\(geometry.appFrame); "
                    + "WK=\(String(describing: geometry.web?.frame)); draft=\(value.debugDescription)")
            }
            return condition(geometry)
        }, object: nil)
        let result = XCTWaiter.wait(for: [expectation], timeout: 10)
        let attachment = XCTAttachment(string: "result=\(result); observations=\(count); omitted=\(count - samples.count); "
            + "readErrors=\(readErrors); lastReadError=\(lastReadError ?? "none")\n"
            + samples.joined(separator: "\n"))
        attachment.name = "reading-native-" + phase; attachment.lifetime = .keepAlways; add(attachment)
        return result
    }

    private func nativeGeometry(onReadError: ((Error) -> Void)? = nil) -> NativeGeometry? {
        // CI 47005336896: repeated remote frame/exists queries exhausted the
        // 10s geometry waiter. Read one AX tree per observation, never reuse it
        // across an action. Hittability still uses the real XCUIElement above.
        do { return NativeGeometry(try app.snapshot()) }
        catch {
            if let onReadError {
                onReadError(error)
            } else {
                // Outside a bounded observation, retain the immediate failure.
                XCTFail("Unable to read native AX geometry: \(error)")
            }
            return nil
        }
    }

    private struct NativeGeometry {
        let appFrame: CGRect
        let receiptPrefix: String?
        let web: XCUIElementSnapshot?
        let keyboard: XCUIElementSnapshot?
        let keyboardObscuredFrame: CGRect?

        init(_ root: XCUIElementSnapshot) {
            appFrame = root.frame
            // CI 47070911612 returned only 512 characters here. This is a
            // correlation prefix, never a complete receipt or freshness proof.
            receiptPrefix = Self.first(in: root) {
                $0.elementType == .staticText && $0.identifier == "reading.snapshot"
            }?.value as? String
            web = Self.first(in: root) { $0.elementType == .webView && $0.identifier == "bot.webview" }
            keyboard = Self.first(in: root) { $0.elementType == .keyboard }
            // One coherent native AX tree. The key grid alone omits the iPad
            // SystemInputAssistantView (55pt in CI 47031132303). Exclude website
            // nodes so a DOM identifier cannot stand in for system occlusion.
            let frames = Self.keyboardFrames(in: root).filter { !$0.isEmpty && $0.intersects(root.frame) }
            keyboardObscuredFrame = frames.isEmpty ? nil : frames.reduce(CGRect.null) { $0.union($1) }.intersection(root.frame)
        }

        var visibleWebFrame: CGRect? {
            guard let web else { return nil }
            let viewport = web.frame.intersection(appFrame)
            guard let obscured = keyboardObscuredFrame, !obscured.isNull else { return viewport }
            // These cases use a docked software keyboard. Conservatively exclude
            // its entire vertical band, including the native accessory toolbar.
            return viewport.intersection(CGRect(x: appFrame.minX, y: appFrame.minY, width: appFrame.width,
                height: max(0, obscured.minY - appFrame.minY)))
        }

        func element(_ type: XCUIElement.ElementType, _ label: String) -> XCUIElementSnapshot? {
            guard let web else { return nil }
            return Self.first(in: web) { $0.elementType == type && $0.label == label }
        }

        func fullyVisible(_ type: XCUIElement.ElementType, _ label: String) -> Bool {
            guard let viewport = visibleWebFrame, let element = element(type, label) else { return false }
            let frame = element.frame
            return frame.width > 0 && frame.height > 0 && !viewport.isEmpty
                && viewport.insetBy(dx: -2, dy: -2).contains(frame)
        }

        private static func keyboardFrames(in root: XCUIElementSnapshot) -> [CGRect] {
            guard root.elementType != .webView else { return [] }
            let own = root.elementType == .keyboard || ["inputView", "SystemInputAssistantView"].contains(root.identifier)
            return (own ? [root.frame] : []) + root.children.flatMap { keyboardFrames(in: $0) }
        }

        private static func first(in root: XCUIElementSnapshot,
                                  matching predicate: (XCUIElementSnapshot) -> Bool) -> XCUIElementSnapshot? {
            if predicate(root) { return root }
            for child in root.children {
                if let found = first(in: child, matching: predicate) { return found }
            }
            return nil
        }
    }

    private func assertHeld(_ current: Snapshot, against previous: Snapshot, tolerance: Double = 4) {
        XCTAssertEqual(current.nativeOffsetY, previous.nativeOffsetY, accuracy: tolerance)
        XCTAssertEqual(current.scrollY, previous.scrollY, accuracy: tolerance)
        XCTAssertGreaterThan(current.firstCodeLine, 0, "Must still be reading the long code, not either end")
        // The first wholly visible line may change at an edge by one line;
        // the native/DOM offsets above independently bound actual movement.
        XCTAssertLessThanOrEqual(abs(current.firstCodeLine - previous.firstCodeLine), 1)
    }

    private func assertDocument(_ current: Snapshot, equals previous: Snapshot, draft expected: String) {
        XCTAssertEqual(current.documentIdentity, previous.documentIdentity, "No DOM reconstruction or reload")
        XCTAssertEqual(current.webIdentity, previous.webIdentity, "Keep the same actual WKWebView")
        XCTAssertEqual(current.draft, expected)
        XCTAssertEqual(current.native?.element(.textView, "Website reading draft")?.value as? String,
                       expected, "Also read the actual native AX textarea value")
        XCTAssertEqual(current.codeLines, 200)
    }

    private func snapshot(_ phase: String, requiring nativeCondition: ((NativeGeometry) -> Bool)? = nil) throws -> Snapshot {
        let receipt = app.staticTexts["reading.snapshot"].firstMatch
        let previous = try XCTUnwrap(receipt.value as? String)
        let previousSequence = previous == "READING_UNREAD" ? 0
            : try JSONDecoder().decode(Snapshot.self, from: Data(previous.utf8)).sequence
        app.buttons["reading.readState"].tap()
        var observation: NativeGeometry?
        var fullValue: String?
        var decoded: Snapshot?
        var receiptStatus = "No complete fresh receipt observed"
        let completed = waitForNativeGeometry("snapshot-" + phase, beforeRead: {
            fullValue = nil; decoded = nil
            guard let value = receipt.value as? String, value != previous else {
                receiptStatus = "Live receipt has not changed"; return false
            }
            do {
                let candidate = try JSONDecoder().decode(Snapshot.self, from: Data(value.utf8))
                guard candidate.sequence > previousSequence else {
                    receiptStatus = "Sequence \(candidate.sequence) is not newer than \(previousSequence)"; return false
                }
                fullValue = value; decoded = candidate
                return true
            } catch {
                receiptStatus = "Incomplete/invalid live receipt (\(value.count) chars): \(error)\n\(value)"
                return false
            }
        }) { native in
            // Full live reads bracket this tree. A changing receipt is only
            // re-observed inside the same 10s wait; Read state is never re-tapped.
            guard let value = fullValue, let prefix = native.receiptPrefix,
                  !prefix.isEmpty, value.hasPrefix(prefix) else {
                receiptStatus = "Full live receipt and native AX prefix disagree"
                return false
            }
            // Keep every required geometry and real hittability condition inside
            // this observation; no previous phase's tree can satisfy them.
            if let nativeCondition, !nativeCondition(native) {
                receiptStatus = "Fresh receipt observed; required native geometry/hittability is not ready"
                return false
            }
            guard receipt.value as? String == value else {
                receiptStatus = "Live receipt changed across the native tree/hittability reads"
                return false
            }
            observation = native
            receiptStatus = "Stable full receipt: sequence \(decoded?.sequence ?? 0), previous \(previousSequence), "
                + "chars \(value.count), native prefix chars \(prefix.count)"
            return true
        }
        let correlation = XCTAttachment(string: receiptStatus)
        correlation.name = "reading-receipt-" + phase; correlation.lifetime = .keepAlways; add(correlation)
        XCTAssertEqual(completed, .completed, "A fresh passive native/DOM snapshot is required: \(receiptStatus)")
        let native = try XCTUnwrap(observation)
        let value = try XCTUnwrap(fullValue)
        let webFrame = try XCTUnwrap(native.web).frame
        let draftFrame = try XCTUnwrap(native.element(.textView, "Website reading draft")).frame
        let latestFrame = try XCTUnwrap(native.element(.button, "Return to latest")).frame
        let geometry = "\nWK=\(webFrame); draft=\(draftFrame); latestControl=\(latestFrame)"
            + "; keyboardVisible=\(native.keyboard != nil); keyboard=\(native.keyboard?.frame ?? .zero)"
            + "; keyboardOcclusion=\(String(describing: native.keyboardObscuredFrame)); readableViewport=\(String(describing: native.visibleWebFrame))"
        let attachment = XCTAttachment(string: value + geometry)
        attachment.name = "reading-" + phase; attachment.lifetime = .keepAlways; add(attachment)
        var result = try XCTUnwrap(decoded)
        result.native = native
        XCTAssertTrue(result.attached)
        XCTAssertFalse(result.persistent)
        XCTAssertEqual(result.origin, "https://reading-" + namespace.uuidString.lowercased() + ".example.invalid")
        XCTAssertNotNil(UUID(uuidString: result.documentIdentity))
        XCTAssertGreaterThan(result.sequence, 0)
        return result
    }

    private func tapPage(_ label: String) throws {
        let geometry = try ready(.button, named: label)
        try touchPage(label, in: geometry)
    }

    // Only immediately after a fresh ready()/snapshot(requiring:) observation
    // of this control. No action may occur between that observation and touch.
    private func touchPage(_ label: String, in geometry: NativeGeometry) throws {
        let control = try XCTUnwrap(geometry.element(.button, label))
        XCTAssertTrue(control.isEnabled)
        XCTAssertTrue(geometry.fullyVisible(.button, label), "Never let XCUI auto-scroll an offscreen page control")
        let frame = control.frame
        let touch = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
            dx: frame.midX - geometry.appFrame.minX, dy: frame.midY - geometry.appFrame.minY))
        let point = touch.screenPoint
        XCTAssertTrue(frame.insetBy(dx: 1, dy: 1).contains(point)
                      && geometry.visibleWebFrame?.contains(point) == true,
                      "The actual page touch must stay inside the fully visible, hittable control")
        touch.tap()
    }

    @discardableResult
    private func ready(_ type: XCUIElement.ElementType, named label: String) throws -> NativeGeometry {
        var observation: NativeGeometry?
        let result = waitForNativeGeometry("ready-" + label) { geometry in
            guard let element = geometry.element(type, label), element.isEnabled,
                  geometry.fullyVisible(type, label) else { return false }
            // CI 47070911612 failed resolving a nested web.buttons handle while
            // the control was onscreen. First establish WK membership/geometry,
            // then resolve a fresh app-root query for real native hittability.
            guard self.app.descendants(matching: type)[label].firstMatch.isHittable else { return false }
            observation = geometry
            return true
        }
        XCTAssertEqual(result, .completed, "Expected visible, enabled control: \(label)")
        return try XCTUnwrap(observation)
    }

    private func expect(_ message: String, condition: @escaping () -> Bool) {
        // The closure captures its queries. A live app predicate object adds
        // remote debug-description work on unsuccessful observations.
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed, message)
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    private struct Snapshot: Decodable {
        let documentIdentity: String, webIdentity: String, origin: String, draft: String
        let messages: Int, codeLines: Int, firstCodeLine: Int, tailTaps: Int
        let hiddenEvents: Int, visibleEvents: Int, sequence: Int
        let nativeOffsetY: Double, nativeContentHeight: Double, nativeWidth: Double, nativeHeight: Double, scrollY: Double
        let focused: Bool, attached: Bool, persistent: Bool, isPad: Bool
        // Independent native AX evidence from this observation only. Never
        // decoded from fixture JSON or reused to prove state after an action.
        var native: NativeGeometry? = nil

        private enum CodingKeys: String, CodingKey {
            case documentIdentity, webIdentity, origin, draft
            case messages, codeLines, firstCodeLine, tailTaps, hiddenEvents, visibleEvents, sequence
            case nativeOffsetY, nativeContentHeight, nativeWidth, nativeHeight, scrollY
            case focused, attached, persistent, isPad
        }
    }
}
