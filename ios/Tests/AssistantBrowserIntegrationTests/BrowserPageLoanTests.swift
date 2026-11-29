#if os(iOS) && canImport(XCTest)
import XCTest
import UIKit
import WebKit
import AssistantBrowser
import AssistantModels
import AssistantPersistence
@testable import WoowAssistant

/// 問這一頁 (b6) on real, locally rendered WebKit documents: the browser lends
/// the very WKWebView it shows to the task asked on it, with what the person
/// typed, and gets it back as the task left it; closing the page leaves it with
/// the task. No network, model provider or user data.
final class BrowserPageLoanTests: XCTestCase {
    @MainActor func testALentPageKeepsWhatThePersonTypedAndComesBackAsItIs() async throws {
        let host = try Host()
        addTeardownBlock { await host.close() }
        let workspace = try XCTUnwrap(host.workspace)
        let browser = host.attachSelected()
        try await host.loadForm(browser)
        _ = try await javascript("document.getElementById('note').value='打了一半的字'; 'ok'", in: browser.webView)
        XCTAssertEqual(browser.lendablePage, host.url)

        let run = UUID()
        XCTAssertNil(workspace.borrowPage(for: "c1", runID: run), "Nothing is lent without the person asking on the page")
        workspace.pageLoans.offer("c1")
        let tab = try XCTUnwrap(workspace.borrowPage(for: "c1", runID: run))
        XCTAssertTrue(tab.webView === browser.webView, "The task drives the page the browser shows, not a copy")
        XCTAssertTrue(browser.isLent)
        XCTAssertEqual(tab.ownership, .lent)
        XCTAssertTrue(browser.webView.navigationDelegate === tab && browser.webView.uiDelegate === tab,
                      "While lent, the task's own navigation rules apply to the page")
        XCTAssertNil(browser.lendablePage)
        workspace.pageLoans.offer("c1")
        XCTAssertNil(workspace.borrowPage(for: "c1", runID: UUID()), "One page is lent at a time")
        workspace.pageLoans.withdraw()

        let page = try await tab.capture()
        XCTAssertEqual(page.url, host.url)
        XCTAssertTrue(page.text.contains("借出的頁面"), page.text)
        XCTAssertFalse(page.text.contains("打了一半的字"), "Field values are never read")
        let controls = try await tab.observe()
        let save = try XCTUnwrap(controls.controls.first { $0.label == "存起來" })
        _ = try await tab.act(.tap(ref: save.ref), snapshot: controls.snapshotID, allowsSubmission: false)
        let saved = try await javascript("document.getElementById('result').textContent", in: browser.webView)
        XCTAssertEqual(saved, "SAVED 打了一半的字", "The task's tap reached the same document, with the person's words")

        browser.reloadPage()
        XCTAssertFalse(browser.webView.isLoading, "The browser does not navigate a page it lent")

        tab.returnPage()
        XCTAssertFalse(browser.isLent)
        XCTAssertEqual(tab.ownership, .returned)
        XCTAssertTrue(browser.webView.navigationDelegate === browser && browser.webView.uiDelegate === browser)
        XCTAssertNil(workspace.pageLoans.current)
        do {
            _ = try await tab.capture()
            XCTFail("A page given back is the person's again")
        } catch { XCTAssertEqual(error as? ChatWebExecutionError, .pageUnavailable) }
        let kept = try await javascript("document.getElementById('note').value + '|' + document.getElementById('result').textContent",
                                        in: browser.webView)
        XCTAssertEqual(kept, "打了一半的字|SAVED 打了一半的字", "The page comes back as the task left it, without a reload")
        try await waitUntil { browser.current?.url == host.url && browser.status == "頁面已載入" }
        XCTAssertEqual(browser.loadedURL, host.url)
        XCTAssertEqual(browser.pageTitle, "借出的頁面")
        XCTAssertEqual(browser.lendablePage, host.url, "It can be asked on again")
    }

    @MainActor func testClosingALentPageLeavesItWithTheTask() async throws {
        let host = try Host()
        addTeardownBlock { await host.close() }
        let workspace = try XCTUnwrap(host.workspace)
        let browser = host.attachSelected()
        try await host.loadForm(browser)
        let view = browser.webView
        workspace.pageLoans.offer("c1")
        let tab = try XCTUnwrap(workspace.borrowPage(for: "c1", runID: UUID()))

        XCTAssertTrue(workspace.closeCurrentPage())
        XCTAssertFalse(workspace.selected === browser, "The browser goes back to its start page")
        XCTAssertEqual(tab.ownership, .adopted)
        XCTAssertFalse(browser.isLent)
        XCTAssertNil(workspace.pageLoans.current)
        XCTAssertTrue(view.navigationDelegate === tab, "The task keeps the page as its own tab")
        let page = try await tab.capture()
        XCTAssertTrue(page.text.contains("借出的頁面"), "Still the same document, not stopped or blanked")
        XCTAssertNil(workspace.selected.lendablePage)

        tab.close()
        try await waitUntil { view.url?.absoluteString == "about:blank" || view.url == nil }
    }

