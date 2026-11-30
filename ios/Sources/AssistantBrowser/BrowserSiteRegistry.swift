import Foundation

/// How a site came into Play's SiteRegistry (b13): the person signed in to it in
/// the built-in browser, a web task from chat opened it, or a web task opened it
/// from a search results page. Every source fills 常用網站 and 網站登入 (owner,
/// 11/29: sites found by search also go in), like Play's BrowserFavorites.combine.
public enum BrowserSiteSource: String, CaseIterable, Sendable {
    case you, webTask, search
}

/// Play's SiteRegistry.CHALLENGE_KINDS: a human check or an access block that
/// stopped a web task, which handed the page to the person.
public enum BrowserSiteChallenge: String, CaseIterable, Sendable {
    case captcha
    case accessBlocked = "access_blocked"

    /// Play's CHALLENGE_TTL_MS: after a week the site probably no longer watches that session.
    public static let lifetime: TimeInterval = 7 * 24 * 60 * 60
    /// Play's CHALLENGE_REFRESH_MS: the same kind again within ten minutes is not written again.
    public static let refresh: TimeInterval = 10 * 60

    /// The hand-over reasons that count (Play's WebStack.showForTakeover).
    public init?(handover reason: ChatWebHandover.Reason) {
        switch reason {
        case .captcha: self = .captcha
        case .accessBlocked: self = .accessBlocked
        default: return nil
        }
    }
}

/// Play's UrlHost.registrable and BrowserFavorites.siteKey: one website per
/// registrable domain (the public suffix and one more label), or the host itself
/// when the suffix is unclear. Hosting platforms count as public suffixes, so each
/// user's subdomain there is its own website.
public enum BrowserSiteKey {
    static let twoPartSuffixes: Set<String> = [
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "ac.cn",
        "com.hk", "com.tw", "com.mo", "com.sg", "com.au", "com.br",
        "co.uk", "org.uk", "ac.uk", "co.jp", "ne.jp", "or.jp", "co.kr", "co.in", "co.nz"]
    static let privateSuffixes: Set<String> = [
        "github.io", "vercel.app", "pages.dev", "netlify.app", "blogspot.com", "herokuapp.com",
        "amazonaws.com", "workers.dev", "web.app", "appspot.com", "firebaseapp.com"]
    /// Words that often make a second public label under a country code.
    static let genericSecondLevel: Set<String> = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go"]

    /// nil for an address, a bare suffix, or a host whose suffix is unclear.
    public static func registrable(_ host: String) -> String? {
        guard !host.hasPrefix("["), !host.contains(":"),
              !host.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, !labels.contains(where: \.isEmpty) else { return nil }
        func tail(_ count: Int) -> String { labels.suffix(count).joined(separator: ".") }
        let second = labels[labels.count - 2]
        let suffix: Int
        if privateSuffixes.contains(tail(2)) || twoPartSuffixes.contains(tail(2)) { suffix = 2 }
        else if labels[labels.count - 1].count == 2 && (second.count <= 3 || genericSecondLevel.contains(second)) { suffix = 2 }
        else { suffix = 1 }
        guard labels.count > suffix else { return nil }
        return tail(suffix + 1)
    }

    /// The website a host belongs to: its registrable domain, or the host itself.
    public static func of(_ host: String) -> String { registrable(host) ?? host }
}

/// A tile in 常用網站 (Play's FavoriteSite): one per website. The person's own
/// bookmarks come first and open their page; sites from the registry open the
/// home page of the site's shortest host.
public struct BrowserFrequentSite: Equatable, Sendable, Identifiable {
    /// The website (BrowserSiteKey): one tile each.
    public let site: String
    public let host: String
    public let url: URL
    /// The bookmark this tile shows, or nil for a site from the registry.
    public let bookmark: BrowserSavedPage?
    /// Any host of the website is signed in here (Play's BrowserFavorites.loggedIn).
    public let signedIn: Bool
    public var id: String { site }
}

extension BrowserSignInSite {
    /// Play's SiteEntry.challenged(now): a check or a block within the last week.
    public func isChallenged(at now: Date = .now) -> Bool {
        guard let challengedAt else { return false }
        return now.timeIntervalSince(challengedAt) < BrowserSiteChallenge.lifetime
    }
}

extension BrowserLibraryState {
    /// Play's BrowserFavorites.LIMIT: eleven sites and the ＋ tile, three rows of four.
    public static let maximumFrequentSites = 11

    /// Play's BrowserFavorites.combine: bookmarks first (in their order), then the
    /// registry's sites (signed in first, then the latest visit); one tile per
    /// website, hidden ones left out, at most eleven.
    public var frequentSites: [BrowserFrequentSite] {
        let hidden = Set(hiddenSites)
        let bySite = Dictionary(grouping: signInSites) { BrowserSiteKey.of($0.host) }
        func signedIn(_ site: String) -> Bool { bySite[site]?.contains(where: \.signedIn) ?? false }
        var tiles: [BrowserFrequentSite] = []
        var seen = Set<String>()
        for page in bookmarks {
            guard let raw = page.url.host else { continue }
            let host = BrowserSignInSite.key(raw) ?? raw.lowercased()
            let site = BrowserSiteKey.of(host)
            guard !hidden.contains(site), seen.insert(site).inserted else { continue }
            tiles.append(BrowserFrequentSite(site: site, host: host, url: page.url, bookmark: page, signedIn: signedIn(site)))
        }
        for entry in signInList {
            let site = BrowserSiteKey.of(entry.host)
            guard !hidden.contains(site), seen.insert(site).inserted,
                  let host = bySite[site]?.min(by: { $0.host.count < $1.host.count })?.host,
                  let url = URL(string: "https://" + (host.contains(":") ? "[" + host + "]" : host) + "/") else { continue }
            tiles.append(BrowserFrequentSite(site: site, host: host, url: url, bookmark: nil, signedIn: signedIn(site)))
        }
        return Array(tiles.prefix(Self.maximumFrequentSites))
    }

    /// Play's BrowserFavorites.loggedIn: some host of [host]'s website is signed in here.
    public func isSignedIn(site host: String) -> Bool {
        let site = BrowserSiteKey.of(BrowserSignInSite.key(host) ?? host)
        return signInSites.contains { $0.signedIn && BrowserSiteKey.of($0.host) == site }
    }
}
