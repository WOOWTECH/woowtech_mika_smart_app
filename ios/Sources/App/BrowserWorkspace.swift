import AssistantBrowser
import AssistantPersistence
import Combine
import Foundation
import WebKit

struct BrowserPageDialog: Identifiable {
    enum Kind { case alert, confirm, prompt }
    let id = UUID()
    let kind: Kind
    let host: String
    let message: String
    let initial: String
}

/// b14's short notice at the bottom (Play's toast after 登入好了), gone after two seconds.
struct BrowserSiteNotice: Equatable {
    let id = UUID()
    let text: AppText
}

@MainActor
final class BrowserWorkspace: ObservableObject {
    @Published private(set) var library = BrowserLibraryState()
    @Published private(set) var selected: BrowserSession
    @Published private(set) var errorText: AppText?
    var error: String? { errorText.map { AppLocalizer(language: .traditionalChinese).text($0) } }
    @Published private(set) var siteModeNoticeText: AppText?
    var siteModeNotice: String? { siteModeNoticeText.map { AppLocalizer(language: .traditionalChinese).text($0) } }
    @Published private(set) var available = false
    @Published private(set) var websiteRecords: [WKWebsiteDataRecord] = []
    @Published private(set) var isClearingWebsiteData = false
    /// Memory › Saved data › Website sign-ins shows its list over the browser.
    @Published var presentsSignIns = false
    @Published private(set) var siteNotice: BrowserSiteNotice?
    /// Play's UserBrowser.looks: the websites' names and icons (BrowserSiteLooks), next to the library.
    let siteLooks: BrowserSiteLooks
    /// What `siteLooks` holds now, so the start page and the page bar draw again when a name or icon arrives.
    @Published private(set) var siteLookEntries: [String: BrowserSiteLook] = [:]
    /// Hosts whose icon is being fetched now.
    private var siteIconFetches = Set<String>()
    private var signInConfirmation: UUID?
    private var sessions: [UUID: BrowserSession] = [:]
    private var websiteRecordRevision = UUID()
    private var vault: EncryptedLearningFile?
    let websiteDataStore: WKWebsiteDataStore
    /// Every tab's downloads, and a web task page's while the person has it.
    let downloads: BrowserDownloadManager
    /// The page lent to a task asked on it (b6, Android UserBrowser.loans).
    let pageLoans = BrowserPageLoans<BrowserSession>()
    #if DEBUG
    private var uploadFixtureStarted = false
    private var loginFixtureStarted = false
    #endif

