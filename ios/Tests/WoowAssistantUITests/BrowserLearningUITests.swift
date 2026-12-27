import UIKit
import XCTest
import CoreGraphics

/// Fixture transport and local HTML only; the WKWebView, research runner, review
/// UI and encrypted persistence are real. Never launch a live model or use a key
/// from the environment. Each test owns an isolated defaults/Keychain namespace.
final class BrowserLearningUITests: XCTestCase {
    private var app = XCUIApplication()
    private let namespace = UUID().uuidString
    private let fixtureURL = "https://research.example.invalid/start"
    private let goal = "Read alpha, beta, gamma, delta and epsilon; summarize WOOW_WEB_GUIDE with sources."

    override func setUpWithError() throws {
        continueAfterFailure = false
        // This one end-to-end case drives model setup, real WK research, manual
        // skill approval, a relaunch, and route replay. On iOS 26 it reached
        // the final replay assertions at 265s, after the old 240s case limit
        // had already failed it. The ui-learning job caps cases at 300s; keep
        // every other case at 240s and all individual wait bounds unchanged.
        let researchReplayCase = " testWebsiteResearchCreatesPendingSkillAndManualApprovalSurvivesRelaunch]"
        // Removing the model settings mid-research ran past 240 s on iPad (run
        // 43606357170) and on the large simulator (run 43628091777), and the
        // iPad simulator is slower in general, so those get 300 s too.
        let removingSettingsCase = " testRemovingModelSettingsCancelsResearchAndPreservesGoalWithoutLearning]"
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        // On a slow iPad simulator the removing case ran past 300 s too (run
        // 43669040242); the ui-learning job now caps cases at 420 s.
        executionTimeAllowance = pad && name.hasSuffix(removingSettingsCase) ? 420
            : name.hasSuffix(researchReplayCase) || name.hasSuffix(removingSettingsCase) || pad ? 300 : 240
    }

    override func tearDownWithError() throws {
        if let testRun, testRun.failureCount > 0 {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "browser-learning-fixture-failure"
            attachment.lifetime = .keepAlways
            add(attachment)
            // This suite launches only local HTML and dummy model settings.
            // Preserve the actual AX child tree on failure, not live page data.
            let accessibility = XCTAttachment(string: app.debugDescription)
            accessibility.name = "browser-learning-fixture-ax-tree"
            accessibility.lifetime = .keepAlways
            add(accessibility)
        }
        app.terminate()
    }

