import XCTest
import CoreGraphics

// Local fixture UI only. Unique namespaces isolate the encrypted learning vault,
// model defaults and Keychain. These tests never launch a live model or MCP request.
final class MemoryUITests: XCTestCase {
    private var app = XCUIApplication()
    private let namespace = UUID().uuidString

    override func setUpWithError() throws {
        continueAfterFailure = false
        // iPhone SE on iOS 18.5 needs about 70 s just to configure the model, so the
        // two-step clear case ran out of a 180 s allowance one relaunch from the end.
        // The iPad simulator is slower still (the edit, pin and delete case ran past
        // 240 s there, run 43606357170), and on iPhone 17 (iOS 26.2, run 43669040242)
        // the two-step clear case did too, so every case gets the 300 s maximum.
        executionTimeAllowance = 300
    }

    override func tearDownWithError() throws {
        if let testRun, testRun.failureCount > 0 {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "memory-fixture-failure-AX"
            tree.lifetime = .keepAlways
            add(tree)
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "memory-fixture-failure"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app.terminate()
    }

    /// Android's MemoryScreen: search opens from the header and closing it drops
    /// the filter; the empty and not-found notes and switch order follow Play.
    func testMemoryHomeSearchAndSwitchOrder() {
        launch()
        openMemory()
        let empty = app.staticTexts["memory.empty"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        XCTAssertEqual(empty.label, "還沒有記住的事")
        XCTAssertFalse(app.textFields["memory.search"].exists)
        XCTAssertEqual(app.buttons["memory.add"].firstMatch.label, "手寫一條")

        tap("memory.search.toggle")
        let search = app.textFields["memory.search"].firstMatch
        enter(" \n", into: search)
        XCTAssertEqual(search.value as? String, " ", "The regression uses an actual whitespace query")
        XCTAssertEqual(empty.label, "還沒有記住的事")
        select("pending")
        XCTAssertEqual(app.staticTexts["memory.pending.empty"].firstMatch.label, "沒有等你確認的東西")
        select("memories")
        tap("memory.search.toggle")
        tap("memory.search.toggle")
        enter("no matching fixture\n", into: app.textFields["memory.search"].firstMatch)
        XCTAssertEqual(empty.label, "沒有找到")
        tap("memory.search.toggle")
        XCTAssertFalse(app.textFields["memory.search"].exists)
        XCTAssertEqual(empty.label, "還沒有記住的事", "Closing search clears the active filter")

        let switches = ["useMemory", "autoRemember", "learnSkills"].map {
            app.switches["memory.toggle.\($0)"].firstMatch
        }
        reveal(switches[2])
        XCTAssertTrue(switches.allSatisfy { $0.exists && $0.isEnabled })
        XCTAssertLessThan(switches[0].frame.midY, switches[1].frame.midY)
        XCTAssertLessThan(switches[1].frame.midY, switches[2].frame.midY)
    }

    func testSegmentsAndPreferencePersistence() {
        launch()
        openMemory()
        XCTAssertTrue(app.staticTexts["memory.empty"].firstMatch.exists)
        select("skills")
        XCTAssertTrue(app.staticTexts["skills.empty"].firstMatch.exists)
        select("pending")
        XCTAssertTrue(app.staticTexts["memory.pending.empty"].firstMatch.exists)
        let routes = app.buttons["memory.routes"].firstMatch
        reveal(routes)
        XCTAssertTrue(routes.label.contains("0 條"), "Play's Saved data lists saved routes with their count.")
        select("memories")
        for name in ["useMemory", "autoRemember", "learnSkills"] {
            let toggle = app.switches["memory.toggle.\(name)"].firstMatch
            reveal(toggle)
            XCTAssertEqual(toggle.value as? String, "1")
            setSwitch(toggle, value: "0")
        }
        launch(reset: false)
        openMemory()
        for name in ["useMemory", "autoRemember", "learnSkills"] {
            let toggle = app.switches["memory.toggle.\(name)"].firstMatch
            reveal(toggle)
            XCTAssertEqual(toggle.value as? String, "0")
        }
        // The woow.27 page places saved data beneath the switches.
        let savedData = app.buttons["memory.manageWebsites"].firstMatch
        reveal(savedData)
        XCTAssertTrue(savedData.exists)
    }

    func testBrowserOpenedFromMemoryReturnsHereAndDrawerRemainsReachable() {
        launch()
        openMemory()
        // Like Play's 網站登入 row, it counts the sites signed in to (none yet).
        let signIns = app.buttons["memory.manageWebsites"].firstMatch
        reveal(signIns)
        XCTAssertTrue(signIns.label.contains("0 個"), signIns.label)
        tap("memory.manageWebsites", scroll: true)
        // The current page pushes Website sign-ins within Memory.
        let signInsBar = app.navigationBars["網站登入"]
        XCTAssertTrue(signInsBar.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["signIns.empty"].waitForExistence(timeout: 30))
        signInsBar.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["memory.status"].waitForExistence(timeout: 10))

        tap("memory.manageWebsites", scroll: true)
        XCTAssertTrue(signInsBar.waitForExistence(timeout: 10))
        signInsBar.buttons.firstMatch.tap()
        navigateMikaSection("settings", in: app)
        XCTAssertTrue(app.staticTexts["settings.status"].waitForExistence(timeout: 10))
        navigateMikaSection("browser", in: app)
        XCTAssertEqual(app.buttons["section.back"].label, "返回")
    }

    func testOversizedMemoryIsRejectedAndCorrectedTextPersists() {
        launch()
        openMemory()
        tap("memory.add", scroll: true)
        XCTAssertTrue(app.buttons["memory.editor.save"].firstMatch.isEnabled)
        let invalid = String(repeating: "a", count: 201)
        let content = app.descendants(matching: .any)["memory.editor.content"].firstMatch
        waitUntilHittable(content)
        content.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        // Even 50-key bursts can lose input under simulator load. Keep the
        // segments short and verify every one before exercising validation.
        // Verify every input segment; do not retry or silently repair lost input.
        var entered = ""
        for count in Array(repeating: 20, count: 10) + [1] {
            let segment = String(repeating: "a", count: count)
            content.typeText(segment)
            entered += segment
            let received = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", entered), object: content)
            let result = XCTWaiter.wait(for: [received], timeout: 5)
            let receivedCount = (content.value as? String)?.count ?? -1
            XCTAssertEqual(result, .completed,
                           "The editor must receive the exact validation input before Save (expected \(entered.count), received \(receivedCount)).")
        }
        XCTAssertEqual(content.value as? String, invalid)
        assertKeyboardDoneDismisses("memory.editor.done", in: app)
        tap("memory.editor.save")
        // The woowtechbot dialog always answers 儲存: it closes and says why nothing was saved (Android EditDialog).
        let notice = app.staticTexts["memory.notice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        tap("memory.notice.done")
        waitForAbsence(notice)
        XCTAssertFalse(memory(invalid).exists)
        tap("memory.add", scroll: true)
        let corrected = app.descendants(matching: .any)["memory.editor.content"].firstMatch
        waitUntilHittable(corrected)
        corrected.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        corrected.typeText("Prefer green tea")
        assertKeyboardDoneDismisses("memory.editor.done", in: app)
        XCTAssertEqual(corrected.value as? String, "Prefer green tea")
        reveal(app.descendants(matching: .any)["memory.editor.keywords"].firstMatch)
        enter("tea", into: app.descendants(matching: .any)["memory.editor.keywords"].firstMatch)
        assertKeyboardDoneDismisses("memory.editor.done", in: app)
        XCTAssertEqual(app.descendants(matching: .any)["memory.editor.keywords"].firstMatch.value as? String, "tea")
        saveMemoryEditor()
        XCTAssertTrue(memory("Prefer green tea").waitForExistence(timeout: 5))
        launch(reset: false)
        openMemory()
        XCTAssertTrue(memory("Prefer green tea").waitForExistence(timeout: 5))
        XCTAssertFalse(memory(invalid).exists)
    }

    func testMemoryEditPinSearchAndDeletePersist() {
        launch()
        openMemory()
        addMemory("Prefer green tea", keywords: "tea")
        memoryAction("pin")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "memory.row.")).firstMatch.label.contains("已置頂"))
        memoryAction("edit")
        replaceEditor("memory", text: "Prefer jasmine tea")
        saveMemoryEditor()
        tap("memory.search.toggle")
        enter("tea\n", into: app.textFields["memory.search"].firstMatch)
        XCTAssertTrue(memory("Prefer jasmine tea").waitForExistence(timeout: 5))
        launch(reset: false)
        openMemory()
        XCTAssertTrue(memory("Prefer jasmine tea").exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "memory.row.")).firstMatch.label.contains("已置頂"))
        memoryAction("delete")
        XCTAssertTrue(app.staticTexts["memory.empty"].firstMatch.waitForExistence(timeout: 5))
        launch(reset: false)
        openMemory()
        XCTAssertTrue(app.staticTexts["memory.empty"].firstMatch.exists)
    }

    func testProceduresRequireApprovalAndCanBeRejected() {
        launch()
        openMemory()
        addMemory("Check details before answering", procedure: true)
        XCTAssertFalse(memory("Check details before answering").exists)
        select("pending")
        XCTAssertTrue(memory("Check details before answering").exists)
        tapFirst(prefix: "memory.approve.")
        XCTAssertTrue(app.staticTexts["memory.pending.empty"].firstMatch.waitForExistence(timeout: 5))
        select("memories")
        XCTAssertTrue(memory("Check details before answering").exists)
        addMemory("Ask before changing a plan", procedure: true)
        select("pending")
        tapFirst(prefix: "memory.reject.")
        XCTAssertTrue(app.staticTexts["memory.pending.empty"].firstMatch.waitForExistence(timeout: 5))
        launch(reset: false)
        openMemory()
        XCTAssertTrue(memory("Check details before answering").exists)
        XCTAssertFalse(memory("Ask before changing a plan").exists)
    }

    func testSkillImportFailureReviewAndEnablementPersist() {
        launch(skillSwitchDiagnostics: true)
        openMemory()
        select("skills")
        tap("skills.import", scroll: true)
        enter("not a skill document", into: app.descendants(matching: .any)["skills.editor.markdown"].firstMatch)
        tap("skills.editor.save")
        XCTAssertTrue(app.staticTexts["skills.editor.error"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.descendants(matching: .any)["skills.editor.markdown"].firstMatch.value as? String, "not a skill document")
        replaceEditor("skills", text: markdown(version: "VersionOne"))
        assertKeyboardDoneDismisses("skills.editor.done", in: app)
        XCTAssertEqual(app.descendants(matching: .any)["skills.editor.markdown"].firstMatch.value as? String, markdown(version: "VersionOne"))
        saveSkillEditor()
        let notice = app.staticTexts["memory.notice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertTrue(notice.label.contains("已匯入"))
        tap("memory.notice.done")
        waitForAbsence(notice)
        select("pending")
        XCTAssertTrue(app.buttons["skills.draft.notes-test"].firstMatch.exists)
        select("skills")
        XCTAssertTrue(app.staticTexts["skills.empty"].firstMatch.exists)
        select("pending")
        tap("skills.edit.notes-test", scroll: true)
        replaceEditor("skills", text: markdown(version: "ReviewedVersion"))
        saveSkillEditor()
        // Like Android's approveSkill, saving the reviewed draft leaves the page on 待確認 (E1, d4abe56e5);
        // the approved skill is under 技能.
        XCTAssertTrue(app.buttons["skills.draft.notes-test"].firstMatch.waitForNonExistence(timeout: 5))
        select("skills")
        XCTAssertTrue(app.buttons["skills.item.notes-test"].firstMatch.waitForExistence(timeout: 5))
        let enabled = app.switches["skills.enabled.notes-test"].firstMatch
        reveal(enabled)
        setSwitch(enabled, value: "0")
        XCTAssertTrue(app.buttons["skills.item.notes-test"].firstMatch.label.contains("已停用"))
        setSwitch(enabled, value: "1")
        tap("skills.item.notes-test", scroll: true)
        let share = app.buttons["skills.action.share"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        // The action row is not the sheet's drag handle. Dismiss the native
        // sheet by tapping its dimmed backdrop, well above the sheet title.
        let sheetTitle = app.staticTexts["memory.sheet.title"].firstMatch
        XCTAssertTrue(sheetTitle.waitForExistence(timeout: 5))
        let backdrop = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        XCTAssertLessThan(backdrop.screenPoint.y, sheetTitle.frame.minY - 44,
                          "The dismissal tap must be outside the action sheet.")
        backdrop.tap()
        XCTAssertTrue(share.waitForNonExistence(timeout: 5))
        XCTAssertEqual(enabled.value as? String, "1")
        launch(reset: false)
        openMemory()
        select("skills")
        reveal(app.switches["skills.enabled.notes-test"].firstMatch)
        XCTAssertEqual(app.switches["skills.enabled.notes-test"].firstMatch.value as? String, "1")
        assertSkillText(contains: "ReviewedVersion")
    }

    func testSkillImportSaveVisibleWithinDialogWhileKeyboardOpen() {
        launch()
        openMemory()
        select("skills")
        tap("skills.import", scroll: true)
        enter("not a skill document", into: app.descendants(matching: .any)["skills.editor.markdown"].firstMatch)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        // tap checks the dialog's actual scroll viewport as well as the keyboard.
        tap("skills.editor.save")
        XCTAssertTrue(app.staticTexts["skills.editor.error"].firstMatch.waitForExistence(timeout: 5))
    }

    func testMemorySaveWithKeyboardDiagnostics() {
        launch(memorySaveDiagnostics: true)
        openMemory()
        // Preserve the same keyboard-open save path as the failing CI methods.
        // The DEBUG simulator fixture logs only the action/close/hidden counters.
        addMemory("Synthetic save diagnostic")
        XCTAssertTrue(memory("Synthetic save diagnostic").waitForExistence(timeout: 5))
    }

    func testSkillUpdateRejectionAndRollback() {
        launch()
        openMemory()
        importSkill(version: "VersionOne")
        tap("skills.approve.notes-test", scroll: true)
        importSkill(version: "RejectedVersion")
        XCTAssertTrue(app.buttons["skills.draft.notes-test"].firstMatch.exists)
        tap("skills.reject.notes-test", scroll: true)
        XCTAssertTrue(app.staticTexts["memory.pending.empty"].firstMatch.waitForExistence(timeout: 5))
        importSkill(version: "VersionTwo")
        tap("skills.approve.notes-test", scroll: true)
        select("skills")
        tap("skills.item.notes-test", scroll: true)
        tap("skills.action.restore")
        assertSkillText(contains: "VersionOne")
        launch(reset: false)
        openMemory()
        select("skills")
        assertSkillText(contains: "VersionOne")
    }

    func testInstalledSkillDeletionPersists() {
        launch()
        openMemory()
        importSkill(version: "DeleteReview")
        tap("skills.approve.notes-test", scroll: true)
        select("skills")
        let skill = app.buttons["skills.item.notes-test"].firstMatch
        XCTAssertTrue(skill.waitForExistence(timeout: 5))
        launch(reset: false)
        openMemory()
        select("skills")
        XCTAssertTrue(skill.waitForExistence(timeout: 5), "The approved skill survives a vault reload")
        tap("skills.item.notes-test", scroll: true)
        tap("skills.action.delete")
        XCTAssertTrue(app.staticTexts["skills.empty"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["skills.enabled.notes-test"].firstMatch.exists)
        launch(reset: false)
        openMemory()
        select("skills")
        XCTAssertTrue(app.staticTexts["skills.empty"].firstMatch.exists,
                      "Confirmed deletion must persist after relaunch")
    }

    func testTwoStepClearCancellationAndModelSettingsIsolation() {
        launch(configureModel: true)
        assertChatModelConfigured(true, in: app)
        openMemory()
        addMemory("Keep until both confirmations")
        XCTAssertTrue(memory("Keep until both confirmations").waitForExistence(timeout: 5),
                      "Verify the exact saved fixture before testing cancellation or deletion.")
        importSkill(version: "PendingVersion")
        tap("memory.clear", scroll: true)
        XCTAssertFalse(app.buttons["memory.clear.confirm"].firstMatch.exists)
        tap("memory.clear.cancel")
        tap("memory.clear", scroll: true)
        tap("memory.clear.continue")
        XCTAssertTrue(app.buttons["memory.clear.confirm"].firstMatch.exists)
        tap("memory.clear.cancel")
        select("memories")
        XCTAssertTrue(memory("Keep until both confirmations").exists)
        select("pending")
        XCTAssertTrue(app.buttons["skills.draft.notes-test"].firstMatch.exists)
        tap("memory.clear", scroll: true)
        tap("memory.clear.continue")
        tap("memory.clear.confirm")
        waitForAbsence(app.buttons["memory.clear.confirm"].firstMatch)
        select("memories")
        XCTAssertTrue(app.staticTexts["memory.empty"].firstMatch.exists)
        select("skills")
        let emptySkills = app.staticTexts["skills.empty"].firstMatch
        revealLearningElement(emptySkills, in: app, visibility: .readableText)
        XCTAssertTrue(emptySkills.exists)
        select("pending")
        XCTAssertTrue(app.staticTexts["memory.pending.empty"].firstMatch.exists)
        launch(reset: false)
        assertChatModelConfigured(true, in: app)
        openMemory()
        XCTAssertTrue(app.staticTexts["memory.empty"].firstMatch.exists)
    }

    private func launch(reset: Bool = true, configureModel: Bool = false, skillSwitchDiagnostics: Bool = false,
                        memorySaveDiagnostics: Bool = false) {
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode", "-UITestNamespace", namespace, "-WoowSkipOnboarding"]
        if reset { app.launchArguments.append("-UITestResetStorage") }
        if configureModel { app.launchArguments.append("-UITestTranscriptFixture") }
        if skillSwitchDiagnostics { app.launchArguments.append("-UITestSkillSwitchDiagnostics") }
        if memorySaveDiagnostics { app.launchArguments.append("-UITestMemorySaveDiagnostics") }
        app.launch()
        enterChat(in: app)
        XCTAssertTrue(app.staticTexts["uitest.banner"].firstMatch.exists)
    }

    private func openMemory() {
        navigateMikaSection("memory", in: app)
        XCTAssertTrue(app.staticTexts["memory.status"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["memory.setAside"].firstMatch.exists)
    }

    private func select(_ name: String) {
        let button = app.buttons["memory.segment.\(name)"].firstMatch
        reveal(button)
        button.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "已選取"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
    }

    private func addMemory(_ text: String, procedure: Bool = false, keywords: String? = nil) {
        tap("memory.add", scroll: true)
        if procedure {
            let kind = app.buttons["memory.kind.procedure"].firstMatch
            waitUntilHittable(kind)
            kind.tap()
        }
        let content = app.descendants(matching: .any)["memory.editor.content"].firstMatch
        waitUntilHittable(content)
        content.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        // SE's failed clear fixture saved "Keep uil both confirmations":
        // the memory survived Cancel, but the original key burst lost "nt".
        // Verify first-key focus and every subsequent bounded chunk, without
        // retries/repair or saving an unverified fixture.
        var remaining = text[...]
        var entered = ""
        while !remaining.isEmpty {
            let chunk = String(remaining.prefix(entered.isEmpty ? 1 : 16))
            content.typeText(chunk)
            entered += chunk
            remaining = remaining.dropFirst(chunk.count)
            let received = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", entered), object: content)
            XCTAssertEqual(XCTWaiter.wait(for: [received], timeout: 5), .completed,
                           "Memory editor must receive the exact fixture text before Save.")
        }
        XCTAssertEqual(content.value as? String, text)
        if let keywords {
            // The pre-split fixture supplied this keyword. Pinned retrieval
            // intentionally rejects a lone content-word hit without it.
            tap("memory.editor.done")
            waitForAbsence(app.keyboards.firstMatch)
            let field = app.descendants(matching: .any)["memory.editor.keywords"].firstMatch
            reveal(field)
            enter(keywords, into: field)
            XCTAssertEqual(field.value as? String, keywords)
        }
        saveMemoryEditor()
    }

    private func saveMemoryEditor() {
        tap("memory.editor.save")
        waitForAbsence(app.buttons["memory.editor.save"].firstMatch)
    }

    private func saveSkillEditor() {
        tap("skills.editor.save")
        waitForAbsence(app.buttons["skills.editor.save"].firstMatch)
    }

    private func importSkill(version: String) {
        select("skills")
        tap("skills.import", scroll: true)
        enter(markdown(version: version), into: app.descendants(matching: .any)["skills.editor.markdown"].firstMatch)
        saveSkillEditor()
        let notice = app.staticTexts["memory.notice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertTrue(notice.label.contains("已匯入"))
        tap("memory.notice.done")
        waitForAbsence(notice)
        select("pending")
    }

    private func assertSkillText(contains value: String) {
        tap("skills.item.notes-test", scroll: true)
        tap("skills.action.fullText")
        let document = app.staticTexts["skills.document.notes-test"].firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: 5))
        XCTAssertTrue(document.label.contains(value))
    }

    private func markdown(version: String) -> String {
        """
        ---
        name: notes-test
        description: Organize notes.
        ---
        ## Entry
        Notes.
        ## Steps
        \(version)
        ## Pitfalls
        Missing details.
        ## Success criteria
        A summary.
        ## When to stop
        Ask the user.
        """
    }

    private func memory(_ content: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "memory.item.", content)).firstMatch
    }

    private func memoryAction(_ action: String) {
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "memory.row.")).firstMatch
        reveal(row)
        row.tap()
        tap("memory.action." + action)
    }

    /// The woowtechbot dialogs have no 清空 (q7): the caret goes to the end of the text, which is then deleted.
    private func replaceEditor(_ prefix: String, text: String) {
        let id = prefix == "memory" ? "memory.editor.content" : "skills.editor.markdown"
        let editor = app.descendants(matching: .any)[id].firstMatch
        waitUntilHittable(editor)
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.98)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let current = editor.value as? String ?? ""
        editor.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 4))
        // 26e78672: the immediate AX value still held all but one character,
        // while the failure screenshot and AX later showed an empty editor
        // and disabled import. Wait for that same exact empty value; do not
        // send extra deletes or type the replacement while clearing is pending.
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", ""), object: editor)
        let clearResult = XCTWaiter.wait(for: [cleared], timeout: 15)
        XCTAssertEqual(clearResult, .completed, "The editor must receive every delete before replacement.")
        guard clearResult == .completed else { return }
        XCTAssertEqual(editor.value as? String, "")
        if prefix == "memory" {
            // 776 SE recording: clear left an empty focused editor, but one
            // synthesized 60-character/sec burst lost "er" and displaced a
            // space in "Prefer jasmine tea". Observe each native character's
            // delivery before sending the next; never retry, repair or retap.
            var entered = ""
            for character in text {
                editor.typeText(String(character))
                entered.append(character)
                let received = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "value == %@", entered), object: editor)
                let outcome = XCTWaiter.wait(for: [received], timeout: 5)
                XCTAssertEqual(outcome, .completed,
                    "Every native character must produce the exact accumulated memory text.")
                guard outcome == .completed else { return }
            }
        } else {
            editor.typeText(text)
        }
        XCTAssertEqual(editor.value as? String, text)
    }

    private func enter(_ text: String, into field: XCUIElement) {
        waitUntilHittable(field)
        field.tap()
        field.typeText(text)
    }

    private func tap(_ id: String, scroll: Bool = false) {
        let button = app.buttons[id].firstMatch
        let isEditorSave = id == "memory.editor.save" || id == "skills.editor.save"
        if isEditorSave || id.hasPrefix("memory.segment.") {
            // faf iOS 26: these fixed controls were visible in failure AX and
            // screenshots, but the extra hittability predicate timed out or
            // threw an invalid activation-point error before any tap. Check
            // actual geometry/state, then let native tap resolve its hit point.
            // Keep List controls on the existing bounded reveal path below.
            let exists = button.waitForExistence(timeout: 5)
            XCTAssertTrue(exists, "The fixed control must exist before tapping.")
            guard exists else { return }
            var viewport = app.frame
            let keyboard = app.keyboards.firstMatch
            if keyboard.exists {
                viewport.size.height = max(0, min(viewport.maxY, keyboard.frame.minY) - viewport.minY)
            }
            if isEditorSave {
                // The modal's scroll frame can end above the keyboard accessory
                // bar. A frame above the keyboard can still be clipped by it.
                // a0ba SE memory diagnostics: Save extended to y435.5, while
                // the dialog ended at y395. Native hittability accepted a tap
                // at the clipped top corner (192.5, 392.5). Reveal the complete
                // action before one tap, retaining the keyboard-open scenario.
                let containers = app.scrollViews.containing(.button, identifier: id).allElementsBoundByIndex
                    .filter { !$0.frame.isEmpty && !$0.frame.isNull && !$0.frame.isInfinite }
                guard let dialog = containers.min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
                    XCTFail("The editor must have a measurable scroll viewport."); return
                }
                viewport = viewport.intersection(dialog.frame)
                // If larger text still requires scrolling, use the dialog's own
                // edge rather than dragging inside the nested text editor.
                let keyboardWasOpen = keyboard.exists
                for _ in 0..<2 where !learningFrameIsVisible(button.frame, in: viewport, visibility: .fullyVisible) {
                    let start = dialog.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.8))
                    let end = dialog.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.3))
                    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
                    if keyboardWasOpen {
                        XCTAssertTrue(keyboard.exists, "Revealing the save action must not dismiss the keyboard.")
                        guard keyboard.exists else { return }
                    }
                    viewport = app.frame.intersection(dialog.frame)
                    if keyboard.exists {
                        viewport.size.height = max(0, min(viewport.maxY, keyboard.frame.minY) - viewport.minY)
                    }
                }
            }
            let visible = learningFrameIsVisible(button.frame, in: viewport, visibility: .fullyVisible)
            let enabled = button.isEnabled
            XCTAssertTrue(visible, "The control must be fully visible within its viewport and above the keyboard.")
            XCTAssertTrue(enabled, "The fixed control must be enabled before tapping.")
            guard visible && enabled else { return }
            button.tap()
            return
        }
        if scroll && (id == "skills.import" || id.hasPrefix("skills.rollback.")) {
            guard revealSkillButton(button, identifier: id) else { return }
        } else if scroll { reveal(button) } else { waitUntilHittable(button) }
        button.tap()
    }

    private func revealSkillButton(_ button: XCUIElement, identifier: String,
                                   file: StaticString = #filePath, line: UInt = #line) -> Bool {
        // bd1 SE alternated eight full-list slow swipes past the import row.
        // 267 passed import, but the shared full swipe skipped rollback too.
        // Speed does not bound distance: measure the gap, drag only inside the
        // uncovered List viewport, and hold before releasing to avoid inertia.
        let list = app.scrollViews.firstMatch
        waitUntilHittable(list)
        var previousTargetWasPresent = false
        var searchUp = true
        var maximumDistance: CGFloat = 120
        for attempt in 0...8 {
            let listFrame = list.frame
            var viewport = listFrame.intersection(app.frame)
            if app.keyboards.firstMatch.exists {
                viewport.size.height = max(0, min(viewport.maxY, app.keyboards.firstMatch.frame.minY) - viewport.minY)
            }
            viewport = viewport.insetBy(dx: 0, dy: 4)
            let exists = button.exists
            let frame = exists ? button.frame : .zero
            if exists && learningFrameIsVisible(frame, in: viewport, visibility: .fullyVisible)
                && button.isHittable {
                return true
            }
            guard attempt < 8 else {
                XCTFail("\(identifier) must be fully visible above navigation/keyboard before tapping.",
                        file: file, line: line)
                return false
            }
            let targetIsPresent = exists && !frame.isEmpty
            if !targetIsPresent && previousTargetWasPresent {
                // Reverse once on losing a materialized row, then continue the
                // smaller search step until it reappears; do not oscillate.
                searchUp.toggle()
                maximumDistance = max(24, maximumDistance / 2)
            }
            guard let drag = LearningScrollDrag.make(
                listFrame: listFrame, viewport: viewport,
                targetFrame: targetIsPresent ? frame : nil,
                searchUp: searchUp, maximumDistance: maximumDistance
            ) else {
                XCTFail("\(identifier) has no safe bounded scroll gesture; visibility remains required.",
                        file: file, line: line)
                return false
            }
            let origin = list.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: drag.start.x - listFrame.minX,
                                                  dy: drag.start.y - listFrame.minY))
            let end = origin.withOffset(CGVector(dx: drag.end.x - listFrame.minX,
                                                dy: drag.end.y - listFrame.minY))
            start.press(forDuration: 0.05, thenDragTo: end,
                        withVelocity: .slow, thenHoldForDuration: 0.2)
            previousTargetWasPresent = targetIsPresent
            searchUp = drag.end.y < drag.start.y
        }
        return false
    }

    private func tapFirst(prefix: String) {
        let button = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
        reveal(button)
        button.tap()
    }

    private func reveal(_ element: XCUIElement) {
        revealLearningElement(element, in: app)
        waitUntilHittable(element)
    }

    private func waitUntilHittable(_ element: XCUIElement) {
        // The exact iOS 17 failure timed out resolving a visible keyword field
        // through the compound AX predicate. Match BrowserLearning's native
        // existence check, retaining hittability within the same total budget.
        let deadline = Date().addingTimeInterval(5)
        XCTAssertTrue(element.waitForExistence(timeout: max(0, deadline.timeIntervalSinceNow)))
        if !element.isHittable {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: element)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: max(0, deadline.timeIntervalSinceNow)), .completed)
        }
    }

    private func setSwitch(_ element: XCUIElement, value: String) {
        // The caller passes the identified switch itself. A nested switch can
        // be a separate accessibility representation of another control.
        waitUntilHittable(element)
        element.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        assertNoMemoryProblem(in: app)
    }

    private func waitForAbsence(_ element: XCUIElement) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
    }
}
