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