    func testWebsiteResearchCreatesPendingSkillAndManualApprovalSurvivesRelaunch() {
        launch()
        configureModel()
        openFixture()
        waitFor(fixtureHeading, predicate: "exists == true")
        enterGoal()
        // The modal sheet owns accessibility focus, but the real WKWebView
        // remains mounted and must still execute all five navigations below.
        // Assert the real DOM child is hidden, not that its WebView container
        // vanishes: iOS 18 still exposed that root in the previous fixture run.
        waitFor(fixtureHeading, predicate: "exists == false")
        let start = app.buttons["browser.start"]
        XCTAssertTrue(start.isEnabled)
        start.tap()
        // Re-enabled only after research AND the separate learning pipeline end.
        // Errors also re-enable it, so require an answer, a learning result and a
        // persisted pending draft below; the button alone is never success.
        waitFor(start, predicate: "exists == true AND enabled == true", timeout: 45)
        let answer = app.staticTexts["browser.answer"]
        reveal(answer)
        XCTAssertEqual(answer.label, "WOOW_WEB_GUIDE: five sections reviewed.")
        let learning = app.staticTexts["browser.learning"]
        // SE's AX row extends 3.5pt below the screen even though both lines of
        // text are visible. Read the full static label; this never taps the row.
        revealLearningElement(learning, in: app, visibility: .readableText)
        XCTAssertEqual(learning.label, "已判定任務完成；技能草稿已加入待確認，核准後才能使用。")
        XCTAssertFalse(fixtureHeading.exists, "Background DOM content must stay outside the modal accessibility tree.")
        tap("browser.research.close")
        waitFor(fixtureHeading, predicate: "exists == true")
        XCTAssertFalse(app.staticTexts["browser.error"].exists)
        XCTAssertEqual(app.buttons["browser.addressPill"].value as? String,
                       "https://research.example.invalid/epsilon")

        openMemory()
        select("skills")
        XCTAssertTrue(app.staticTexts["skills.empty"].waitForExistence(timeout: 5),
                      "Learning must not install or approve its own draft.")
        select("pending")
        let draft = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "skills.draft.")).firstMatch
        reveal(draft)
        let name = String(draft.identifier.dropFirst("skills.draft.".count))
        XCTAssertEqual(name, "website-research")
        XCTAssertFalse(app.buttons["skills.item.\(name)"].exists)
        tap("skills.draftFullText.\(name)", scroll: true)
        let document = app.staticTexts["skills.draftDocument.\(name)"]
        XCTAssertTrue(document.waitForExistence(timeout: 5))
        let reviewedMarkdown = document.label
        XCTAssertFalse(reviewedMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        tap("skills.draftFullText.\(name)", scroll: true)
        tap("skills.approve.\(name)", scroll: true)
        XCTAssertTrue(app.staticTexts["memory.pending.empty"].waitForExistence(timeout: 5))
        assertNoMemoryProblem(in: app)
        select("skills")
        assertTrialSkill(name)

        launch(reset: false)
        assertChatModelConfigured(true, in: app)
        openMemory()
        select("skills")
        assertTrialSkill(name)
        tap("skills.item.\(name)", scroll: true)
        tap("skills.action.fullText")
        let persistedDocument = app.staticTexts["skills.document.\(name)"]
        XCTAssertTrue(persistedDocument.waitForExistence(timeout: 5))
        XCTAssertEqual(persistedDocument.label, reviewedMarkdown,
                       "The reviewed skill must survive encrypted persistence unchanged.")
        tap("skills.item.\(name)", scroll: true)
        tap("skills.action.fullText")
        select("pending")
        XCTAssertTrue(app.staticTexts["memory.pending.empty"].waitForExistence(timeout: 5))

        // Like the Play build, research keeps a saved route and proposes no
        // website notes; Memory › Saved data shows the route count.
        let routes = app.buttons["memory.routes"]
        reveal(routes)
        XCTAssertTrue(routes.label.contains("1 條"), routes.label)
    }

    func testUnconfiguredResearchLearnsNothingAndLeavingClosesThePage() {
        launch()
        openFixture()
        enterGoal()
        XCTAssertFalse(app.buttons["browser.start"].isEnabled)
        XCTAssertFalse(app.staticTexts["browser.answer"].exists)
        XCTAssertFalse(app.staticTexts["browser.learning"].exists)
        tap("browser.research.close")
        navigateMikaSection("chat", in: app)
        assertChatModelConfigured(false, in: app)
        // Like the Play build, leaving the browser closes the page (nothing was
        // running), so coming back shows the start page.
        navigateMikaSection("browser", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["browser.start"].waitForExistence(timeout: 10))
        waitForLabel(app.staticTexts["browser.status"], "輸入網址開始瀏覽")
        XCTAssertFalse(app.buttons["browser.addressPill"].exists)
        XCTAssertFalse(app.buttons["browser.research"].exists, "Q12: research is offered on a page, not on the start page")
        XCTAssertFalse(app.staticTexts["browser.answer"].exists)
        XCTAssertFalse(app.staticTexts["browser.learning"].exists)

        // Without a model nothing is learned: no memory and no saved route.
        openMemory()
        XCTAssertTrue(app.staticTexts["memory.empty"].exists)
        let routes = app.buttons["memory.routes"]
        reveal(routes)
        XCTAssertTrue(routes.label.contains("0 條"), routes.label)
    }

    func testRemovingModelSettingsCancelsResearchAndPreservesGoalWithoutLearning() {
        launch()
        configureModel()
        openFixture()
        let waitingGoal = "[fixture:wait] Review WOOW_WEB_GUIDE before answering."
        enterGoal(waitingGoal)
        XCTAssertTrue(app.buttons["browser.start"].isEnabled)
        tap("browser.start")
        waitForLabel(app.staticTexts["browser.task.status"], "正在研究網站…")
        XCTAssertTrue(app.buttons["browser.task.cancel"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["browser.start"].isEnabled)
        // A source URL appears only after the real WK inspection was recorded.
        // The fixture then waits cancellably; do not wait for its 60-second delay.
        XCTAssertTrue(app.staticTexts[fixtureURL].waitForExistence(timeout: 10))
        tap("browser.research.close")
        navigateMikaSection("settings", in: app)
        openModelSettings(in: app)
        // Like the Play build, a provider is removed with its key from its own page.
        deleteModelProvider("model.example.invalid", in: app)
        XCTAssertTrue(app.buttons["models.role.main"].label.contains("未設定"))
        // Android: deleting a provider says nothing (Q7).
        XCTAssertFalse(app.staticTexts["settings.notice"].exists)
        XCTAssertFalse(app.staticTexts["settings.error"].exists)
        returnFromModelSettings(in: app)

        let stopped = "已停止；已取得的內容與草稿保留"
        // The page was still running research when the browser was left, so it
        // was kept rather than closed: it shows the stop.
        navigateMikaSection("browser", in: app)
        waitForLabel(app.staticTexts["browser.status"], stopped)
        XCTAssertFalse(app.buttons["browser.cancel"].exists)
        XCTAssertEqual(app.buttons["browser.addressPill"].value as? String, fixtureURL)
        tap("browser.research")
        waitForLabel(app.staticTexts["browser.task.status"], stopped)
        XCTAssertEqual(goalField.value as? String, waitingGoal)
        XCTAssertTrue(goalField.isEnabled)
        XCTAssertFalse(app.buttons["browser.start"].isEnabled)
        XCTAssertFalse(app.buttons["browser.task.cancel"].exists)
        XCTAssertFalse(app.staticTexts["browser.answer"].exists)
        XCTAssertFalse(app.staticTexts["browser.learning"].exists)
        tap("browser.research.close")

        openMemory()
        XCTAssertTrue(app.staticTexts["memory.empty"].exists)
        select("skills")
        XCTAssertTrue(app.staticTexts["skills.empty"].waitForExistence(timeout: 5))
        select("pending")
        XCTAssertTrue(app.staticTexts["memory.pending.empty"].waitForExistence(timeout: 5))
        // Website notes are gone; Saved data now ends with the saved routes row.
        let routes = app.buttons["memory.routes"]
        reveal(routes)
        XCTAssertTrue(routes.label.contains("記住的操作路線"), routes.label)
        assertNoMemoryProblem(in: app)

        // The stopped research no longer held the page when Memory opened, so,
        // like Play, leaving closed it: coming back shows the start page, and
        // neither a stale reply nor a learning result appears.
        navigateMikaSection("browser", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["browser.start"].waitForExistence(timeout: 10))
        waitForLabel(app.staticTexts["browser.status"], "輸入網址開始瀏覽")
        XCTAssertFalse(app.buttons["browser.research"].exists, "Q12: research is offered on a page, not on the start page")
        XCTAssertFalse(app.staticTexts["browser.answer"].exists)
        XCTAssertFalse(app.staticTexts["browser.learning"].exists)
    }

    private func launch(reset: Bool = true) {
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-UITestMode", "-UITestNamespace", namespace, "-WoowSkipOnboarding",
                               // 研究此網站 sits under a page only while 問這一頁 is off (Q12); it is on in the App Store
                               // app (F2).
                               "-UITestDisableAskThisPage"]
        if reset { app.launchArguments.append("-UITestResetStorage") }
        app.launch()
        enterChat(in: app)
        XCTAssertTrue(app.staticTexts["uitest.banner"].exists)
    }

    private func configureModel() {
        navigateMikaSection("settings", in: app)
        openModelSettings(in: app)
        enableManualModelField(in: app)
        enter("https://model.example.invalid/v1\n", into: app.textFields["settings.baseURL"])
        let model = app.textFields["settings.model"]
        reveal(model)
        enter("fixture-typed\n", into: model)
        let key = app.secureTextFields["settings.apiKey"]
        reveal(key)
        enter("fixture-only-not-a-real-key\n", into: key)
        tap("setup.test", scroll: true)
        agreeToModelConsent(in: app)
        // Android: a save whose test passed says nothing; the form folds (Q7).
        XCTAssertTrue(app.buttons["setup.test"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["settings.notice"].exists)
        XCTAssertFalse(app.staticTexts["settings.error"].exists)
        returnFromModelSettings(in: app)
    }

    private func openFixture() {
        navigateMikaSection("browser", in: app)
        // iOS 26's failed transition snapshot contained no AX children; the
        // failure screenshot and final AX both showed this exact initial state.
        // Use XCTest's existence polling before reading the label, with the
        // same five-second bound as the previous compound predicate.
        let initialStatus = app.staticTexts["browser.status"]
        XCTAssertTrue(initialStatus.waitForExistence(timeout: 5))
        XCTAssertEqual(initialStatus.label, "輸入網址開始瀏覽")
        XCTAssertFalse(app.buttons["browser.research"].exists, "Q12: research is offered on a page, not on the start page")
        // DEBUG startup removes website data asynchronously. The failed Large
        // event-dispatch snapshot showed this field present but Disabled.
        // Wait for that reset to finish before the single tap and submission.
        let address = app.textFields["browser.address"]
        waitFor(address, predicate: "exists == true AND enabled == true AND hittable == true", timeout: 30)
        // Return submits the address exactly once through BrowserView.onSubmit.
        enter(fixtureURL + "\n", into: address)
        // Recorded iOS 18 WebContent startup alone took 57.481s. This remains
        // a bounded wait for real page readiness, not a fixed sleep or a retry.
        waitForLabel(app.staticTexts["browser.status"], "頁面已載入", timeout: 75)
        XCTAssertFalse(app.staticTexts["browser.error"].exists)
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["browser.research"].isEnabled)
    }

    // Every real fixture page, including /start and /epsilon, has this h1.
    // Scope to WebKit descendants so a native sheet label cannot satisfy it.
    private var fixtureHeading: XCUIElement {
        app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Website guide")).firstMatch
    }

    private var goalField: XCUIElement {
        // SwiftUI's multiline TextField is a TextView on some iOS versions.
        let textView = app.textViews["browser.goal"]
        return textView.exists ? textView : app.textFields["browser.goal"]
    }

    private func enterGoal(_ value: String? = nil) {
        let text = value ?? goal
        tap("browser.research")
        XCTAssertTrue(app.buttons["browser.start"].waitForExistence(timeout: 5))
        enter(text, into: goalField)
        assertKeyboardDoneIsUsable("browser.goal.done", in: app)
        tap("browser.goal.done")
        // SE 74's video shows dismissal at 53.280s, before the 54.12s
        // predicate check; its exists query retried until the waiter expired.
        // Retain five seconds and the exact goal check below. Never tap Done
        // again. Xcode's API introduction alone is not iOS 17 runtime proof;
        // keep that runtime on established XCTest polling of a fresh query.
        if #available(iOS 18.0, *) {
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        } else {
            let keyboardAbsent = XCTNSPredicateExpectation(
                predicate: NSPredicate { [self] _, _ in app.keyboards.count == 0 }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [keyboardAbsent], timeout: 5), .completed)
        }
        XCTAssertFalse(app.buttons["browser.goal.done"].exists, "Done clears the goal field's focus")
        reveal(app.buttons["browser.start"])
        XCTAssertEqual(goalField.value as? String, text)
    }

    private func openMemory() {
        navigateMikaSection("memory", in: app)
        XCTAssertTrue(app.staticTexts["memory.status"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["memory.setAside"].exists)
    }

    private func select(_ segment: String) {
        tap("memory.segment.\(segment)")
        XCTAssertEqual(app.buttons["memory.segment.\(segment)"].value as? String, "已選取")
    }

    private func assertTrialSkill(_ name: String) {
        let item = app.buttons["skills.item.\(name)"]
        reveal(item)
        XCTAssertTrue(item.label.contains("試用中"))
        let enabled = app.switches["skills.enabled.\(name)"]
        reveal(enabled)
        XCTAssertEqual(enabled.value as? String, "1")
        assertNoMemoryProblem(in: app)
    }

    private func enter(_ text: String, into field: XCUIElement) {
        // SE's website.note lookup failed to resolve the TextField visible in
        // the recording and final AX. Use native existence polling
        // before asking for hittability, within the same five-second budget.
        let deadline = Date().addingTimeInterval(5)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        if !field.isHittable {
            waitFor(field, predicate: "hittable == true", timeout: max(0, deadline.timeIntervalSinceNow))
        }
        // Read the type before typing: a submitted address folds back into the
        // page's address pill (like Play), so that field is gone afterwards.
        let isTextView = field.elementType == .textView
        if isTextView {
            // iOS 17 AX/screenshot confirms an unobscured multiline goal
            // editor, but element.tap() did not focus it. Target the visible
            // text area within the actual element, then require the keyboard.
            reveal(field)
            XCTAssertTrue(field.isHittable)
            XCTAssertFalse(field.frame.isEmpty)
            XCTAssertTrue(app.frame.contains(field.frame))
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        } else { field.tap() }
        field.typeText(text)
        if isTextView { XCTAssertEqual(field.value as? String, text) }
    }

    private func tap(_ identifier: String, scroll: Bool = false,
                     file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[identifier]
        if scroll { reveal(button) }
        else {
            // SE 74's initial settings button was visible throughout, but the
            // compound predicate produced only an unresolved AX query chain.
            // Native existence polling avoids that nested exists retry. Share
            // the original five-second budget with the hittability check.
            let deadline = Date().addingTimeInterval(5)
            XCTAssertTrue(button.waitForExistence(timeout: 5), file: file, line: line)
            if !button.isHittable {
                waitFor(button, predicate: "hittable == true",
                        timeout: max(0, deadline.timeIntervalSinceNow), file: file, line: line)
            }
        }
        button.tap()
    }

    private func reveal(_ element: XCUIElement) {
        revealLearningElement(element, in: app)
    }

    private func waitFor(_ element: XCUIElement, predicate: String, timeout: TimeInterval = 5,
                         file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: predicate), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, file: file, line: line)
    }

    private func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 5,
                              file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label == %@", label), object: element)
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        if result != .completed, element.exists, element.identifier == "browser.status" {
            // AX debugDescription truncates the load counters. Capture the
            // native diagnostic value before assertion reporting/teardown can
            // take another snapshot after the delayed document finally loads.
            let attachment = XCTAttachment(string: "label=\(element.label)\nload=\(element.value as? String ?? "unavailable")")
            attachment.name = "browser-load-at-wait-deadline"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertEqual(result, .completed, file: file, line: line)
    }
}
