#if WOOWTECHBOT
import AssistantBrowser
import AssistantPersistence
import AVFoundation
import Combine
import CryptoKit
import SwiftUI
import UIKit.UIGestureRecognizerSubclass
import WebKit

/// What the transition page says while a service opens: its bot list, a push target's conversation, a reload, or the page
/// the app was left on (reopened after the app was closed, owner 2026-11-28 as Android woow.26).
enum BotTransitionText { case list, chat, reload, resume }

@MainActor final class BotWebSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
    let service: BotServiceRecord
    let webView: WKWebView
    let downloads: BrowserDownloadManager
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    /// The last failure was the service's certificate.
    @Published private(set) var certificateFailed = false
    /// The main frame's answer was a server error (5xx): the page shows, and the failure row with it.
    private var serverError = false
    @Published private(set) var externalAction: BotWebExternalActions.Action?
    struct ExternalRecovery: Equatable {
        let id = UUID()
        let document: UUID
        let created = ProcessInfo.processInfo.systemUptime
    }
    @Published private(set) var externalRecovery: ExternalRecovery?
    var externalURL: URL? { externalAction?.kind == .open ? externalAction?.url : nil }
    var externalDownload: URL? { externalAction?.kind == .download ? externalAction?.url : nil }
    private let externalActions: BotWebExternalActions
    private var externalDeadline: Task<Void, Never>?
    private var externalNavigation: WKNavigation?
    private var externalNavigationGeneration: UUID?
    /// What the download status line says once no download is running (Android's download row): the last download
    /// kept in Files, one that could not be kept, one refused without a tap, or one that failed.
    @Published var downloadNotice: BotDownloadNotice?
    /// Android's status line for a main-frame navigation the service may not make (q2, E6): another site opened by a
    /// script, a scheme such as mailto:, a link too long or one the system could not open.
    @Published var linkBlocked = false {
        // Play keeps one status line: a blocked link replaces 無法載入服務 (BotServiceActivity.kt:704).
        didSet { if linkBlocked { externalOpenFailed = false } }
    }
    /// Play's status bot_services_load_failed after the system would not open a link in the browser (the external-link
    /// question or 「在瀏覽器開啟服務網站」, BotServiceActivity.kt:448): 「無法載入服務，請檢查網址與網路後重試。」 with 重試,
    /// shown like a page that did not load. Cleared by 重試 or another opening, as Play's status is.
    @Published private(set) var externalOpenFailed = false
    /// Play's webLoginPrompt (BotServiceActivity.kt:249): the shown page was a sign-in form when the transition last asked.
    /// Cleared on the next committed page, as Play clears it when a page starts.
    @Published private(set) var webLoginPrompt = false
    /// Downloads of files the page made itself (blob:, data:): when one fails, the person is asked to tap download again.
    private(set) var pageMadeDownloads = Set<UUID>()
    @Published var dialog: BotWebDialog?
    @Published private(set) var workspaceControlsReady = false
    @Published var presentationAction: BotWorkspaceAction?
    /// Owner 2026-11-27: no connecting screen and no bare bar with the address while a service opens; a transition page
    /// covers them (nil once the page shows). Opening or switching to a service lands on its bot list (`landOnList`): the
    /// phone website always starts on the selected bot's chat with its list closed, so the list is opened once with the
    /// site's own button. A push target and a reload keep the page the website shows.
    @Published private(set) var cover: BotTransitionText?
    /// Restarts the screen's polling of the page whenever a transition begins.
    @Published private(set) var transitionID = 0
    private(set) var landOnList = false
    private(set) var started = false
    /// Main-frame documents committed in this web view; a transition only reads pages committed after `transitionFrom`.
    private var pageCommits = 0
    private var transitionFrom = 0
    private var finishedAt: Date?
    /// The first touch on the page after the reveal stops the list from being reopened against the user.
    var touchedAt = Date.distantPast
    var sceneActive = true
    private var valid = true
    private let mediaGate = BotWebMediaGate()
    private let mediaRequests = BotWebMediaRequests<WKPermissionDecision>(denied: .deny)
    @Published private(set) var mediaConsent: BotWebMediaConsent?
    private var mediaAdmission: (() -> Bool)?
    private var mediaAuthorization: Task<Void, Never>?
    private var mediaDeadline: Task<Void, Never>?
    private let isSelected: (BotWebSession) -> Bool
    private var mediaNavigation: WKNavigation?
    private var mediaNavigationGeneration: UUID?
    private var mediaObservations: [NSKeyValueObservation] = []
    private var mediaPresentationMonitor: (id: UUID, task: Task<Void, Never>)?
    private var lastMediaPresentationObscured = false
    /// G5: the website's location question (Play BotWebGeolocationPermissions). One request at a time, 60 s at most.
    @Published private(set) var locationConsent: BotWebLocationConsent?
    private var locationPending: (id: UUID, generation: UUID, answer: BotWebMediaAnswer<BotWebLocationReply>)?
    private var locationTask: Task<Void, Never>?
    private var locationDeadline: Task<Void, Never>?
    /// Play keeps the answer for the page that asked: the same document is not asked again.
    private var locationDecision: (generation: UUID, allowed: Bool)?
    private lazy var locationProvider = BotWebLocationProvider()
    private let locationMessages = BotWebLocationMessages()
    // Only one-way digests are retained in memory, never the invitation.
    private var usedPairingLinks = Set<Data>()
    private var pendingPairingNavigation: Data?
    private static func pairingDigest(_ url: URL) -> Data { Data(SHA256.hash(data: Data(url.absoluteString.utf8))) }
    private var downloadUntil = Date.distantPast
    /// A download follows the person's own action: a touch on the page in the last minute (the website first fetches a file
    /// and only then hands over a `blob:` link; owner 2026-11-28, as Android), or a link they tapped, kept 120 s for a slow
    /// answer, or another site's file they agreed to.
    private var userActedRecently: Bool { Date() < downloadUntil || Date().timeIntervalSince(touchedAt) < 60 }
    /// A download is taken only within 60 s of the person's last tap on the page (Android: the same rule); any other is
    /// refused and the status line says so.
    private func tapAllowsDownload() -> Bool {
        if userActedRecently { return true }
        downloadNotice = .untapped
        return false
    }

    /// A file the website made itself: a `blob:` URL of this service's origin, or a `data:` URL. It is saved like any
    /// download and never shown in place of the website (owner 2026-11-28: every kind of file can be downloaded).
    nonisolated static func isPageFile(_ url: URL, policy: BotServiceOrigin) -> Bool {
        switch url.scheme?.lowercased() {
        case "data": return true
        case "blob": return URL(string: String(url.absoluteString.dropFirst(5))).map(policy.allows) == true
        default: return false
        }
    }
    nonisolated static func isWebAddress(_ url: URL) -> Bool { url.scheme == "https" && url.user == nil && url.password == nil }

    init(service: BotServiceRecord, dataStore: WKWebsiteDataStore, isSelected: @escaping (BotWebSession) -> Bool) {
        self.service = service
        self.isSelected = isSelected
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // For the supported WebKit version, retain a visible fixed editor's
        // natural focus without asking WebKit to reveal the reading position.
        // The isolated script neither creates focus nor repairs later site edits.
        if let script = BotWebFixedEditorFocusCapture.script(for: service.policy) {
            config.userContentController.addUserScript(script)
        }
        webView = WKWebView(frame: .zero, configuration: config)
        externalActions = BotWebExternalActions(binding: .init(service: service.id, profile: service.profileID,
                                                               webView: ObjectIdentifier(webView)))
        webView.isInspectable = false
        webView.allowsBackForwardNavigationGestures = true
        // Android's WebView has no link preview or link menu; a preview would load another site before the external-link question.
        webView.allowsLinkPreview = false
        webView.accessibilityIdentifier = "bot.webview"
        webView.accessibilityValue = service.origin
        // Every kind of file the service offers, large videos included (owner 2026-11-28; Android: 2 GB). A download may
        // follow the service's redirects to other https sites (cloud storage); WebKit sends each site only its own cookies.
        var limits = BrowserDownloadLimits()
        limits.maximumFileBytes = 2 * 1_073_741_824
        limits.maximumStoredBytes = 4 * 1_073_741_824
        // One download at a time, as Android: another one is refused with 另一個下載還在進行.
        limits.maximumActive = 1
        let policy = service.policy
        downloads = BrowserDownloadManager(root: PendingFileFolder.live("BotDownloads/" + service.profileID.uuidString).root, limits: limits,
                                            allowsURL: { policy.allows($0) || Self.isPageFile($0, policy: policy) || Self.isWebAddress($0) })
        downloads.asksFirst = false
        webView.configuration.userContentController.addUserScript(Self.downloadScript(policy))
        // G5: navigator.geolocation asks the App, which asks the person before the system (every frame; the App
        // answers only this service's own HTTPS origin).
        webView.configuration.userContentController.addUserScript(WebGeolocationScripts.botBridge())
        webView.configuration.userContentController.addScriptMessageHandler(
            locationMessages, contentWorld: .page, name: WebGeolocationScripts.botHandlerName)
        // G7: as Play's WebView, the page may copy but never read the clipboard (every frame; no prompt either way).
        webView.configuration.userContentController.addUserScript(WebClipboardScripts.readDenial())
        super.init()
        locationMessages.session = self
        downloads.onFinished = { [weak self] item in self?.keep(item) }
        downloads.onFailed = { [weak self] item in self?.downloadNotice = .failed(item.id) }
        webView.configuration.websiteDataStore.httpCookieStore.add(self)
        webView.navigationDelegate = self; webView.uiDelegate = self
        mediaObservations = [
            webView.observe(\.cameraCaptureState, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.mediaCaptureChanged() }
            },
            webView.observe(\.microphoneCaptureState, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.mediaCaptureChanged() }
            }
        ]
    }

    func open(_ url: URL) {
        guard valid, service.policy.allows(url) else { return }
        externalNavigationStarting()
        mediaGate.navigationStarted()
        cancelMediaPermission()
        stopMediaCapture()
        started = true; lastRequested = Self.retrySafeURL(url) ? url : nil
        failed = false; certificateFailed = false; loading = true; workspaceControlsReady = false; downloadUntil = .distantPast
        webView.load(URLRequest(url: url))
    }
    /// The service page asked for last in the main frame: 重試 and 重新載入網頁 load it again (Android reloads the page
    /// shown, such as a notification's conversation), not the root.
    private var lastRequested: URL?
    /// Opening the service, switching to it or reconnecting it: its root loads behind the transition page (a kept page
    /// too, which would otherwise show whatever it was left on) and the bot list opens.
    func openList() { begin(.list, list: true); open(service.policy.url) }
    /// Never keep a pairing fragment in the app's retry state. A failed or
    /// reloaded page goes to the root; the server decides whether a new code is needed.
    nonisolated static func retrySafeURL(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return parts.fragment == nil && parts.query == nil
    }
    func openPairingOnce(_ url: URL) {
        guard valid, (try? BotPairingLink.validate(url.absoluteString, for: service.policy)) != nil else { linkBlocked = true; return }
        let digest = Self.pairingDigest(url)
        guard !usedPairingLinks.contains(digest) else { linkBlocked = true; return }
        usedPairingLinks.insert(digest); pendingPairingNavigation = digest
        begin(.list, list: true)
        open(url)
    }
    /// A push target keeps the conversation the website opens for it.
    func openTarget(_ url: URL) { begin(.chat, list: false); open(url) }
    func retry() {
        begin(.reload, list: false)
        if !failed, let shown = webView.url, service.policy.allows(shown), Self.retrySafeURL(shown) { failed = false; loading = true; webView.reload(); return }
        open(lastRequested ?? service.policy.url)
    }
    /// Reopening the app after it was closed while this service was shown: the website shows its last bot (no list).
    func openResume() { begin(.resume, list: false); open(service.policy.url) }
    private func begin(_ text: BotTransitionText, list: Bool) {
        cancelExternalActions()
        externalOpenFailed = false
        landOnList = list; cover = text; transitionFrom = pageCommits; transitionID += 1
        cancelMediaPermission(); stopMediaCapture()
    }

    /// While the transition page is up the page is asked every 0.2 s what it shows (structure only). It goes when the bot
    /// list is open, or the page is a sign-in page or not a woowtechbot workspace, or after 20 s. For 2.5 s after that the
    /// list is opened again if the website closes it by itself (until the first touch). After a sign-in page, or a
    /// workspace still starting or connecting at 20 s, the list is still opened once, when the workspace appears.
    func runTransition(dark: Bool, localizer: AppLocalizer) async {
        let id = transitionID, started = Date()
        var openSeen = 0
        var emptySince: Date?
        var settleFrom: Date?
        var last: String?
        while valid, transitionID == id, cover != nil || landOnList {
            do { try await Task.sleep(for: cover != nil || settleFrom != nil ? .milliseconds(200) : .seconds(1)) } catch { return }
            guard valid, transitionID == id, sceneActive else { continue }
            let now = Date()
            if let settleFrom, touchedAt > settleFrom || now.timeIntervalSince(settleFrom) > 2.5 { landOnList = false; break }
            if failed || now.timeIntervalSince(started) > 600 { landOnList = false; cover = nil; break }
            if cover != nil, now.timeIntervalSince(started) > 20 {
                cover = nil; if last != "boot" && last != "connecting" { landOnList = false }
            }
            guard pageCommits > transitionFrom else { continue }
            await refreshWorkspaceAppearance(dark: dark, localizer: localizer)
            let shown = await workspaceList(open: landOnList)
            // A reload or another opening began meanwhile: its own poll decides from now on.
            guard transitionID == id else { return }
            if let shown { last = shown }
            noteTransitionShown(shown)
            if shown != "app" { emptySince = nil }
            switch shown {
            case "form": cover = nil
            case "none": if let finishedAt, now.timeIntervalSince(finishedAt) > 4 { landOnList = false; cover = nil }
            // The app without bots in its list and without its loading screen (an onboarding page, say) shows after 5 s.
            case "app":
                if let emptySince { if now.timeIntervalSince(emptySince) > 5 { landOnList = false; cover = nil } } else { emptySince = now }
            case "wide", "closed": landOnList = false; cover = nil
            case "opening": openSeen = 0
            case "open":
                if !landOnList { cover = nil }
                else { openSeen += 1; if openSeen >= 2, settleFrom == nil { cover = nil; settleFrom = now } }
            default: break
            }
        }
    }

    /// Play sets its sign-in prompt only in the App Store edition and only when the page answered (BotServiceActivity.kt:249).
    func noteTransitionShown(_ shown: String?) {
        guard AppEditionFeatures.serviceBrowserOption, let shown else { return }
        webLoginPrompt = shown == "form"
    }

    /// Play's 「在瀏覽器開啟服務網站」 (BotServiceActivity.kt:290-297): offered on a sign-in page, or after a link the
    /// service may not open (「此連結不屬於設定的服務，或格式無效。」), when the service's own address may go to the browser.
    var browserOptionURL: URL? {
        guard AppEditionFeatures.serviceBrowserOption, webLoginPrompt || linkBlocked else { return nil }
        return Self.browserOptionURL(service.origin)
    }

    /// What Play's App Store edition shows of a link before it leaves for the browser: `URI.host` and `:port` when the
    /// address names one (BotServiceActivity.kt:440).
    nonisolated static func externalHost(_ url: URL) -> String {
        guard let host = url.host else { return "" }
        return url.port.map { host + ":\($0)" } ?? host
    }

    /// Play's safeExternal: an https address with a host, no user or password, at most 2,048 characters (BotOrigin.MAX_URL).
    nonisolated static func browserOptionURL(_ address: String) -> URL? {
        guard address.utf16.count <= 2_048, let url = URL(string: address), url.scheme == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    /// The service's own address in the system browser after the person agreed (Play: ACTION_VIEW, CATEGORY_BROWSABLE). The
    /// browser keeps its own sign-in; nothing here is shared with it. A browser that would not open says 無法載入服務 (Play).
    func openServiceInBrowser(_ url: URL, open: (URL, @escaping (Bool) -> Void) -> Void) {
        guard valid, Self.browserOptionURL(service.origin) == url else { return }
        open(url) { [weak self] opened in
            Task { @MainActor [weak self] in
                guard let self, self.valid, !opened else { return }
                self.externalOpenNotOpened()
            }
        }
    }

    /// Play's onFailure { status = R.string.bot_services_load_failed } for a link the system would not open.
    private func externalOpenNotOpened() {
        linkBlocked = false
        externalOpenFailed = true
    }

    private static let listTemplate: String? = {
        guard let url = Bundle.main.url(forResource: "workspace-list", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()
    /// Runs the fixed list script (structure only; its one action is the site's own list button) on the service's own
    /// shown page; nil when the page changed or went away meanwhile.
    private func workspaceList(open: Bool) async -> String? {
        guard valid, let template = Self.listTemplate, let url = webView.url, service.policy.allows(url) else { return nil }
        let page = pageCommits
        // Parenthesised: the script starts with a block comment over several lines, which would end a bare `return`.
        let body = "return (" + template.replacingOccurrences(of: "__WOOW_OPEN__", with: open ? "true" : "false") + "\n);"
        let result = try? await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .defaultClient)
        guard valid, pageCommits == page, webView.url == url else { return nil }
        return result as? String
    }
    func invalidate() {
        mediaPresentationMonitor?.task.cancel(); mediaPresentationMonitor = nil
        cancelExternalActions(); externalActions.end()
        externalNavigation = nil; externalNavigationGeneration = nil
        mediaGate.end(); cancelMediaPermission(); stopMediaCapture()
        cancelLocationRequest(); locationMessages.session = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: WebGeolocationScripts.botHandlerName, contentWorld: .page)
        webView.configuration.websiteDataStore.httpCookieStore.remove(self)
        valid = false; workspaceControlsReady = false; presentationAction = nil
        webView.stopLoading(); downloads.cancelAll()
        for item in downloads.items where !item.phase.isActive { downloads.remove(item.id) }
        dialog?.finish(nil); dialog = nil
        webView.navigationDelegate = nil; webView.uiDelegate = nil
        webView.loadHTMLString("", baseURL: nil)
        webView.removeFromSuperview()
    }

    /// A system permission prompt can temporarily make the scene inactive.
    func mediaSceneChanged(_ phase: ScenePhase) {
        sceneActive = phase == .active
        externalActions.setActive(sceneActive)
        if !sceneActive { cancelExternalActions() }
        switch phase {
        case .active: recordMediaEvent("scene.active"); mediaGate.setScene(.active); mediaCaptureChanged()
        // Our system authorization alert may temporarily inactivate the scene.
        // No decision is granted until active again. A real leave cancels it.
        case .inactive:
            recordMediaEvent("scene.inactive")
            mediaGate.setScene(.inactive)
            // An OS permission prompt is not a background transition. Stopping
            // a .none capture also aborts WebKit's pending getUserMedia request.
            // Stop existing capture; KVO stops any capture that starts while
            // admission remains inactive. No permission can grant until active.
            mediaCaptureChanged()
        case .background:
            recordMediaEvent("scene.background")
            mediaGate.setScene(.background); cancelMediaPermission(); stopMediaCapture(); cancelLocationRequest()
        @unknown default:
            mediaGate.setScene(.unknown); cancelMediaPermission(); stopMediaCapture(); cancelLocationRequest()
        }
    }

    func enterMediaScreen() {
        externalActions.setVisible(true)
        mediaGate.setVisible(true)
        mediaCaptureChanged()
    }

    func leaveMediaScreen() {
        externalActions.setVisible(false); cancelExternalActions()
        mediaGate.setVisible(false)
        cancelMediaPermission()
        stopMediaCapture()
        cancelLocationRequest()
    }

    /// Stop capture without navigating: OS file pickers, native sheets and
    /// background transitions must not erase unsent text or selected DOM state.
    private func cancelMediaPermission() {
        recordMediaEvent("permission.cancel")
        mediaConsent = nil; mediaAdmission = nil
        mediaAuthorization?.cancel(); mediaAuthorization = nil
        mediaDeadline?.cancel(); mediaDeadline = nil
        mediaRequests.cancel()
    }

    private func mediaOriginMatches(_ origin: WKSecurityOrigin) -> Bool {
        BotWebMediaOrigin.matches(scheme: origin.protocol, host: origin.host, port: origin.port,
                                  allows: service.policy.allows)
    }

    private func mediaCaptureChanged() {
        guard valid else { return }
        let active = webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none
        let obscured = BotWebMediaPresentation.isObscured(webView)
        if obscured != lastMediaPresentationObscured {
            recordMediaEvent(obscured ? "presentation.covered" : "presentation.uncovered")
            lastMediaPresentationObscured = obscured
        }
        if obscured && mediaRequests.hasPending { cancelMediaPermission() }
        if active && !mediaGate.stopping && !(mediaGate.ready && !obscured && cover == nil && isSelected(self) && webView.url.map(service.policy.allows) == true) {
            stopMediaCapture()
        }
        if active || mediaRequests.hasPending { watchMediaPresentation() }
    }

    /// Files/Photos page sheets can leave both ScenePhase and SwiftUI visibility
    /// unchanged. Observe UIKit's public presentation hierarchy while capture or
    /// authorization is outstanding; keep WebKit's default picker and the DOM.
    /// This is eventual detection (100 ms polling, subject to main-actor scheduling),
    /// not an atomic hook before presentation or a hardware stop-time guarantee.
    private func watchMediaPresentation() {
        guard mediaPresentationMonitor == nil else { return }
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            defer {
                if self?.mediaPresentationMonitor?.id == id { self?.mediaPresentationMonitor = nil }
            }
            while !Task.isCancelled {
                guard self?.pollMediaPresentation() == true else { return }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
        mediaPresentationMonitor = (id, task)
    }

    private func pollMediaPresentation() -> Bool {
        guard valid, mediaGate.visible, mediaGate.scene != .background else { return false }
        mediaCaptureChanged()
        return mediaRequests.hasPending || webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none
    }

    private func stopMediaCapture() {
        recordMediaEvent("capture.stop")
        let stop = mediaGate.beginStop()
#if DEBUG && targetEnvironment(simulator)
        recordMediaDiagnostic("capture.stop.begin")
#endif
        webView.setCameraCaptureState(.none) { [weak self] in
            guard let self else { return }
            self.mediaGate.finishedStop(stop, device: 0)
#if DEBUG && targetEnvironment(simulator)
            self.recordMediaDiagnostic("capture.stop.camera.completed")
#endif
        }
        webView.setMicrophoneCaptureState(.none) { [weak self] in
            guard let self else { return }
            self.mediaGate.finishedStop(stop, device: 1)
#if DEBUG && targetEnvironment(simulator)
            self.recordMediaDiagnostic("capture.stop.microphone.completed")
#endif
        }
    }
    /// What shows until the page paints (Android sets the WebView to the same): #121212 on Midnight, #FCFCFC on Daylight.
    static let prePaintColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 18 / 255, green: 18 / 255, blue: 18 / 255, alpha: 1)
                                           : UIColor(red: 252 / 255, green: 252 / 255, blue: 252 / 255, alpha: 1)
    }
    /// A function body for callAsyncJavaScript: true only when a sidebar slot of the app holds the controls the script
    /// adds (BotWorkspaceScript.actions: ⇄, and 🔔 where bot push is on).
    private static let controlsInstalledProbe =
        "return Array.from(document.querySelectorAll('[data-look=\"app\"] [data-sidebar-top-slot]')).some(function (slot) { var controls = slot.querySelector(':scope > .woow-workspace-controls'); return !!controls && "
        + "[" + BotWorkspaceScript.actions.map { "'" + $0 + "'" }.joined(separator: ", ") + "]"
        + ".every(function (action) { return !!controls.querySelector('a[href=\"woowtech-ui://' + action + '\"]'); }); });"

    func refreshWorkspaceAppearance(dark: Bool, localizer: AppLocalizer) async {
        guard valid, !loading, !failed, let url = webView.url, service.policy.allows(url),
              let script = BotWorkspaceScript.source(dark: dark, localizer: localizer) else {
            if workspaceControlsReady { workspaceControlsReady = false }; return
        }
        webView.isOpaque = false
        let pre = Self.prePaintColor
        webView.backgroundColor = pre
        webView.scrollView.backgroundColor = pre
        let page = pageCommits
        // This isolated script changes presentation only; the page cannot call
        // native methods or read any native data through it.
        // Inject (idempotent), then ask separately whether complete controls are installed:
        // the injection's own completion value is not delivered reliably through this API.
        _ = try? await webView.evaluateJavaScript(script, in: nil, in: .defaultClient)
        let probe = try? await webView.callAsyncJavaScript(Self.controlsInstalledProbe, arguments: [:], in: nil, contentWorld: .defaultClient)
        // An answer counts only for the page it was asked on.
        guard valid, !Task.isCancelled, !loading, webView.url == url, pageCommits == page else { return }
        let ready = (probe as? Bool) == true || (probe as? NSNumber)?.boolValue == true
        if workspaceControlsReady != ready { workspaceControlsReady = ready }
    }

    private var externalBinding: BotWebExternalActions.Binding {
        .init(service: service.id, profile: service.profileID, webView: ObjectIdentifier(webView))
    }
    private var externalSelected: Bool {
        valid && sceneActive && cover == nil && isSelected(self) && webView.url.map(service.policy.allows) == true
    }
    private func cancelExternalActions() {
        externalActions.cancelAll(); externalAction = nil
        externalRecovery = nil
        externalDeadline?.cancel(); externalDeadline = nil
    }
    func cancelExternalAction(_ id: UUID?) {
        guard let id else { return }
        externalActions.cancel(id)
        if externalAction?.id == id { externalAction = nil }
        // Do not cancel a newer action's deadline from an old rendered button.
    }
    private func externalNavigationStarting() {
        cancelExternalActions(); externalActions.navigationStarted()
        externalNavigation = nil; externalNavigationGeneration = nil
    }
    private func externalNavigationPermitted() {
        cancelExternalActions(); externalActions.navigationPermitted()
        // A redirect can ask policy again without another didStart. Retain its
        // in-progress WKNavigation identity; finished identities are cleared at
        // commit. No URL matching is used to manufacture a new document.
    }

    /// Called synchronously with WKNavigationAction.sourceFrame. The retained
    /// authority is the native view/profile/document epoch, NOT equality of URLs.
    /// Subframes (including same-origin frames) cannot create native confirmations.
    @discardableResult
    func offerExternalAction(_ kind: BotWebExternalActions.Kind, url: URL,
                             source frame: WKFrameInfo, in sourceView: WKWebView) -> Bool {
        let trusted = sourceView === webView && frame.webView === webView && frame.isMainFrame
            && BotWebRequestAccess.url(of: frame).map(service.policy.allows) == true && mediaOriginMatches(frame.securityOrigin)
        if trusted, externalSelected, externalActions.needsReload {
            // A fragment or an aborted navigation may never receive didCommit.
            // Do not infer document identity from URL, didFinish or cancellation.
            // Offer an explicit full load; never silently discard the page draft.
            externalRecovery = ExternalRecovery(document: externalActions.document)
        }
        guard dialog == nil, mediaConsent == nil, mediaAuthorization == nil, locationConsent == nil, !service.policy.allows(url),
              let action = externalActions.offer(kind, url: url, source: externalActions.context,
                                                  trustedMainFrame: trusted, selected: externalSelected) else { return false }
        externalAction = action
        externalDeadline?.cancel()
        externalDeadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(BotWebExternalActions.lifetime)) } catch { return }
            self?.cancelExternalAction(action.id)
        }
        return true
    }

    /// Explicit user recovery only. A fresh request ID prevents dismissed buttons
    /// from reviving even within the same document. The epoch also binds the page.
    /// Pairing fragments/query parameters are never replayed by this operation.
    func reloadForExternalActions(_ id: UUID) {
        guard let request = externalRecovery, request.id == id,
              externalActions.document == request.document,
              ProcessInfo.processInfo.systemUptime - request.created < BotWebExternalActions.lifetime,
              externalActions.needsReload, externalSelected else { return }
        let shown = webView.url
        let destination = shown.flatMap { service.policy.allows($0) && Self.retrySafeURL($0) ? $0 : nil }
            ?? service.policy.url
        externalNavigationStarting()
#if DEBUG && targetEnvironment(simulator)
        if let externalRecoveryLoadForTesting { externalRecoveryLoadForTesting(destination); return }
#endif
        open(destination)
    }

    func dismissExternalRecovery(_ id: UUID) {
        guard externalRecovery?.id == id else { return }
        externalRecovery = nil
    }

    private func takeExternalAction(_ id: UUID, kind: BotWebExternalActions.Kind) -> BotWebExternalActions.Action? {
        let action = externalActions.take(id, kind: kind, binding: externalBinding, selected: externalSelected)
        if externalAction?.id == id { externalAction = nil }
        return action
    }

    func confirmExternalOpen(_ id: UUID, open: (URL, @escaping (Bool) -> Void) -> Void) {
        guard let action = takeExternalAction(id, kind: .open) else { return }
        open(action.url) { [weak self] opened in
            Task { @MainActor [weak self] in
                guard let self else { return }
#if DEBUG && targetEnvironment(simulator)
                defer { externalOpenCompletionForTesting?(action.id) }
#endif
                guard externalActions.finish(action, binding: externalBinding, selected: externalSelected) else { return }
                if !opened { externalOpenNotOpened() }
            }
        }
    }

    /// Shared by the real WKDownload handoff and synthetic callback tests. A
    /// stale result must be actively cancelled; it cannot borrow a newer tap.
    func finishExternalDownload(_ action: BotWebExternalActions.Action, accept: () -> Void, cancel: () -> Void) {
        guard action.kind == .download,
              externalActions.finish(action, binding: externalBinding, selected: externalSelected) else { cancel(); return }
        accept()
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor [weak self] in
            #if DEBUG && targetEnvironment(simulator) && WOOWTECHBOT
            let args = ProcessInfo.processInfo.arguments
            if BotWebReadingFixture.requested(args) || BotWebProfileRestartFixture.requested(args) { return }
            #endif
            guard self?.valid == true, BotPushController.shared.optedIn else { return }
            BotPushController.shared.schedule()
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard valid, webView === self.webView,
              let request = BotWebRequestAccess.request(of: action), let url = request.url else { decisionHandler(.cancel); return }
        let sourceFrame = BotWebRequestAccess.sourceFrame(of: action)
        let sourceURL = BotWebRequestAccess.url(of: sourceFrame)
        if url.scheme == "woowtech-ui" {
            presentationAction = BotWorkspaceAction.parse(url.absoluteString, service: service,
                source: sourceURL, current: webView.url,
                mainFrame: sourceFrame?.isMainFrame == true && action.targetFrame?.isMainFrame == true,
                linkActivated: action.navigationType == .linkActivated)
            decisionHandler(.cancel); return
        }
        if action.targetFrame?.isMainFrame != false {
            let digest = Self.pairingDigest(url)
            if usedPairingLinks.contains(digest) {
                guard pendingPairingNavigation == digest else { linkBlocked = true; decisionHandler(.cancel); return }
                pendingPairingNavigation = nil
            }
        }
        let own = service.policy.allows(url)
        let pageFile = Self.isPageFile(url, policy: service.policy)
        let fromService = sourceURL.map(service.policy.allows) == true
        // A tapped link keeps its download for a slow answer. VoiceOver and Switch Control open links without a touch on
        // the page, so for them the link itself counts as the tap (a page's own scripted click does not count otherwise).
        if action.navigationType == .linkActivated, own || pageFile,
           userActedRecently || UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning {
            downloadUntil = max(downloadUntil, Date().addingTimeInterval(120))
        }
        // A file the website made itself (its download buttons fetch the file, then hand over a blob: link): saved like any
        // download, never shown in place of the website. Only from the service's own page.
        if pageFile, action.shouldPerformDownload || action.targetFrame?.isMainFrame != false {
            decisionHandler(fromService && tapAllowsDownload() ? .download : .cancel); return
        }
        // Another site's page made the file (Android: refused, and said so).
        if url.scheme == "blob" || url.scheme == "data", action.shouldPerformDownload || action.targetFrame?.isMainFrame != false {
            if tapAllowsDownload() { downloadNotice = .unsupported }
            decisionHandler(.cancel); return
        }
        // Another site's file asked for with a download link: the person confirms first, as on Android.
        if action.shouldPerformDownload, !own, Self.isWebAddress(url) {
            if tapAllowsDownload(), sourceFrame.map({ offerExternalAction(.download, url: url, source: $0, in: webView) }) != true {
                downloadNotice = .unsupported
            }
            decisionHandler(.cancel); return
        }
        // Cross-origin subframes remain ordinary HTTPS web content with no
        // native authority; main-frame navigation is always exact-origin.
        if action.targetFrame?.isMainFrame == false {
            if action.shouldPerformDownload, own { decisionHandler(tapAllowsDownload() ? .download : .cancel); return }
            decisionHandler(own || Self.isWebAddress(url) ? .allow : .cancel)
            return
        }
        guard own else {
            // Android asks first for another site opened by a tap (a link or a form sent to it); iOS cannot tell a
            // script's navigation from a tap, so that one is refused and said so (q2), like any other blocked one.
            if ![.linkActivated, .formSubmitted].contains(action.navigationType)
                || sourceFrame.map({ offerExternalAction(.open, url: url, source: $0, in: webView) }) != true {
                linkBlocked = true
            }
            decisionHandler(.cancel); return
        }
        if action.targetFrame == nil {
            externalNavigationPermitted()
            decisionHandler(.cancel); webView.load(request); return
        }
        if action.shouldPerformDownload {
            decisionHandler(tapAllowsDownload() ? .download : .cancel)
        } else {
            // Revoke before allowing even a same-URL main-frame navigation;
            // didStart will bind the eventual WKNavigation object separately.
            externalNavigationPermitted()
            lastRequested = Self.retrySafeURL(url) ? url : nil; decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decideResponsePolicy(in: webView, response: response.response,
                             isForMainFrame: response.isForMainFrame,
                             canShowMIMEType: response.canShowMIMEType, decisionHandler: decisionHandler)
    }

    // WKNavigationResponse is created and owned by WebKit. Keep the response
    // policy testable with values rather than partially initialized subclasses.
    func decideResponsePolicy(in webView: WKWebView, response: URLResponse,
                              isForMainFrame: Bool, canShowMIMEType: Bool,
                              decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard valid, webView === self.webView else { decisionHandler(.cancel); return }
        guard let url = response.url else { decisionHandler(.allow); return }
        let http = response as? HTTPURLResponse
        // Android: a 5xx page is shown, with the failure row's 重試 above it.
        if isForMainFrame, let code = http?.statusCode, code >= 500 { serverError = true }
        let answered = http.map { (200...299).contains($0.statusCode) && ![204, 205].contains($0.statusCode) } ?? true
        let attachment = http?.value(forHTTPHeaderField: "Content-Disposition")?
            .trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment") == true
        let mime = response.mimeType?.lowercased() ?? ""
        let page = mime == "text/html" || mime == "application/xhtml+xml"
        // A file, not a page: an attachment, a type iOS cannot show, or anything but a page in place of the website
        // (a PDF, a picture, a video, a recording, an Office file, an archive...). It is downloaded, not shown.
        let file = answered && (attachment || !canShowMIMEType || (isForMainFrame && !page && !mime.isEmpty))
        guard file else {
            decisionHandler(isForMainFrame && !canShowMIMEType ? .cancel : .allow); return
        }
        if service.policy.allows(url) || Self.isPageFile(url, policy: service.policy) {
            if userActedRecently { decisionHandler(.download) }
            // A file shown inside a frame of the website stays there, as before; one in place of the website is refused.
            else if !isForMainFrame, canShowMIMEType, !attachment { decisionHandler(.allow) }
            else { downloadNotice = .untapped; decisionHandler(.cancel) }
        } else {
            // Supported WK versions expose neither sourceFrame nor an action
            // identity here. A matching URL, recent tap or isForMainFrame is
            // not provenance. Refuse response-only cross-site files, including
            // iframe attachments and redirects from an own-origin file link.
            // Explicit trusted-main-frame download actions still ask first.
            downloadNotice = .unsupported; decisionHandler(.cancel)
        }
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        guard webView === self.webView else { download.cancel(nil); return }
        receive(download, url: BotWebRequestAccess.request(of: navigationAction)?.url)
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        guard webView === self.webView else { download.cancel(nil); return }
        receive(download, url: navigationResponse.response.url)
    }
    private func receive(_ download: WKDownload, url: URL?) {
        guard valid else { download.cancel(nil); return }
        // Only startDownload's consumed external ticket may admit an external
        // handoff. A delegate callback cannot resurrect a cancelled response.
        guard let url, service.policy.allows(url) || Self.isPageFile(url, policy: service.policy) else {
            download.cancel(nil); return
        }
        guard tapAllowsDownload() else { download.cancel(nil); return }
        acceptDownload(download, url: url)
    }
    private func acceptDownload(_ download: WKDownload, url: URL?) {
        downloadUntil = .distantPast; loading = false
        downloadNotice = nil
        let before = Set(downloads.items.map(\.id))
        downloads.accept(download, from: url)
        if let url, url.scheme == "blob" || url.scheme == "data", let item = downloads.items.first(where: { !before.contains($0.id) }) {
            pageMadeDownloads.insert(item.id)
        }
    }
    /// The person agreed to download another site's file.
    func downloadExternal(_ id: UUID) {
        guard let action = takeExternalAction(id, kind: .download) else { return }
#if DEBUG && targetEnvironment(simulator)
        if let externalDownloadStartForTesting { externalDownloadStartForTesting(action); return }
#endif
        webView.startDownload(using: URLRequest(url: action.url)) { [weak self] download in
            Task { @MainActor [weak self] in
                guard let self else { download.cancel(nil); return }
                finishExternalDownload(action, accept: { self.acceptDownload(download, url: action.url) },
                                       cancel: { download.cancel(nil) })
            }
        }
    }
    /// Keeps every finished download in Files › On My iPhone › 渥屋助理 Bot (the app's Documents, which the app treats as the
    /// person's own files), the place Android's downloads go to its Downloads folder. The app's own list keeps its copy for
    /// 分享 and 附加到對話.
    private func keep(_ item: BrowserDownloadItem) {
        guard valid, let source = item.fileURL else { return }
        do {
            let target = try BotDownloadsFolder.copy(source, named: item.fileName)
            downloadNotice = .saved(BotSavedDownload(name: target.lastPathComponent, url: target))
        } catch { downloadNotice = .unsaved(item.fileName) }
    }
    /// Only on the service's own pages, in the page's world: the website's blob: links stay readable for 60 s after it
    /// revokes them (it revokes right after the click, before a download could read them; Android keeps them 60 s too),
    /// and a file share (the HTML preview's 儲存) falls back to the website's own download, as on Android. It reads
    /// nothing, sends nothing and has no native interface.
    nonisolated static func downloadScript(_ policy: BotServiceOrigin) -> WKUserScript {
        let origin = (try? JSONSerialization.data(withJSONObject: [policy.value])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let source = """
        (function (origin) {
          if (location.origin !== origin) return;
          var revoke = URL.revokeObjectURL;
          URL.revokeObjectURL = function (url) { setTimeout(function () { revoke.call(URL, url); }, 60000); };
          if (navigator.canShare) {
            var canShare = navigator.canShare.bind(navigator);
            navigator.canShare = function (data) { return data && data.files && data.files.length ? false : canShare(data); };
          }
        })(\(origin)[0]);
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        externalNavigationStarting()
        externalNavigation = navigation; externalNavigationGeneration = externalActions.document
        mediaGate.navigationStarted(); mediaNavigation = navigation; mediaNavigationGeneration = mediaGate.document
        cancelMediaPermission()
        stopMediaCapture()
        cancelLocationRequest()
        loading = true; failed = false; certificateFailed = false; serverError = false; workspaceControlsReady = false
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let navigation, navigation === externalNavigation, let generation = externalNavigationGeneration,
           webView === self.webView, webView.url.map(service.policy.allows) == true {
            externalActions.navigationCommitted(generation)
            externalRecovery = nil
            externalNavigation = nil; externalNavigationGeneration = nil
        }
        if let navigation, navigation === mediaNavigation, let generation = mediaNavigationGeneration,
           webView === self.webView, webView.url.map(service.policy.allows) == true {
            mediaGate.navigationCommitted(generation)
        }
        pageCommits += 1; finishedAt = nil; linkBlocked = false; webLoginPrompt = false
        if serverError { serverError = false; failed = true }
        // A sign-in page was shown; the next page is the workspace, whose list opens behind the transition page. On the
        // commit, not the start: a download or an empty answer never commits and leaves the shown page as it is.
        if cover == nil, landOnList { begin(.list, list: true); transitionFrom = pageCommits - 1 }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false; finishedAt = Date()
        #if DEBUG && targetEnvironment(simulator) && WOOWTECHBOT
        let args = ProcessInfo.processInfo.arguments
        if BotWebReadingFixture.requested(args) || BotWebProfileRestartFixture.requested(args) { return }
        #endif
        if BotPushController.shared.optedIn { BotPushController.shared.schedule() }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    private func fail(_ error: Error) {
        let error = error as NSError
        guard valid, error.code != NSURLErrorCancelled else { return }
        // A link that became a download, or a file not shown in place of the website, ends that load with WebKit's
        // "frame load interrupted" (102): the page already shown stays, so it is not a failure.
        if error.domain == "WebKitErrorDomain", error.code == 102, pageCommits > 0 {
            loading = false; return
        }
        // Android: 「無法驗證服務憑證，已封鎖連線。」 for a certificate the system rejects.
        certificateFailed = error.domain == NSURLErrorDomain && (error.code == NSURLErrorSecureConnectionFailed
            || (NSURLErrorServerCertificateNotYetValid...NSURLErrorServerCertificateHasBadDate).contains(error.code)
            || error.code == NSURLErrorClientCertificateRejected || error.code == NSURLErrorClientCertificateRequired)
        loading = false; failed = true; workspaceControlsReady = false
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        externalNavigationStarting()
        mediaGate.navigationStarted(); cancelMediaPermission(); stopMediaCapture(); cancelLocationRequest()
        loading = false; failed = true; workspaceControlsReady = false
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let generation = mediaGate.document
        let originsMatch = service.policy.url.scheme == "https"
            && webView.url.map(service.policy.allows) == true
            && BotWebRequestAccess.url(of: frame).map(service.policy.allows) == true
            && mediaOriginMatches(origin) && mediaOriginMatches(frame.securityOrigin)
        requestMediaPermission(type, generation: generation, admission: { [weak self] in
            guard let self else { return false }
            return valid && cover == nil && !BotWebMediaPresentation.isObscured(self.webView)
                && mediaGate.permits(generation: generation, selected: isSelected(self),
                correctView: webView === self.webView, mainFrame: frame.isMainFrame,
                validOrigins: originsMatch && webView.url.map(service.policy.allows) == true, knownType: true)
        }, decisionHandler: decisionHandler)
    }

    /// The delegate above supplies native provenance. Tests replace only the
    /// system authorization answer and still enter through that delegate.
    private func requestMediaPermission(_ type: WKMediaCaptureType, generation: UUID,
                                admission: @escaping () -> Bool,
                                decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let devices: [AVMediaType]
        switch type {
        case .camera: devices = [.video]
        case .microphone: devices = [.audio]
        case .cameraAndMicrophone: devices = [.video, .audio]
        @unknown default: decisionHandler(.deny); return
        }
        guard admission(), dialog == nil, externalURL == nil, externalDownload == nil, locationConsent == nil else { decisionHandler(.deny); return }
        guard let id = mediaRequests.begin(generation: generation, callback: decisionHandler) else { return }
        recordMediaEvent("permission.pending")
        mediaAdmission = admission
        mediaConsent = .init(id: id, generation: generation, devices: devices)
        watchMediaPresentation()
        mediaDeadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            guard let self, mediaRequests.contains(id) else { return }
            cancelMediaPermission()
        }
    }

    func decideMediaConsent(_ id: UUID, allow: Bool) {
        guard let consent = mediaConsent, consent.id == id, mediaRequests.contains(id) else { return }
        mediaConsent = nil
        guard allow, mediaAdmission?() == true else { cancelMediaPermission(); return }
        mediaAuthorization = Task { @MainActor [weak self] in
            guard let self else { return }
            for device in consent.devices {
                guard mediaRequests.contains(id), !Task.isCancelled else { return }
                // Task execution can begin after the synchronous consent action.
                // Recheck before asking the OS, not only after its answer.
                guard mediaAdmission?() == true else { cancelMediaPermission(); return }
                recordMediaEvent(device == .video ? "system.camera.begin" : "system.microphone.begin")
                let authorized = await authorizeMedia(device)
                recordMediaEvent(authorized ? "system.allowed" : "system.denied")
                guard mediaRequests.contains(id), !Task.isCancelled else { return }
                guard authorized else { cancelMediaPermission(); return }
                // The OS alert can finish just before the scene becomes active.
                // Background, selection, navigation and timeout cancel the ticket.
                while (mediaGate.scene == .inactive || (mediaGate.scene == .active && mediaGate.stopping)),
                      mediaRequests.contains(id), !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
                guard mediaRequests.contains(id), !Task.isCancelled else { return }
                guard mediaAdmission?() == true else { cancelMediaPermission(); return }
            }
            let permitted = mediaAdmission?() == true
            mediaAdmission = nil; mediaAuthorization = nil
            mediaDeadline?.cancel(); mediaDeadline = nil
            // Only explicit website consent plus every required system permission
            // can grant. Never hand an untracked `.prompt` to WebKit.
            mediaRequests.finish(id, generation: consent.generation, allowed: permitted, prompt: .grant)
        }
    }

    // MARK: Website location (G5)

    /// Play BotWebGeolocationAndroid.request: only this service's own HTTPS origin, on the shown, selected, current
    /// page. The App asks first; only after 允許 does the system ask, and the page gets an approximate position.
    func requestWebLocation(frame: WKFrameInfo, from sourceView: WKWebView?, reply: @escaping (BotWebLocationReply) -> Void) {
        let answer = BotWebMediaAnswer(reply)
        let generation = mediaGate.document
        guard sourceView === webView, frame.webView === webView, service.policy.url.scheme == "https",
              BotWebRequestAccess.url(of: frame).map(service.policy.allows) == true,
              mediaOriginMatches(frame.securityOrigin), locationAdmits(generation),
              locationPending == nil, dialog == nil, mediaConsent == nil, mediaAuthorization == nil,
              externalURL == nil, externalDownload == nil
        else { answer.finish(.denied); return }
        let id = UUID()
        locationPending = (id, generation, answer)
        locationDeadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            self?.settleLocation(id, .denied)
        }
        if let prior = locationDecision, prior.generation == generation {
            // The page already has an answer; a yes still needs the system permission now, without asking again.
            guard prior.allowed else { settleLocation(id, .denied); return }
            locationTask = Task { @MainActor [weak self] in
                guard let self else { return }
                guard await webLocationAuthorized(ask: false) else { settleLocation(id, .denied); return }
                await deliverWebLocation(id)
            }
            return
        }
        locationConsent = .init(id: id, generation: generation, origin: service.origin)
    }

    func decideLocationConsent(_ id: UUID, allow: Bool) {
        guard let consent = locationConsent, consent.id == id, let pending = locationPending, pending.id == id else { return }
        locationConsent = nil
        guard allow, locationAdmits(pending.generation) else {
            if locationAdmits(pending.generation) { locationDecision = (pending.generation, false) }
            settleLocation(id, .denied); return
        }
        locationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let authorized = await webLocationAuthorized(ask: true)
            guard locationPending?.id == id, !Task.isCancelled else { return }
            // The system alert leaves the scene inactive for a moment.
            while mediaGate.scene == .inactive, locationPending?.id == id, !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            guard locationPending?.id == id, locationAdmits(pending.generation) else { settleLocation(id, .denied); return }
            locationDecision = (pending.generation, authorized)
            guard authorized else { settleLocation(id, .denied); return }
            await deliverWebLocation(id)
        }
    }

    private func deliverWebLocation(_ id: UUID) async {
        guard let pending = locationPending, pending.id == id, !Task.isCancelled else { return }
        let fix = await webLocationFix()
        guard locationPending?.id == id, !Task.isCancelled else { return }
        guard locationAdmits(pending.generation) else { settleLocation(id, .denied); return }
        settleLocation(id, fix.map(BotWebLocationReply.position) ?? .unavailable)
    }

    private func locationAdmits(_ generation: UUID) -> Bool {
        valid && cover == nil && mediaGate.ready && mediaGate.document == generation && isSelected(self)
            && webView.url.map(service.policy.allows) == true
    }

    private func settleLocation(_ id: UUID, _ reply: BotWebLocationReply) {
        guard let pending = locationPending, pending.id == id else { return }
        locationPending = nil
        if locationConsent?.id == id { locationConsent = nil }
        locationDeadline?.cancel(); locationDeadline = nil
        locationTask = nil
        pending.answer.finish(reply)
    }

    /// Navigation, leaving the screen, background, a crashed page or the end of the session.
    private func cancelLocationRequest() {
        guard let pending = locationPending else { return }
        locationTask?.cancel()
        settleLocation(pending.id, .denied)
    }

    private func webLocationAuthorized(ask: Bool) async -> Bool {
#if DEBUG && targetEnvironment(simulator)
        if let locationAuthorizationForTesting { return await locationAuthorizationForTesting(ask) }
#endif
        return ask ? await locationProvider.authorize() : locationProvider.authorized
    }

    private func webLocationFix() async -> BotWebLocationFix? {
#if DEBUG && targetEnvironment(simulator)
        if let locationFixForTesting { return await locationFixForTesting() }
#endif
        return await locationProvider.fix()
    }

#if DEBUG && targetEnvironment(simulator)
    /// Replaces only the system answer (`ask` is false when the page was already allowed) and the fix.
    var locationAuthorizationForTesting: ((Bool) async -> Bool)?
    var locationFixForTesting: (() async -> BotWebLocationFix?)?
    var locationPendingForTesting: Bool { locationPending != nil }
#endif

#if DEBUG && targetEnvironment(simulator)
    var externalRecoveryLoadForTesting: ((URL) -> Void)?
    var externalDownloadStartForTesting: ((BotWebExternalActions.Action) -> Void)?
    var externalOpenCompletionForTesting: ((UUID) -> Void)?
    var externalReadyForTesting: Bool { externalActions.ready && externalSelected }
    var mediaAuthorizationForTesting: ((AVMediaType) async -> Bool)?
    var mediaReadyForTesting: Bool { mediaGate.ready }
    private(set) var mediaTraceForTesting: [String] = []
    private let mediaTraceStart = ProcessInfo.processInfo.systemUptime
    private let mediaDiagnosticsEnabled = BotMobileCapabilityFixture.namespace(ProcessInfo.processInfo.arguments) != nil
    private var mediaDiagnosticLines = 0

    /// At most 256 fixed-schema lines per fixture session. Additional stop
    /// observations stay out of the UI receipt so logging cannot grow its layout.
    private func recordMediaDiagnostic(_ event: StaticString) {
        guard mediaDiagnosticsEnabled, mediaDiagnosticLines < 256 else { return }
        mediaDiagnosticLines += 1
        func captureName(_ state: WKMediaCaptureState) -> String {
            switch state {
            case .none: return "none"
            case .active: return "active"
            case .muted: return "muted"
            @unknown default: return "unknown"
            }
        }
        let scene: String
        switch mediaGate.scene {
        case .unknown: scene = "unknown"
        case .active: scene = "active"
        case .inactive: scene = "inactive"
        case .background: scene = "background"
        }
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - mediaTraceStart) * 1000)
        let line = "BOT_MEDIA_DIAG_V1 ms=\(elapsed) event=\(event)"
            + " camera=\(captureName(webView.cameraCaptureState)) microphone=\(captureName(webView.microphoneCaptureState))"
            + " ready=\(mediaGate.ready) stopping=\(mediaGate.stopping) visible=\(mediaGate.visible)"
            + " scene=\(scene) obscured=\(BotWebMediaPresentation.isObscured(webView))"
        NSLog("%@", line)
    }
#endif
    /// Bounded, local simulator diagnostics; no URLs, identities or page input.
    private func recordMediaEvent(_ event: StaticString) {
#if DEBUG && targetEnvironment(simulator)
        if mediaTraceForTesting.count == 64 { mediaTraceForTesting.removeFirst() }
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - mediaTraceStart) * 1000)
        mediaTraceForTesting.append("\(elapsed):\(event)")
        recordMediaDiagnostic(event)
#endif
    }
    private func authorizeMedia(_ device: AVMediaType) async -> Bool {
#if DEBUG && targetEnvironment(simulator)
        if let mediaAuthorizationForTesting { return await mediaAuthorizationForTesting(device) }
#endif
        switch AVCaptureDevice.authorizationStatus(for: device) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: device)
        default: return false
        }
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard valid, mediaConsent == nil, mediaAuthorization == nil, locationConsent == nil, BotWebRequestAccess.url(of: frame).map(service.policy.allows) == true else { completionHandler(); return }
        dialog?.finish(nil)
        dialog = .init(title: Self.pageTitle(frame), message: message, kind: .alert, finish: { _ in completionHandler() })
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard valid, mediaConsent == nil, mediaAuthorization == nil, locationConsent == nil, BotWebRequestAccess.url(of: frame).map(service.policy.allows) == true else { completionHandler(false); return }
        dialog?.finish(nil)
        dialog = .init(title: Self.pageTitle(frame), message: message, kind: .confirm, finish: { completionHandler($0 != nil) })
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        guard valid, mediaConsent == nil, mediaAuthorization == nil, locationConsent == nil, BotWebRequestAccess.url(of: frame).map(service.policy.allows) == true else { completionHandler(nil); return }
        dialog?.finish(nil)
        dialog = .init(title: Self.pageTitle(frame), message: prompt, kind: .input(defaultText ?? ""), finish: completionHandler)
    }
    private static func pageTitle(_ frame: WKFrameInfo) -> String? {
        let origin = frame.securityOrigin
        guard !origin.host.isEmpty else { return nil }
        return origin.protocol + "://" + origin.host + (origin.port == 0 ? "" : ":\(origin.port)")
    }
}

struct BotWebMediaConsent: Identifiable {
    let id: UUID
    let generation: UUID
    let devices: [AVMediaType]
}

struct BotWebDialog: Identifiable {
    enum Kind { case alert, confirm, input(String) }
    let id = UUID()
    /// The asking page as scheme://host (Android's "The page at … says:").
    var title: String?
    let message: String
    let kind: Kind
    let finish: (String?) -> Void
}

/// Notes each touch on the page without taking it (it fails at once), like Android's initial-pass pointer input.
private final class BotTouchRecorder: UIGestureRecognizer {
    var touched: () -> Void = {}
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { touched(); state = .failed }
}

struct BotWebSurface: View {
    let session: BotWebSession
    var body: some View {
        BotWebSurfaceView(session: session)
            .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

/// Keep the SwiftUI host stable and let UIKit size only WK above the docked
/// keyboard. A full-height WK view with prevented focus reveal can leave a
/// fixed editor obscured (CI 47053914315). The separately gated focus policy
/// addresses reveal; this layout supplies the shorter document viewport.
/// No page focus, selection, content, scroll offsets or insets are rewritten here.
private struct BotWebSurfaceView: UIViewRepresentable {
    let session: BotWebSession
    func makeUIView(context: Context) -> BotWebKeyboardContainer {
        let container = BotWebKeyboardContainer()
        let recorder = BotTouchRecorder(target: nil, action: nil)
        recorder.cancelsTouchesInView = false; recorder.delaysTouchesBegan = false; recorder.delaysTouchesEnded = false
        container.addGestureRecognizer(recorder)
        return container
    }
    func updateUIView(_ container: BotWebKeyboardContainer, context: Context) {
        let web = session.webView
        for case let recorder as BotTouchRecorder in container.gestureRecognizers ?? [] {
            recorder.touched = { [weak session] in session?.touchedAt = Date() }
        }
        container.accessibilityIdentifier = "bot.surface.\(session.service.id)"
        container.backgroundColor = BotWebSession.prePaintColor
        web.isOpaque = false
        web.backgroundColor = BotWebSession.prePaintColor
        web.scrollView.backgroundColor = BotWebSession.prePaintColor
        guard container.subviews.first !== web else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        // Detaching also removes constraints to the previous container, so a
        // cached WK view can move here without retaining its old anchors.
        web.removeFromSuperview()
        web.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(web)
        container.host(web)
    }
    static func dismantleUIView(_ container: BotWebKeyboardContainer, coordinator: ()) {
        // Remove only children still owned by THIS presentation. A cached WKWebView
        // might already have been mounted in a newer presentation during dismissal.
        container.subviews.forEach { $0.removeFromSuperview() }
    }
}

/// The page's container: WK fills it, and only this app's own docked keyboard
/// (across the window's bottom edge, of plausible height; ChatKeyboardReserve,
/// as the chat column uses) shortens WK by the part of the container it covers.
/// A floating, split or undocked keyboard, another app's keyboard, or none
/// leaves WK the container's full height.
///
/// This replaced pinning WK to `keyboardLayoutGuide.topAnchor`
/// (usesBottomSafeArea = false, followsUndockedKeyboard = false). In CI
/// 52249184489 (iPhone 17, iOS 26.2) that guide left WK 34 pt short of its
/// container after the keyboard was dismissed (WK 700 in a 734 container, the
/// home indicator's height; 734 before the field was focused), so the page no
/// longer reached the bottom. The keyboard's own frame notifications give the
/// same docked rule without that remainder.
private final class BotWebKeyboardContainer: UIView {
    private var webBottom: NSLayoutConstraint?
    /// This app's docked keyboard in window coordinates, or nil.
    private var keyboardInWindow: CGRect?
    private var animationDuration = 0.25

    override init(frame: CGRect) {
        super.init(frame: frame)
        observeKeyboard()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        observeKeyboard()
    }

    private func observeKeyboard() {
        for name in [UIResponder.keyboardWillChangeFrameNotification,
                     UIResponder.keyboardDidChangeFrameNotification,
                     UIResponder.keyboardWillHideNotification,
                     UIResponder.keyboardDidHideNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: name, object: nil)
        }
    }

    /// Pins a just-added WK view to every edge; the bottom moves with the keyboard.
    func host(_ web: UIView) {
        let bottom = web.bottomAnchor.constraint(equalTo: bottomAnchor)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: topAnchor),
            web.leadingAnchor.constraint(equalTo: leadingAnchor),
            web.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottom,
        ])
        webBottom = bottom
        applyOverlap(animated: false)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyOverlap(animated: false)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The container itself moved or resized under an open keyboard; set only on a change.
        applyOverlap(animated: false)
    }

    @objc private func keyboardChanged(_ notification: Notification) {
        let hiding = notification.name == UIResponder.keyboardWillHideNotification
            || notification.name == UIResponder.keyboardDidHideNotification
        let local = (notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? NSNumber)?.boolValue ?? true
        if let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue,
           duration > 0, duration < 2 {
            animationDuration = duration
        }
        var docked: CGRect?
        if !hiding, local, let window,
           let end = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue {
            // Keyboard frames are in screen coordinates; a window may be smaller.
            let frame = window.convert(end, from: window.screen.coordinateSpace)
            if ChatKeyboardReserve.isPlausible(frame, in: window.bounds) { docked = frame }
        }
        keyboardInWindow = docked
        applyOverlap(animated: true)
    }

    /// The height of the container under the docked keyboard, from 0 to the container's height.
    private var overlap: CGFloat {
        guard let keyboardInWindow, let window else { return 0 }
        let bottom = convert(bounds, to: window).maxY
        return min(bounds.height, ChatKeyboardReserve.height(viewBottom: bottom, keyboardTop: keyboardInWindow.minY))
    }

    private func applyOverlap(animated: Bool) {
        guard let webBottom else { return }
        let constant = -overlap
        guard abs(webBottom.constant - constant) > 0.5 else { return }
        webBottom.constant = constant
        guard animated, window != nil else { return }
        UIView.animate(withDuration: animationDuration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.layoutIfNeeded()
        }
    }
}

struct BotServiceScreen: View {
    @ObservedObject var web: BotWebSession
    @ObservedObject var chat: ChatSession
    @ObservedObject var notifications: TaskNotificationStore
    let localizer: AppLocalizer
    let close: () -> Void
    let attach: (URL) async -> Bool
    @ObservedObject private var workspace = BotWorkspaceStore.shared
    @State private var showsDownloads = false
    @State private var showsPairing = false
    @State private var promptText = ""
    @State private var showsServices = false
    @State private var showsNotifications = false
    @State private var showsManage = false
    @State private var retiring: Retirement?
    @State private var busy = false
    @State private var serviceFollowUp: ServiceFollowUp?
    /// A kept download opened from the status line (開啟).
    @State private var preview: ChatAttachmentPreviewTarget?
    private enum ServiceFollowUp { case local, service(UUID, manage: Bool), web(UUID, URL?), manage, downloads, pairing, share }
    @State private var sharing = false
    /// The service's address waiting for 開啟 in Play's external-link question (G10).
    @State private var browserOption: URL?
    private struct Retirement: Identifiable { let remove: Bool; var id: Bool { remove } }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    private var palette: MikaVisualPalette { MikaVisualPalette(colorScheme) }
    private func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }

    /// Android's status row above the page: 12 pt ink text and 重試; the page (WebKit's or the server's error page) stays
    /// visible under it.
    private var failureRow: some View {
        HStack(spacing: 8) {
            Text(web.certificateFailed ? t("無法驗證服務憑證，已封鎖連線。", "The service certificate could not be verified. Connection blocked.")
                                       : t("無法載入服務，請檢查網址與網路後重試。", "Unable to load the service. Check the address and network, then retry."))
                .scaledFont(size: 12).foregroundStyle(palette.ink).frame(maxWidth: .infinity, alignment: .leading)
            Button(t("重試", "Retry"), action: web.retry).scaledFont(size: 14, weight: .medium)
                .foregroundStyle(palette.accent).frame(minHeight: 40).accessibilityIdentifier("bot.retry")
        }
        .padding(.horizontal, 12)
        .background(palette.background)
    }

    /// Android: 「此連結不屬於設定的服務，或格式無效。」 in the status row (bot_services_navigation_blocked).
    private var blockedRow: some View {
        HStack(spacing: 8) {
            Text(t("此連結不屬於設定的服務，或格式無效。", "This link is outside the configured service or is invalid."))
                .scaledFont(size: 12).foregroundStyle(palette.ink).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("bot.linkBlocked")
            Button(t("知道了", "OK")) { web.linkBlocked = false }.scaledFont(size: 14, weight: .medium)
                .foregroundStyle(palette.accent).frame(minHeight: 40).accessibilityIdentifier("bot.linkBlocked.dismiss")
        }
        .padding(.horizontal, 12)
        .background(palette.background)
    }

    /// Play's App Store notices (BotServiceActivity.kt:290-297): on a sign-in page or after a blocked link, its help text
    /// and 「在瀏覽器開啟服務網站」, which asks first like any external link; on a sign-in page, the note to finish there.
    @ViewBuilder private var browserOptionRows: some View {
        if let url = web.browserOptionURL {
            VStack(alignment: .leading, spacing: 0) {
                Text(localizer.text(.botWebBrowserOptionHelp))
                    .scaledFont(size: 12).foregroundStyle(palette.ink).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("bot.browserOption.help")
                Button(localizer.text(.botWebOpenServiceInBrowser)) { browserOption = url }
                    .scaledFont(size: 14, weight: .medium).foregroundStyle(palette.accent).frame(minHeight: 40)
                    .accessibilityIdentifier("bot.browserOption.open")
            }
            .padding(.horizontal, 12).background(palette.background)
        }
        if web.webLoginPrompt {
            Text(localizer.text(.botWebLoginPrompt))
                .scaledFont(size: 12).foregroundStyle(palette.ink).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 4).background(palette.background)
                .accessibilityIdentifier("bot.loginPrompt")
        }
    }

    private func externalRecoveryRow(_ document: UUID) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(t("頁面導覽尚未完成，外部連結已暫停。請先複製未送出的草稿；重新載入會清除目前網頁內容。",
                   "External links are paused after an unfinished navigation. Copy any unsent draft first; reloading clears the current page."))
                .scaledFont(size: 12).foregroundStyle(palette.ink)
                .accessibilityIdentifier("bot.externalRecovery.message")
            HStack {
                Button(t("暫不重新載入", "Keep this page")) { web.dismissExternalRecovery(document) }
                    .accessibilityIdentifier("bot.externalRecovery.cancel")
                Spacer()
                Button(t("重新載入網頁", "Reload page")) { web.reloadForExternalActions(document) }
                    .accessibilityIdentifier("bot.externalRecovery.reload")
            }.scaledFont(size: 14, weight: .medium).frame(minHeight: 44)
        }.padding(.horizontal, 12).background(palette.background)
    }

    var body: some View {
        let external = web.externalAction
        ZStack {
            // The page colour fills the status-bar and home-indicator strips around the website (Android: the Scaffold's colour).
            palette.background.ignoresSafeArea()
            // Under the transition page the page is not there for VoiceOver either.
            BotWebSurface(session: web).id(web.service.profileID).accessibilityHidden(web.cover != nil)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if web.cover == nil {
                VStack(spacing: 0) {
                    if !web.workspaceControlsReady { header }
                    // Android's linear indicator while a page loads.
                    if web.loading { BotLinearProgress().accessibilityIdentifier("bot.loading") }
                    if web.failed || web.externalOpenFailed { failureRow }
                    if let request = web.externalRecovery { externalRecoveryRow(request.id) }
                    else if web.linkBlocked { blockedRow }
                    browserOptionRows
                    // Android's status line for downloads, over the website's own controls too.
                    BotDownloadStatusLine(web: web, downloads: web.downloads, localizer: localizer) { preview = .init(url: $0) }
                }
            }
        }
        .overlay {
            // It covers at once and fades out onto the bot list (Android: no enter transition, a 220 ms fade-out).
            ZStack {
                if let cover = web.cover {
                    BotServiceTransition(name: web.service.name, text: transitionText(cover), backLabel: t("返回", "Back"), back: close)
                        .transition(BotCoverTransition())
                }
            }.animation(.easeOut(duration: 0.22), value: web.cover == nil)
        }
        .tint(palette.accent)
        .modifier(BrowserDownloadPresentations(manager: web.downloads, chat: chat, showsList: $showsDownloads,
                                               localizer: localizer, attach: attach, showsNote: false))
        .sheet(item: $preview) { target in ChatAttachmentPreview(url: target.url) { preview = nil } }
        .task(id: web.transitionID) { await web.runTransition(dark: colorScheme == .dark, localizer: localizer) }
        .onChange(of: scenePhase, initial: true) { _, phase in web.mediaSceneChanged(phase) }
        .onChange(of: web.service.profileID, initial: true) { _, _ in
            web.mediaSceneChanged(scenePhase)
            web.enterMediaScreen()
        }
        .task(id: "\(colorScheme)-\(scenePhase)-\(localizer.language)") {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await web.refreshWorkspaceAppearance(dark: colorScheme == .dark, localizer: localizer)
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .onAppear {
            web.mediaSceneChanged(scenePhase)
            web.enterMediaScreen()
            // Every way in opens a page (`BotWorkspaceStore.openService`, a push target); this only guards a page never opened.
            if !web.started { web.openList() }
            // A service's own "…" in the switcher opens this screen with its manage sheet.
            if workspace.manageOnOpen { workspace.manageOnOpen = false; showsManage = true }
        }
        .onDisappear { web.leaveMediaScreen() }
        .onChange(of: web.presentationAction) { _, action in
            guard let action else { return }; web.presentationAction = nil
            guard !showsServices, !showsNotifications, !showsPairing, !showsDownloads, !showsManage,
                  web.dialog == nil, web.externalURL == nil, web.externalDownload == nil, retiring == nil,
                  browserOption == nil else { return }
            switch action {
            case .services: showsServices = true
            // A page's own woowtech-ui://notifications link does nothing while bot push is off.
            case .notifications: if AppEditionFeatures.botPush { showsNotifications = true }
            }
        }
        .sheet(isPresented: $showsServices, onDismiss: finishServiceSwitch) {
            BotServicesSheet(workspace: workspace, localizer: localizer, selectedID: web.service.id,
                             onLocal: { queue(.local) },
                             onOpen: { id in if id == web.service.id { showsServices = false } else { queue(.service(id, manage: false)) } },
                             onManage: { id in if id == web.service.id { queue(.manage) } else { queue(.service(id, manage: true)) } },
                             onWebOpen: { id, url in queue(.web(id, url)) },
                             onClose: { showsServices = false })
        }
        .sheet(isPresented: $showsNotifications) {
            BotNotificationsSheet(localizer: localizer) { showsNotifications = false }
        }
        .sheet(isPresented: $showsManage, onDismiss: finishServiceSwitch) {
            BotManageSheet(service: web.service, localizer: localizer,
                           scan: { queue(.pairing) }, reload: { showsManage = false; web.retry() },
                           downloads: { queue(.downloads) },
                           share: { queue(.share) },
                           disconnect: { showsManage = false; try? workspace.setEnabled(web.service.id, false) },
                           logout: { showsManage = false; retiring = .init(remove: false) },
                           remove: { showsManage = false; retiring = .init(remove: true) },
                           close: { showsManage = false })
        }
        .sheet(isPresented: $sharing) { BotShareSheet(text: web.service.origin).presentationDetents([.medium, .large]) }
        .sheet(isPresented: $showsPairing) {
            BotWebConnectView(workspace: workspace, localizer: localizer, existing: web.service, fixedOrigin: web.service.origin) { id, url in
                showsPairing = false
                workspace.openWebService(id, pairingURL: url)
            }
        }
        .botDialog(isPresented: retiring != nil || web.externalURL != nil || web.externalDownload != nil || web.mediaConsent != nil
                       || web.locationConsent != nil || browserOption != nil,
                   dismiss: {
                       if let consent = web.mediaConsent { web.decideMediaConsent(consent.id, allow: false) }
                       if let consent = web.locationConsent { web.decideLocationConsent(consent.id, allow: false) }
                       retiring = nil; browserOption = nil; web.cancelExternalAction(external?.id)
                   }) {
            if let consent = web.locationConsent {
                // Play bot_web_location_*: the App asks before the system does (G5).
                BotDialogSurface {
                    BotDialogTitle(text: localizer.text(.botWebLocationTitle))
                    BotDialogBody(text: localizer.text(.botWebLocationExplain(origin: consent.origin)))
                    HStack(spacing: 10) {
                        BotDialogButton(title: localizer.text(.botWebLocationDeny), kind: .dismiss, identifier: "bot.location.deny") {
                            web.decideLocationConsent(consent.id, allow: false)
                        }
                        BotDialogButton(title: localizer.text(.botWebLocationAllow), kind: .confirm, identifier: "bot.location.allow") {
                            web.decideLocationConsent(consent.id, allow: true)
                        }
                    }.padding(.top, 24)
                }
            } else if let consent = web.mediaConsent {
                BotDialogSurface {
                    BotDialogTitle(text: t("允許網站使用相機或麥克風？", "Allow website camera or microphone access?"))
                    BotDialogBody(text: web.service.origin)
                    BotDialogBody(text: consent.devices.count == 2
                        ? t("相機與麥克風", "Camera and microphone")
                        : consent.devices.first == .video ? t("相機", "Camera") : t("麥克風", "Microphone"))
                    HStack(spacing: 10) {
                        BotDialogButton(title: t("不允許", "Don't Allow"), kind: .dismiss, identifier: "bot.media.deny") {
                            web.decideMediaConsent(consent.id, allow: false)
                        }
                        BotDialogButton(title: t("允許", "Allow"), kind: .confirm, identifier: "bot.media.allow") {
                            web.decideMediaConsent(consent.id, allow: true)
                        }
                    }.padding(.top, 24)
                }
            } else if let retiring {
                BotRetireDialog(remove: retiring.remove, localizer: localizer, confirm: { retire(retiring) }, cancel: { self.retiring = nil })
            } else if let url = browserOption {
                // Play's App Store edition: the host with its port and the note that the browser signs in on its own.
                BotDialogSurface {
                    BotDialogTitle(text: t("在外部瀏覽器開啟連結？", "Open link in your browser?"))
                    BotDialogBody(text: BotWebSession.externalHost(url))
                    BotDialogBody(text: localizer.text(.botWebExternalSessionNotice))
                    HStack(spacing: 10) {
                        BotDialogButton(title: t("取消", "Cancel"), kind: .dismiss, identifier: "bot.browserOption.cancel") { browserOption = nil }
                        BotDialogButton(title: t("開啟", "Open"), kind: .confirm, identifier: "bot.browserOption.confirm") {
                            browserOption = nil
                            web.openServiceInBrowser(url) { url, completion in openURL(url, completion: completion) }
                        }
                    }.padding(.top, 24)
                }
            } else if let external, external.kind == .open {
                BotDialogSurface {
                    BotDialogTitle(text: t("在外部瀏覽器開啟連結？", "Open link in your browser?"))
                    // Play's App Store edition: the host with its port and the browser's own sign-in (BotServiceActivity.kt:439-443);
                    // its other builds show the host alone.
                    if AppEditionFeatures.serviceBrowserOption {
                        BotDialogBody(text: BotWebSession.externalHost(external.url))
                        BotDialogBody(text: localizer.text(.botWebExternalSessionNotice))
                    } else {
                        BotDialogBody(text: external.url.host ?? "")
                    }
                    HStack(spacing: 10) {
                        BotDialogButton(title: t("取消", "Cancel"), kind: .dismiss, identifier: "bot.external.cancel") { web.cancelExternalAction(external.id) }
                        BotDialogButton(title: t("開啟", "Open"), kind: .confirm, identifier: "bot.external.open") {
                            web.confirmExternalOpen(external.id) { url, completion in openURL(url, completion: completion) }
                        }
                    }.padding(.top, 24)
                }
            } else if let external, external.kind == .download {
                // Android: another site's file is downloaded only after the person agrees; its name and site are shown.
                BotDialogSurface {
                    BotDialogTitle(text: t("下載其他網站的檔案？", "Download a file from another site?"))
                    BotDialogBody(text: [external.url.lastPathComponent.isEmpty || external.url.lastPathComponent == "/" ? nil : external.url.lastPathComponent, external.url.host]
                        .compactMap { $0 }.joined(separator: "\n"))
                    HStack(spacing: 10) {
                        BotDialogButton(title: t("取消", "Cancel"), kind: .dismiss, identifier: "bot.externalDownload.cancel") { web.cancelExternalAction(external.id) }
                        BotDialogButton(title: t("下載", "Download"), kind: .confirm, identifier: "bot.externalDownload.download") {
                            web.downloadExternal(external.id)
                        }
                    }.padding(.top, 24)
                }
            }
        }
        .disabled(busy)
        .alert(web.dialog?.title ?? web.service.origin, isPresented: Binding(get: { web.dialog != nil }, set: { _ in }), presenting: web.dialog) { dialog in
            if case .input = dialog.kind { TextField(t("輸入內容", "Input"), text: $promptText) }
            Button(t("確定", "OK")) { dialog.finish(promptText); web.dialog = nil; promptText = "" }
            if case .alert = dialog.kind {} else {
                Button(t("取消", "Cancel"), role: .cancel) { dialog.finish(nil); web.dialog = nil; promptText = "" }
            }
        } message: { Text(String($0.message.prefix(4000))) }
        .onChange(of: web.dialog?.id) { _, _ in
            if case .input(let value) = web.dialog?.kind { promptText = value }
        }
    }

    /// A page that is not the woowtechbot workspace (sign-in, other sites) keeps a bar of its own in the app's style (Android):
    /// services, the name and address, more. iOS has no system back, so the way out of the service stays on the left.
    private var header: some View {
        HStack(spacing: 0) {
            BotRoundButton(symbol: "chevron.left", label: t("返回", "Back"), identifier: "bot.back", action: close)
            BotRoundButton(symbol: "arrow.left.arrow.right", label: t("服務", "Services"), identifier: "bot.switch") { showsServices = true }
            VStack(spacing: 0) {
                Text(web.service.name).scaledFont(size: 15, weight: .semibold).foregroundStyle(palette.ink)
                Text(web.service.origin).scaledFont(size: 12).foregroundStyle(palette.hintInk)
            }
            .lineLimit(1).frame(maxWidth: .infinity).padding(.horizontal, 8).accessibilityElement(children: .combine)
            BotRoundButton(symbol: "ellipsis", label: t("更多", "More"), identifier: "bot.menu") { showsManage = true }
        }
        .padding(.horizontal, 8).frame(minHeight: 64).background(palette.background)
    }
    private func transitionText(_ cover: BotTransitionText) -> String {
        switch cover {
        case .list: t("正在打開機器人列表…", "Opening the bot list…")
        case .chat: t("正在打開對話…", "Opening the conversation…")
        case .reload: t("正在重新載入…", "Reloading…")
        case .resume: t("正在回到剛才的畫面…", "Returning to where you were…")
        }
    }

    private func retire(_ action: Retirement) {
        retiring = nil; busy = true
        Task {
            defer { busy = false }
            do { try await workspace.retire(web.service.id, remove: action.remove) }
            catch { workspace.notice = .changesUnsaved }
        }
    }
    private func queue(_ followUp: ServiceFollowUp) {
        serviceFollowUp = followUp
        if showsManage { showsManage = false }
        if showsServices { showsServices = false }
    }
    private func finishServiceSwitch() {
        guard let action = serviceFollowUp else { return }; serviceFollowUp = nil
        switch action {
        case .local: close()
        case .service(let id, let manage): workspace.openService(id, manage: manage)
        case .web(let id, let url): workspace.openWebService(id, pairingURL: url)
        case .manage: showsManage = true
        case .downloads: showsDownloads = true
        case .pairing: showsPairing = true
        case .share: sharing = true
        }
    }
}

/// Shown while a service opens, instead of the website's own connecting screen and a bare bar with the address (Android
/// `ServiceTransition`): the page colour, the robot tile, the service name and a quiet spinner. It takes the taps meant for
/// the page under it. iOS has no system back, so a round back button stays at the top left.
private struct BotServiceTransition: View {
    let name: String
    let text: String
    let backLabel: String
    let back: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        VStack(spacing: 0) {
            BotAvatar(avatar: BotConversationAvatar()).frame(width: 56, height: 56).accessibilityHidden(true)
            Text(name).scaledFont(size: 17, weight: .semibold).foregroundStyle(palette.ink).lineLimit(1).padding(.top, 16)
            Text(text).scaledFont(size: 14).foregroundStyle(palette.secondaryInk).multilineTextAlignment(.center)
                .padding(.top, 6).accessibilityIdentifier("bot.transition")
            BotSpinner(color: palette.hintInk).frame(width: 20, height: 20).padding(.top, 20).accessibilityHidden(true)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
        .contentShape(Rectangle())
        .onTapGesture {}
        .overlay(alignment: .topLeading) {
            BotRoundButton(symbol: "chevron.left", label: backLabel, identifier: "bot.transition.back", action: back)
                .padding(.horizontal, 8).frame(height: 64)
        }
    }
}

/// Android's small indeterminate CircularProgressIndicator (no track): an arc that grows and shrinks while it turns.
/// In at once; out with a fade that no longer takes touches, so a tap on a bot right after the reveal reaches the page.
private struct BotCoverTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.opacity(phase == .didDisappear ? 0 : 1).allowsHitTesting(phase != .didDisappear)
    }
}

private struct BotSpinner: View {
    let color: Color
    var body: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let cycle = (time / 1.332).truncatingRemainder(dividingBy: 1)
            Circle().trim(from: 0, to: 0.06 + 0.66 * (0.5 - 0.5 * cos(cycle * 2 * .pi)))
                .stroke(color, style: StrokeStyle(lineWidth: 2))
                .rotationEffect(.degrees((time * 300).truncatingRemainder(dividingBy: 360) + cycle * 270))
                .padding(1)
        }
    }
}
#endif