    @MainActor func testAPageClosedBeforeTheTaskStartsIsNotLent() async throws {
        let host = try Host()
        addTeardownBlock { await host.close() }
        let workspace = try XCTUnwrap(host.workspace)
        let browser = host.attachSelected()
        try await host.loadForm(browser)
        workspace.pageLoans.offer("c1")
        XCTAssertTrue(workspace.closeCurrentPage())
        XCTAssertNil(workspace.pageLoans.offeredTo)
        XCTAssertNil(workspace.borrowPage(for: "c1", runID: UUID()), "The task then opens pages in a tab of its own")
    }

    @MainActor func testATaskOnTheLentPagePausesOnATouchAndGivesThePageBackWhenItEnds() async throws {
        let host = try Host()
        addTeardownBlock { await host.close() }
        let workspace = try XCTUnwrap(host.workspace)
        let browser = host.attachSelected()
        try await host.loadForm(browser)
        _ = try await javascript("document.getElementById('note').value='半張表單'; 'ok'", in: browser.webView)
        workspace.pageLoans.offer("c1")
        let run = UUID()
        let tab = try XCTUnwrap(workspace.borrowPage(for: "c1", runID: run))
        let model = PageScriptModel()
        let environment = ChatWebTaskEnvironment(dataStore: host.store, searchTemplate: "https://www.google.com/search?q=%s")
        let task = ChatWebTaskSession(client: model, configuration: ModelConfiguration(baseURL: URL(string: "https://fixture.invalid/v1")!,
                                                                                       model: "fixture"),
                                      apiKey: "dummy", environment: environment, borrowed: tab)
        XCTAssertTrue(task.showsInBrowser, "The chat does not show a page the browser still shows")
        XCTAssertEqual(task.pageState, .running)

        // The person's own touch: the task holds before its next step on the page, which is theirs meanwhile.
        workspace.pageLoans.touched(browser)
        XCTAssertTrue(task.isHeldForUser)
        XCTAssertEqual(task.pageState, .pausedForUser)
        XCTAssertTrue(tab.userControlled)
        let asked = ChatWebPageAttachment.compose(.init(url: host.url.absoluteString, title: "借出的頁面"), words: "幫我存起來")
        let work = Task { @MainActor in
            await task.run(conversation: [ModelMessage(role: "user", content: asked)], entry: nil, entryRaw: "", request: "幫我存起來")
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(model.calls, 0, "The task's next step waits while the person has the page")
        let waiting = try await javascript("document.getElementById('result').textContent", in: browser.webView)
        XCTAssertEqual(waiting, "NOT SAVED", "Nothing is done on the page meanwhile")
        task.resumeFromUser()
        XCTAssertFalse(task.isHeldForUser)
        XCTAssertFalse(tab.userControlled)
        let result = await work.value
        XCTAssertEqual(result.status, .succeeded)
        XCTAssertEqual(result.answer, "頁面任務完成：已經存起來，頁面上寫著 SAVED 半張表單")
        XCTAssertEqual(model.calls, 4, "observe, tap, read, finish")
        XCTAssertFalse(browser.isLent, "The page goes back the moment the task ends")
        XCTAssertEqual(tab.ownership, .returned)
        XCTAssertEqual(task.pageState, .finished)
        let kept = try await javascript("document.getElementById('result').textContent", in: browser.webView)
        XCTAssertEqual(kept, "SAVED 半張表單")
        XCTAssertTrue(model.firstRequest.first?.content.contains("The task tab is the page the user is looking at") == true)
    }

    // MARK: Fixture

    /// Observes, taps 存起來 on a fresh snapshot after a hold, reads the page and finishes with what it read.
    @MainActor private final class PageScriptModel: ChatModelClient, @unchecked Sendable {
        private(set) var calls = 0
        private(set) var firstRequest: [ModelMessage] = []

        nonisolated func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
            await MainActor.run { next(messages) }
        }

        private func next(_ messages: [ModelMessage]) -> String {
            calls += 1
            if calls == 1 { firstRequest = messages; return #"{"action":"web_observe"}"# }
            let last = messages.last?.content ?? ""
            if last.contains("\"snapshotId\""), let snapshot = Self.field("snapshotId", in: last),
               let ref = Self.ref(of: "存起來", in: last) {
                return #"{"action":"web_tap","ref":"\#(ref)","snapshotId":"\#(snapshot)"}"#
            }
            if last.contains("stale_snapshot") { return #"{"action":"web_observe"}"# }
            if last.contains("\"navigated\"") { return #"{"action":"web_read_page"}"# }
            if last.contains("\"page\":\"page-1\"") {
                let saved = last.range(of: "SAVED [^\"\\\\]*", options: .regularExpression).map { String(last[$0]) } ?? "none"
                return #"{"action":"finish","answer":"頁面任務完成：已經存起來，頁面上寫著 \#(saved)"}"#
            }
            return #"{"action":"end_not_done","reason":"fixture: unexpected step"}"#
        }

        private static func field(_ name: String, in text: String) -> String? {
            guard let range = text.range(of: "\"\(name)\":\"[^\"]+\"", options: .regularExpression) else { return nil }
            return String(text[range].dropFirst(name.count + 4).dropLast())
        }

        private static func ref(of label: String, in text: String) -> String? {
            guard let range = text.range(of: "\"label\":\"\(label)\",\"ref\":\"[^\"]+\"", options: .regularExpression) else { return nil }
            return String(text[range].split(separator: "\"").last ?? "")
        }
    }

    /// The library's keys in memory: the unsigned simulator host has no Keychain of its own to keep them.
    private final class MemoryKeys: LearningKeyStore {
        private var values: [String: Data] = [:]
        func read(id: String) throws -> Data? { values[id] }
        func insert(_ key: Data, id: String) throws { values[id] = key }
        func remove(id: String) throws { values.removeValue(forKey: id) }
        func removeAll(except id: String) throws { values = values.filter { $0.key == id } }
    }

    @MainActor private final class Host {
        let storeID = UUID()
        private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PageLoan-" + UUID().uuidString, isDirectory: true)
        let url = URL(string: "https://research.example.invalid/page-ask")!
        private var storedStore: WKWebsiteDataStore?
        var store: WKWebsiteDataStore { storedStore! }
        private(set) var workspace: BrowserWorkspace?
        private var sessions: [BrowserSession] = []
        private let window: UIWindow
        private let controller = UIViewController()
        private let previousKeyWindow: UIWindow?

        init() throws {
            let dataStore = WKWebsiteDataStore(forIdentifier: storeID)
            storedStore = dataStore
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            workspace = BrowserWorkspace(dataStore: dataStore,
                                         vault: EncryptedLearningFile(url: folder.appendingPathComponent("library.vault"), keys: MemoryKeys()))
            guard workspace?.available == true else { throw FixtureFailure.unavailableStorage }
            XCTAssertNotEqual(UIApplication.shared.applicationState, .background)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            window.rootViewController = controller
            window.makeKeyAndVisible()
        }

        @discardableResult func attachSelected() -> BrowserSession {
            let session = workspace!.selected
            if !sessions.contains(where: { $0 === session }) { sessions.append(session) }
            controller.view = session.webView
            return session
        }

        /// A form the person can half fill in; 存起來 writes what the field holds, without a navigation.
        func loadForm(_ browser: BrowserSession) async throws {
            let html = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1"><title>借出的頁面</title></head>
            <body><h1>借出的頁面</h1><p>購物車：無線耳機 1 副。</p>
            <label for="note">備註</label><input id="note" type="text" value="原始值">
            <button type="button" onclick="document.getElementById('result').textContent='SAVED '+document.getElementById('note').value">存起來</button>
            <p id="result">NOT SAVED</p></body></html>
            """
            var navigation: WKNavigation?
            browser.manualNavigation(to: url) {
                navigation = browser.webView.loadHTMLString(html, baseURL: url)
                return navigation
            }
            _ = try XCTUnwrap(navigation)
            let deadline = ProcessInfo.processInfo.systemUptime + 75
            while (browser.loadedURL != url || browser.status != "頁面已載入"), ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            guard browser.loadedURL == url, browser.status == "頁面已載入" else { throw FixtureFailure.deadline }
        }

        func close() async {
            workspace?.cancelAllWork()
            for session in sessions {
                session.cancel()
                session.webView.navigationDelegate = nil
                session.webView.uiDelegate = nil
                session.webView.removeFromSuperview()
            }
            controller.view = UIView()
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
            sessions.removeAll()
            workspace = nil
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { continuation.resume() }
            }
            storedStore = nil
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { continuation.resume() } }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                WKWebsiteDataStore.remove(forIdentifier: storeID) { _ in continuation.resume() }
            }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private enum FixtureFailure: Error { case unavailableStorage, deadline }

    @MainActor private func javascript(_ script: String, in view: WKWebView) async throws -> String {
        let value = try await view.evaluateJavaScript(script)
        return value as? String ?? "\(value ?? "nil")"
    }

    @MainActor private func waitUntil(seconds: Double = 20, _ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw FixtureFailure.deadline }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
#endif