    init(dataStore injectedDataStore: WKWebsiteDataStore? = nil,
         arguments: [String] = ProcessInfo.processInfo.arguments) {
        var dataStore = WKWebsiteDataStore.default()
        var scope = "personal"
        var reset = false
        var invalidTestScope = false
        #if DEBUG
        let args = arguments
        if args.contains("-UITestMode") || args.contains("-LiveModelUITest") || args.contains("-LiveBrowserUITest") {
            let flag = args.contains("-LiveModelUITest") ? "-LiveModelUITestNamespace" : "-UITestNamespace"
            if let index = args.firstIndex(of: flag), args.indices.contains(index + 1), let id = UUID(uuidString: args[index + 1]) {
                scope = "test-" + id.uuidString
                #if os(iOS)
                dataStore = WKWebsiteDataStore(forIdentifier: id)
                #else
                dataStore = .nonPersistent()
                #endif
                reset = args.contains("-UITestResetStorage") || args.contains("-LiveModelUITestCleanup")
            } else { invalidTestScope = true; dataStore = .nonPersistent() }
        }
        #endif
        if let injectedDataStore { dataStore = injectedDataStore }
        websiteDataStore = dataStore
        #if os(iOS)
        // 網路代理 (B7): the browser and its web tasks load through the proxy, as Play's WebViews do.
        WebProxy.register(dataStore)
        #endif
        // Before 2026-11-14 downloads were kept in Application Support; that
        // folder is not used any more, so remove what an upgrade left.
        Self.removeLegacyDownloads()
        // A test namespace gets its own folder, never the person's downloads.
        downloads = scope == "personal" && !invalidTestScope ? .live()
            : BrowserDownloadManager(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("Downloads-" + scope + "-" + UUID().uuidString, isDirectory: true))
        selected = BrowserSession(dataStore: dataStore)
        // Play keeps browser_sites.json and browser_icons beside its recent pages; here beside the library, the names
        // in their own encrypted vault. Made before the library loads, so every stored property is set by then.
        var sitesFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserSites-" + UUID().uuidString, isDirectory: true)
        if !invalidTestScope, let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                                          appropriateFor: nil, create: true) {
            sitesFolder = support.appendingPathComponent("BrowserLibrary/" + scope + "/Sites", isDirectory: true)
            if reset { try? FileManager.default.removeItem(at: sitesFolder) }
        }
        siteLooks = BrowserSiteLooks(directory: sitesFolder, store: BrowserSiteLookVault(folder: sitesFolder,
            keys: LearningKeychainStore(service: "io.woowtech.assistant.browser.sites." + scope)))
        siteLookEntries = siteLooks.entries
        do {
            guard !invalidTestScope else { throw BrowserLibraryError.invalidState }
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true).appendingPathComponent("BrowserLibrary/" + scope, isDirectory: true)
            let file = EncryptedLearningFile(url: root.appendingPathComponent("library.vault"),
                keys: LearningKeychainStore(service: "io.woowtech.assistant.browser.library." + scope))
            if reset {
                if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
            }
            vault = file // Retain the same vault for explicit recovery after a failed load.
            let lease = try file.acquireExclusiveAccess(nonBlocking: true)
            defer { lease.release() }
            var loaded = try file.load(BrowserLibraryState.self) ?? BrowserLibraryState()
            try loaded.validate()
            #if DEBUG
            if scope != "personal", BrowserSitesFixture.seed(&loaded, arguments: arguments) {
                try loaded.validate(); try file.save(loaded)
            }
            #endif
            library = loaded; vault = file; available = true
        } catch { self.errorText = .browserReadError }
        selected = makeSession(id: library.selectedID)
        pageLoans.onChange = { [weak self] in self?.objectWillChange.send() }
        followSiteLooks()
        if reset {
            isClearingWebsiteData = true
            dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
                self?.isClearingWebsiteData = false
            }
        }
        // Restore metadata only. The browser opens on its start page.
    }

    /// Exercise actual workspace persistence with an isolated file/key store.
    /// Does not open the personal profile or Keychain.
    init(dataStore: WKWebsiteDataStore, vault: EncryptedLearningFile) {
        websiteDataStore = dataStore
        #if os(iOS)
        WebProxy.register(dataStore)
        #endif
        downloads = BrowserDownloadManager(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("Downloads-" + UUID().uuidString, isDirectory: true))
        selected = BrowserSession(dataStore: dataStore)
        siteLooks = BrowserSiteLooks(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserSites-" + UUID().uuidString, isDirectory: true))
        self.vault = vault
        do {
            let lease = try vault.acquireExclusiveAccess(nonBlocking: true)
            defer { lease.release() }
            let loaded = try vault.load(BrowserLibraryState.self) ?? BrowserLibraryState()
            try loaded.validate()
            library = loaded; self.vault = vault; available = true
        } catch { self.errorText = .browserReadError }
        selected = makeSession(id: library.selectedID)
        pageLoans.onChange = { [weak self] in self?.objectWillChange.send() }
        followSiteLooks()
    }

    @discardableResult
    func setManualSiteMode(_ mode: BrowserManualSiteMode) -> Bool {
        guard !isClearingWebsiteData, let host = selected.manualSiteModeHost else { return false }
        siteModeNoticeText = nil
        let previous = library.userSiteModes
        guard update({ try $0.setManualSiteMode(mode, for: host) }) else { return false }
        // Like Play's setDesktop, choosing a version ends 給渥屋助理登入 (b14).
        selected.signInFor = nil
        var reloading = false
        for session in sessions.values {
            let pageHost = session.loadedURL?.host
            if session === selected || previous.mode(for: pageHost) != library.userSiteModes.mode(for: pageHost) {
                let changed = previous.mode(for: pageHost) != library.userSiteModes.mode(for: pageHost)
                let applied = session.manualSiteModeDidChange(applyToCurrentDocument: session === selected && changed)
                if session === selected { reloading = applied }
            }
        }
        // Play's toast after 換成電腦版／換回手機版 when the page reloads in the new version; a page that cannot
        // safely reload keeps it for the next manual navigation and says so.
        siteModeNoticeText = reloading ? (mode == .desktop ? .browserSwitchedDesktop : .browserSwitchedMobile)
            : .browserModeDeferred
        return true
    }

    /// Whether this edition lets you choose or add a search engine (F3). Play always searches with Google, so the
    /// App Store app does too (AppEditionFeatures.searchEngineChoice); the macOS checks keep the choice.
    static var searchEngineChoice: Bool {
        #if WOOWTECHBOT
        return AppEditionFeatures.searchEngineChoice
        #else
        return true
        #endif
    }

    /// This workspace's copy of the switch; the hosted checks of the choice itself turn it on.
    var offersSearchEngineChoice = BrowserWorkspace.searchEngineChoice

    /// The engines every search and search-page match uses: the saved choice where the edition offers one,
    /// otherwise Google, also for an earlier choice or custom engine still saved in the library.
    var searchSettings: BrowserSearchSettings {
        offersSearchEngineChoice ? library.searchSettings : BrowserSearchSettings()
    }

    @discardableResult
    func selectSearchEngine(_ id: String) -> Bool {
        guard !isClearingWebsiteData else { return false }
        return update { try $0.selectSearchEngine(id) }
    }

    @discardableResult
    func addSearchEngine(name: String, template: String) -> Bool {
        guard !isClearingWebsiteData else { return false }
        guard library.searchSettings.custom.count < BrowserSearchSettings.maximumCustomEngines else {
            errorText = .searchLimit; return false
        }
        do {
            let engine = try BrowserSearchEngine(name: name, template: template)
            return update { try $0.addSearchEngine(engine) }
        } catch {
            self.errorText = .searchInvalid
            return false
        }
    }

    @discardableResult
    func removeSearchEngine(_ id: String) -> Bool {
        guard !isClearingWebsiteData else { return false }
        return update { $0.removeSearchEngine(id) }
    }

    func activateSelected() {
        #if DEBUG
        if !uploadFixtureStarted, let fixture = BrowserUploadFixture.enabled {
            uploadFixtureStarted = true
            Task { [weak self] in
                do {
                    let url = try await fixture.start()
                    guard let self else { return }
                    while self.isClearingWebsiteData { try await Task.sleep(nanoseconds: 50_000_000) }
                    self.open(url)
                } catch { self?.errorText = .browserUploadFixtureError }
            }
            return
        }
        if !loginFixtureStarted, let fixture = BrowserLoginFixture.enabled {
            loginFixtureStarted = true
            Task { [weak self] in
                do {
                    let url = try await fixture.start()
                    guard let self else { return }
                    while self.isClearingWebsiteData { try await Task.sleep(nanoseconds: 50_000_000) }
                    self.open(url)
                } catch { self?.errorText = .browserLoginFixtureError }
            }
            return
        }
        #endif
        // Like Play, the browser opens on its start page: a page from before a
        // relaunch is not loaded again (it stays in the recent pages).
    }

    /// Like Play (UserBrowser.closeHost), leaving the browser screen closes the
    /// page, so coming back shows the start page. Research or an approved page
    /// action that is still running keeps its page until it ends.
    func leaveBrowser() {
        guard !isClearingWebsiteData, !selected.isRunning, !selected.isInteracting,
              selected.loadedURL != nil || !selected.address.isEmpty || selected.isLoading else { return }
        closeCurrentPage()
    }
    private static func removeLegacyDownloads() {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let legacy = support.appendingPathComponent("BrowserDownloads", isDirectory: true)
        guard FileManager.default.fileExists(atPath: legacy.path) else { return }
        try? FileManager.default.removeItem(at: legacy)
    }
    /// Reloading metadata never replays a failed edit, logs into a site or reloads
    /// a retained document. A lent/running page must finish or be cancelled first.
    var canReloadLibrary: Bool {
        !available && vault != nil && !isClearingWebsiteData && pageLoans.current == nil
            && !sessions.values.contains { $0.isRunning || $0.isInteracting || $0.hasActiveRunReferences }
    }

    @discardableResult func reloadLibrary() -> Bool {
        guard canReloadLibrary, let vault else { return false }
        signInConfirmation = nil
        pageLoans.withdraw()
        do {
            let loaded = try vault.withExclusiveAccess(nonBlocking: true) {
                let snapshot = try vault.load(BrowserLibraryState.self) ?? BrowserLibraryState()
                try snapshot.validate()
                return snapshot
            }
            let retained = Set(loaded.tabs.map(\.id))
            for id in Array(sessions.keys) where !retained.contains(id) {
                let old = sessions.removeValue(forKey: id)
                old?.onPageFinished = nil; old?.onSignInObserved = nil
                old?.onSiteNameRead = nil; old?.onSiteIconFound = nil
                old?.onCreateWindow = nil; old?.onCloseWindow = nil
                old?.canPresentUI = { false }; old?.cancel()
            }
            library = loaded
            selected = makeSession(id: loaded.selectedID)
            available = true; errorText = nil; siteModeNoticeText = nil; siteNotice = nil
            return true
        } catch { errorText = .browserReadError; return false }
    }

    @discardableResult private func update(_ change: (inout BrowserLibraryState) throws -> Void) -> Bool {
        guard available, let vault else { errorText = .browserSaveUnavailable; return false }
        var next = library
        do { try change(&next); try next.validate() }
        catch {
            errorText = (error as? BrowserLibraryError) == .tabLimit ? .browserTabLimit : .browserSaveUnavailable
            return false
        }
        do {
            try vault.withExclusiveAccess(nonBlocking: true) {
                guard try vault.diskRevision() == vault.loadedRevision else { throw LearningFileError.conflict }
                try vault.save(next)
            }
            library = next; errorText = nil; return true
        } catch {
            // A write may have reached disk before readback failed. Keep the
            // visible snapshot and keys, block writes, and require explicit load.
            available = false; signInConfirmation = nil
            pageLoans.withdraw()
            errorText = .browserSaveError
            return false
        }
    }
    private func makeSession(id: UUID, configuration: WKWebViewConfiguration? = nil) -> BrowserSession {
        if let session = sessions[id] { return session }
        let session = BrowserSession(dataStore: websiteDataStore, configuration: configuration)
        session.downloads = downloads
        session.manualSiteMode = { [weak self] host in self?.library.userSiteModes.mode(for: host) ?? .mobile }
        session.manualSearchSettings = { [weak self] in self?.searchSettings ?? .init() }
        session.canPresentUI = { [weak self] in self?.library.selectedID == id && self?.isClearingWebsiteData == false }
        session.onPageFinished = { [weak self] url, title in
            #if DEBUG
            // Fixture HTTP pages exercise WebKit state, not the public-HTTPS
            // bookmark library. Do not invent persistent public URLs for them.
            if BrowserUploadFixture.enabled?.allows(url) == true || BrowserLoginFixture.enabled?.allows(url) == true { return }
            #endif
            _ = self?.update { try $0.visit(tab: id, url: url, title: title) }
        }
        session.onSignInObserved = { [weak self] url, state in self?.observeSignIn(url, state) }
        session.onSiteNameRead = { [weak self] url, declared, title in self?.siteNameRead(url, declared: declared, title: title) }
        session.onSiteIconFound = { [weak self] page, icon in self?.siteIconFound(page: page, icon: icon) }
        session.onCreateWindow = { [weak self] configuration, request in
            guard let self, self.library.selectedID == id, !self.isClearingWebsiteData else { return nil }
            var newID: UUID?
            guard self.update({ newID = try $0.addTab() }), let newID else { return nil }
            self.selected.cancelInteraction()
            let popup = self.makeSession(id: newID, configuration: configuration)
            popup.prepareManualPopup(request)
            self.selected = popup
            return popup.webView
        }
        session.onCloseWindow = { [weak self] in self?.closeTab(id) }
        sessions[id] = session
        return session
    }
    func newTab() {
        guard !isClearingWebsiteData else { return }
        var newID: UUID?
        guard update({ newID = try $0.addTab() }), let newID else { return }
        suspendSelected(); selected = makeSession(id: newID)
    }
    func selectTab(_ id: UUID) {
        guard id != library.selectedID, !isClearingWebsiteData else { return }
        guard update({ try $0.select(id) }) else { return }
        suspendSelected(); selected = makeSession(id: id); activateSelected()
    }
    func closeTab(_ id: UUID) {
        guard !isClearingWebsiteData, update({ try $0.close(id) }) else { return }
        sessions.removeValue(forKey: id)?.cancel()
        selected = makeSession(id: library.selectedID); activateSelected()
    }
    private func suspendSelected() {
        if selected.isRunning { selected.cancel() }
        selected.cancelInteraction(); selected.resolveDialog(nil)
    }
    func cancelAllWork(preservingFrozenReferences: Bool = false) {
        for session in sessions.values {
            if session.isRunning && !(preservingFrozenReferences && session.hasActiveRunReferences) { session.cancel() }
            session.cancelInteraction(); session.resolveDialog(nil)
        }
    }
    /// [signInFor] opens the page for 給渥屋助理登入 (b14): the banner with 登入好了.
    func open(_ url: URL, signInFor host: String? = nil) {
        guard !isClearingWebsiteData else { return }
        suspendSelected(); selected.address = url.absoluteString; selected.openAddress(signingInFor: host)
    }
    @discardableResult
    func closeCurrentPage() -> Bool {
        guard !isClearingWebsiteData else { return false }
        let id = library.selectedID
        guard update({ try $0.clearPage(in: id) }) else { return false }
        // The site-mode notice was about the closed page; the start page has none.
        siteModeNoticeText = nil
        let old = sessions.removeValue(forKey: id)
        old?.onPageFinished = nil
        old?.onSignInObserved = nil
        old?.onSiteNameRead = nil
        old?.onSiteIconFound = nil
        old?.onCreateWindow = nil
        old?.onCloseWindow = nil
        old?.canPresentUI = { false }
        // A page lent to a task asked on it goes on with the task (b6, Android UserBrowser.closePage).
        if let old, !pageLoans.closing(old) { old.cancel() }
        selected = makeSession(id: id)
        return true
    }

    /// The page a question was asked on, for task `runID` of `conversationID`
    /// (b6, Android UserBrowser.claim): nil when it was not offered to that
    /// conversation, is gone, or cannot be lent now; the task then uses a tab of its own.
    func borrowPage(for conversationID: String, runID: UUID) -> ChatWebTaskTab? {
        let session = selected
        guard available, !isClearingWebsiteData, let loan = pageLoans.claim(conversationID, runID: runID, tab: session) else { return nil }
        var borrowed: ChatWebTaskTab?
        let bound = pageLoans.bind(loan, .init(
            take: { session in
                guard let view = session.lendPage() else { return false }
                borrowed = ChatWebTaskTab(borrowing: view)
                return true
            },
            giveBack: { [weak self] session in
                borrowed?.pageReturned()
                session.takeBackPage()
                self?.objectWillChange.send()
            },
            adopt: { session in
                guard borrowed?.adoptPage() == true else { return false }
                session.releaseLentPage()
                return true
            },
            touched: { borrowed?.onTouched?() }))
        guard bound, let tab = borrowed else { return nil }
        tab.giveBack = { [weak self] in self?.pageLoans.end(runID: runID) }
        return tab
    }
    // MARK: Site names and icons (Play's SiteLooks)

    /// Play's SiteLooks.faceOf: the name, initial, colour and icon a tile of this host shows.
    func siteFace(_ host: String) -> BrowserSiteFace {
        BrowserSiteLooks.faceOf(host, looks: siteLookEntries, iconFile: siteLooks.iconFile)
    }

    /// Play's `face(host).name`, or the address when it has no host.
    func siteName(_ url: URL) -> String {
        guard let host = url.host, !host.isEmpty else { return url.absoluteString }
        return siteFace(host).name
    }

    private func followSiteLooks() {
        siteLooks.onChange = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let entries = self.siteLooks.entries
                if entries != self.siteLookEntries { self.siteLookEntries = entries }
            }
        }
    }

    /// Play's UserBrowser.readName: not on a search results page; the declared name, or the home page's title.
    private func siteNameRead(_ url: URL, declared: String?, title: String?) {
        guard let host = url.host, !host.isEmpty, searchSettings.match(url) == nil,
              let picked = BrowserSiteNames.pick(declared: declared, title: title,
                                                 homePage: BrowserSiteNames.isHomePage(url.absoluteString)) else { return }
        siteLooks.named(host: host, name: picked.name, rank: picked.rank)
    }

    /// Play's UserBrowser onIcon: only when the host or its website still needs an icon (iconTargets), fetch it,
    /// keep it at most 128 pixels square, write it to each target and note it saved.
    private func siteIconFound(page: URL, icon: URL) {
        #if os(iOS)
        guard let host = page.host?.lowercased(), !host.isEmpty else { return }
        let targets = siteLooks.iconTargets(host)
        guard !targets.isEmpty, siteIconFetches.insert(host).inserted else { return }
        let looks = siteLooks
        Task { [weak self] in
            let png = await BrowserSiteIconDownload.png(from: icon, page: page)
            let saved: [String] = await Task.detached(priority: .utility) { () -> [String] in
                guard let png else { return [] }
                return targets.filter { looks.writeIcon(png, host: $0) }
            }.value
            self?.siteIconFetches.remove(host)
            saved.forEach(looks.iconSaved)
        }
        #endif
    }

    func addBookmark() {
        guard let url = selected.loadedURL else { return }
        _ = update { try $0.bookmark(url: url, title: selected.pageTitle) }
    }
    /// Play's openFavorite (b13, b14): a site not signed in opens for 給渥屋助理登入.
    func openFrequentSite(_ site: BrowserFrequentSite) {
        open(site.url, signInFor: site.signedIn ? nil : site.host)
    }
    /// Play's BrowserFavorites.contains: the 常用網站 tile of [url]'s website, if it has one.
    func frequentSite(containing url: URL) -> BrowserFrequentSite? {
        library.frequentSite(containing: url.host)
    }
    /// Play's BrowserFavorites.remove (b13): × takes a bookmark away and keeps the website out of 常用網站.
    func removeFrequentSite(_ site: BrowserFrequentSite) {
        _ = update { library in
            if let page = site.bookmark { library.removeBookmark(page.id) }
            library.hideFrequentSite(host: site.host)
        }
    }
    func renameBookmark(_ id: UUID, title: String) { _ = update { try $0.renameBookmark(id, title: title) } }
    func removeBookmark(_ id: UUID) { _ = update { $0.removeBookmark(id) } }
    func removeHistory(_ id: UUID) { _ = update { $0.removeHistory(id) } }
    func clearHistory() { _ = update { $0.clearHistory() } }
    /// Play's 網站登入 list: the sites the person signed in to in this browser,
    /// signed-in ones first. It is App data, so the Memory page can count it
    /// without asking WebKit.
    var signInSites: [BrowserSignInSite] { library.signInList }

    /// Play's SiteRegistry: list a site once a page shows the person signed in
    /// there; a listed site keeps its sign-in state and last visit current.
    func observeSignIn(_ url: URL, _ state: BrowserSignInState) {
        guard !isClearingWebsiteData, let host = url.host, let key = BrowserSignInSite.key(host) else { return }
        let listed = library.signInSites.contains { $0.host == key }
        guard listed || state == .signedIn else { return }
        let login = selected.signInFor
        let wasIn = login.map { library.isSignedIn(site: $0) } ?? true
        guard record({ library in
            if state == .unknown { library.touchSignInSite(host: key) }
            else { try library.observeSignIn(host: key, signedIn: state == .signedIn) }
        }) else { return }
        // Play's scheduleProbe: signing in for 給渥屋助理登入 showed on the page by itself;
        // say so (the banner goes with it).
        if let login, !wasIn, library.isSignedIn(site: login), BrowserSiteKey.of(key) == BrowserSiteKey.of(login) {
            notify(.sitesLoggedIn)
        }
    }

    /// b13: a web task loaded a page (Play's WebTabPool → SiteRegistry.visited).
    func recordSiteVisit(_ url: URL, source: BrowserSiteSource) {
        guard !isClearingWebsiteData, let host = url.host else { return }
        record { try $0.recordVisit(host: host, source: source) }
    }

    /// b13: a web task met a human check or an access block (Play's WebStack.showForTakeover).
    func recordSiteChallenge(_ url: URL, _ kind: BrowserSiteChallenge) {
        guard !isClearingWebsiteData, let host = url.host else { return }
        record { try $0.recordChallenge(host: host, kind) }
    }

    /// b14: the site the shown page is open for 給渥屋助理登入, while it is not signed in yet.
    var signInBannerHost: String? {
        guard let host = selected.signInFor, !library.isSignedIn(site: host) else { return nil }
        return host
    }

    /// Play's 開啟登入 (b14): the bot build opens the site for 給渥屋助理登入; the store
    /// build, which draws no banner, opens it as before.
    func openSignIn(_ url: URL) {
        #if WOOWTECHBOT
        open(url, signInFor: url.host)
        #else
        open(url)
        #endif
    }

    /// Play's UserBrowser.confirmLogin (b14, 登入好了): look at the page once more. When it
    /// still looks signed out, say so. Signed in, or no telling (the person's word
    /// counts): record the site signed in, go back to the start page and say so. A page
    /// that cannot be read within 2.5 seconds (still loading) counts as no telling.
    func confirmSignIn() {
        let session = selected
        guard available, signInConfirmation == nil, !isClearingWebsiteData, let host = session.signInFor else { return }
        let attempt = UUID()
        signInConfirmation = attempt
        Task { [weak self] in
            var state: BrowserSignInState?
            let deadline = ProcessInfo.processInfo.systemUptime + Self.signInConfirmWait
            while state == nil, ProcessInfo.processInfo.systemUptime < deadline {
                guard self?.signInConfirmation == attempt, self?.available == true else { return }
                state = await session.readCurrentSignInState()
                if state == nil { try? await Task.sleep(nanoseconds: 250_000_000) }
            }
            guard let self, self.signInConfirmation == attempt, self.available else { return }
            self.signInConfirmation = nil
            guard self.selected === session, session.signInFor == host, !self.isClearingWebsiteData else { return }
            if state == .signedOut { self.notify(.sitesNotLoggedIn); return }
            let shown = session.loadedURL?.host.flatMap(BrowserSignInSite.key)
            guard self.record({ library in
                try library.markSignedIn(host: host)
                // Signing in may end on another host of the same website; it is signed in too.
                if let shown, shown != host, BrowserSiteKey.of(shown) == BrowserSiteKey.of(host) {
                    try library.markSignedIn(host: shown)
                }
            }) else { return }
            guard self.closeCurrentPage() else { return }
            self.notify(.sitesLoggedIn)
        }
    }
    static let signInConfirmWait: TimeInterval = 2.5

    /// A short notice at the bottom of the browser (Play's toast), gone after two seconds.
    func notify(_ text: AppText) {
        let notice = BrowserSiteNotice(text: text)
        siteNotice = notice
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if self?.siteNotice == notice { self?.siteNotice = nil }
        }
    }

    /// Background bookkeeping obeys the same publication/recovery boundary.
    @discardableResult private func record(_ change: (inout BrowserLibraryState) throws -> Void) -> Bool {
        guard available else { return false }
        return update(change)
    }

    /// Play's 登出這個網站: remove what WebKit keeps for the site's domain, then
    /// take it off the list.
    func signOut(site: BrowserSignInSite, completion: @escaping (Bool) -> Void = { _ in }) {
        let known = websiteRecords.filter { site.isCovered(byRecordNamed: $0.displayName) }.count
        removeWebsiteData(selecting: { site.isCovered(byRecordNamed: $0) }, knownRecords: known, completion: completion) { library, removed in
            library.removeSignInSite(host: site.host)
            for name in removed { library.removeSignInSites(coveredByRecordNamed: name) }
        }
    }

    /// Play's 全部登出並清除網頁資料: every site's website data and the whole list.
    func signOutAll(completion: @escaping (Bool) -> Void = { _ in }) {
        removeWebsiteData(selecting: { _ in true }, knownRecords: websiteRecords.count, completion: completion) { library, _ in
            library.clearSignInSites()
        }
    }

    func refreshWebsiteRecords() {
        guard !isClearingWebsiteData else { return }
        let revision = UUID()
        websiteRecordRevision = revision
        websiteDataStore.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { [weak self] records in
            guard let self, self.websiteRecordRevision == revision, !self.isClearingWebsiteData else { return }
            self.websiteRecords = records.sorted { $0.displayName < $1.displayName }
        }
    }
    func removeWebsiteData(_ records: [WKWebsiteDataRecord]) {
        guard !records.isEmpty else { return }
        let selectedNames = Set(records.map(\.displayName))
        removeWebsiteData(selecting: { selectedNames.contains($0) }, knownRecords: records.count) { library, removed in
            for name in removed { library.removeSignInSites(coveredByRecordNamed: name) }
        }
    }

    /// [selects] picks records by WebKit's display name. After the picked
    /// records are verified gone, [forget] updates the sign-in list with the
    /// names that were removed.
    private func removeWebsiteData(selecting selects: @escaping (String) -> Bool, knownRecords: Int,
                                   completion: @escaping (Bool) -> Void = { _ in },
                                   forget: @escaping (inout BrowserLibraryState, Set<String>) -> Void) {
        guard !isClearingWebsiteData else { completion(false); return }
        websiteRecordRevision = UUID() // Earlier enumeration cannot republish stale records.
        errorText = nil
        #if DEBUG
        let started = ProcessInfo.processInfo.systemUptime
        var removalEvents: [[String: String]] = []
        // Only the strictly gated synthetic login fixture persists diagnostics.
        // Hosted tests receive the same bounded, value-free phases in stdout.
        let diagnosticURL = BrowserLoginFixture.enabled == nil ? nil : FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("BrowserWebsiteRemovalDiagnostics.json")
        func trace(_ phase: String, _ counts: [String: Int] = [:]) {
            guard removalEvents.count < 64 else { return }
            let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
            var event = counts.mapValues(String.init)
            event["phase"] = phase; event["elapsedMs"] = String(elapsed)
            removalEvents.append(event)
            print("BROWSER_WEBSITE_REMOVAL " + event.keys.sorted().map { "\($0)=\(event[$0]!)" }.joined(separator: " "))
            if let diagnosticURL,
               let data = try? JSONSerialization.data(withJSONObject: removalEvents, options: [.sortedKeys]),
               data.count <= 16_384 {
                do { try data.write(to: diagnosticURL, options: .atomic) }
                catch { print("BROWSER_WEBSITE_REMOVAL diagnosticWriteFailed=1") }
            }
        }
        trace("begin", ["records": knownRecords, "sessions": sessions.count,
                        "persistent": websiteDataStore.isPersistent ? 1 : 0])
        #endif
        isClearingWebsiteData = true
        downloads.cancelAll()
        // A page lent to a task asked on it comes back first, so its document can be discarded too (b6).
        if let loan = pageLoans.current { pageLoans.end(runID: loan.runID) }
        let oldSessions = Array(sessions.values)
        for session in oldSessions { session.cancel() }
        Task { [weak self] in
            var ready = true
            for (index, session) in oldSessions.enumerated() {
                #if DEBUG
                trace("pageBegin", ["index": index])
                #endif
                let stopped = await session.discardPageForDataRemoval()
                if !stopped { ready = false }
                #if DEBUG
                trace("pageFinished", ["index": index, "stopped": stopped ? 1 : 0])
                #endif
            }
            guard let self else { return }
            #if DEBUG
            trace("pagesDiscarded", ["ready": ready ? 1 : 0])
            #endif
            guard ready else {
                self.errorText = .browserClearNotStopped
                self.isClearingWebsiteData = false
                self.sessions.removeAll()
                self.selected = self.makeSession(id: self.library.selectedID)
                #if DEBUG
                trace("sessionsReplaced", ["ready": 0])
                #endif
                completion(false)
                return
            }
            // Re-enumerate after every page has stopped. The selected record
            // may have acquired new data types since the confirmation dialog.
            // Delete the actual refreshed types, avoiding work in unrelated
            // WebKit subsystems, then independently verify the selected records.
            // Keep stopped sessions alive until removal AND verification finish.
            let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
            self.websiteDataStore.fetchDataRecords(ofTypes: allTypes) { [weak self] fresh in
                guard let self else { return }
                let selectedRecords = fresh.filter { selects($0.displayName) }
                let removedNames = Set(selectedRecords.map(\.displayName))
                let selectedTypes = Set(selectedRecords.flatMap { $0.dataTypes }).intersection(allTypes)
                #if DEBUG
                trace("recordsSelected", ["records": selectedRecords.count, "types": selectedTypes.count])
                #endif
                let verify: () -> Void = { [weak self] in
                    guard let self else { return }
                    self.websiteDataStore.fetchDataRecords(ofTypes: allTypes) { [weak self] remaining in
                        guard let self else { return }
                        let selected = remaining.filter { selects($0.displayName) }
                        self.websiteRecords = remaining.sorted { $0.displayName < $1.displayName }
                        let saved: Bool
                        if selected.isEmpty {
                            saved = self.update { forget(&$0, removedNames) }
                        } else {
                            self.errorText = .browserClearRemaining
                            saved = false
                        }
                        #if DEBUG
                        let classifiedTypes: Set<String> = [WKWebsiteDataTypeCookies, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeDiskCache]
                        trace("recordsRefreshed", ["allRecords": remaining.count, "selectedRecords": selected.count,
                                                  "selectedCookieRecords": selected.filter { $0.dataTypes.contains(WKWebsiteDataTypeCookies) }.count,
                                                  "selectedMemoryCacheRecords": selected.filter { $0.dataTypes.contains(WKWebsiteDataTypeMemoryCache) }.count,
                                                  "selectedDiskCacheRecords": selected.filter { $0.dataTypes.contains(WKWebsiteDataTypeDiskCache) }.count,
                                                  "selectedOtherDataTypes": Set(selected.flatMap { $0.dataTypes }).subtracting(classifiedTypes).count])
                        #endif
                        self.isClearingWebsiteData = false
                        self.sessions.removeAll()
                        self.selected = self.makeSession(id: self.library.selectedID)
                        #if DEBUG
                        trace("sessionsReplaced", ["ready": saved ? 1 : 0])
                        #endif
                        completion(saved)
                    }
                }
                guard !selectedRecords.isEmpty, !selectedTypes.isEmpty else {
                    #if DEBUG
                    trace("removeNotNeeded")
                    #endif
                    verify()
                    return
                }
                #if DEBUG
                trace("removeRequested")
                #endif
                self.websiteDataStore.removeData(ofTypes: selectedTypes, for: selectedRecords) { [weak self] in
                    #if DEBUG
                    trace("removeCompleted")
                    if BrowserLoginFixture.enabled != nil, let self {
                        self.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                            trace("fixtureCookies", ["remaining": cookies.filter { $0.name == BrowserLoginFixture.cookieName }.count])
                        }
                    }
                    #endif
                    verify()
                }
            }
        }
    }
}

/// The websites' names (BrowserSiteLooks) kept like the browser library: in an
/// encrypted vault with its own Keychain key, so the hosts visited are not plain
/// text on disk (Play keeps browser_sites.json in its private folder). What cannot
/// be read leaves the names empty and unsaved until the next launch; a site's name
/// then comes back the next time its page is opened.
final class BrowserSiteLookVault: BrowserSiteLookStoring {
    private let file: EncryptedLearningFile
    private var readable = false

    init(folder: URL, keys: any LearningKeyStore) {
        file = EncryptedLearningFile(url: folder.appendingPathComponent("sites.vault"), keys: keys)
    }

    func load() -> [String: BrowserSiteLook]? {
        do {
            let looks = try file.withExclusiveAccess(nonBlocking: false) { try file.load([String: BrowserSiteLook].self) }
            readable = true
            return looks
        } catch { readable = false; return nil }
    }

    func save(_ looks: [String: BrowserSiteLook]) {
        guard readable else { return }
        do {
            try file.withExclusiveAccess(nonBlocking: false) {
                guard try file.diskRevision() == file.loadedRevision else { throw LearningFileError.conflict }
                try file.save(looks)
            }
        } catch { readable = false }
    }
}
