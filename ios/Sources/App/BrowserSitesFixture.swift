#if DEBUG
import AssistantBrowser
import Foundation

/// BrowserSitesUITests (b13, b14): in a test namespace (-UITestMode -UITestNamespace
/// <uuid> -UITestBrowserSites) 常用網站 and 網站登入 start with synthetic sites. The
/// bookmark opens the local research fixture's sign-in page; the registry's sites are
/// never opened. Debug only; no real site or account.
enum BrowserSitesFixture {
    static let flag = "-UITestBrowserSites"
    static let signInPage = URL(string: "https://research.example.invalid/sites-fixture")!

    /// True when it added the sites; a relaunch with the bookmark still there keeps what the test changed.
    static func seed(_ library: inout BrowserLibraryState, arguments: [String]) -> Bool {
        guard arguments.contains("-UITestMode"), arguments.contains(flag),
              !arguments.contains(where: { $0.hasPrefix("-Live") }),
              !library.bookmarks.contains(where: { $0.url == signInPage }) else { return false }
        let now = Date()
        var next = library
        do {
            try next.bookmark(url: signInPage, title: "Sites fixture", at: now)
            try next.observeSignIn(host: "mail.example.net", signedIn: true, at: now.addingTimeInterval(-3_600))
            try next.recordVisit(host: "blocked.example.com", source: .webTask, at: now.addingTimeInterval(-7_200))
            try next.recordChallenge(host: "blocked.example.com", .captcha, at: now.addingTimeInterval(-1_800))
            try next.recordVisit(host: "news.example.org", source: .search, at: now.addingTimeInterval(-2 * 86_400))
        } catch { return false }
        library = next
        return true
    }
}
#endif
