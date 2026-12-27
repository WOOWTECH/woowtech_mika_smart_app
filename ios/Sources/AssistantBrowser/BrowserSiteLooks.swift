import CryptoKit
import Foundation

/// Play's SiteLook (SiteLooks.kt): how one website looks in the browser — its name
/// (nil when none was read), where the name came from (`rank`, see BrowserSiteNames)
/// and when its icon was saved (`iconAtMs`, nil without an icon; the UI reads the
/// icon file again when it changes).
public struct BrowserSiteLook: Codable, Equatable, Sendable {
    public let name: String?
    public let rank: Int
    public let iconAtMs: Int64?
    public init(name: String?, rank: Int, iconAtMs: Int64?) {
        self.name = name; self.rank = rank; self.iconAtMs = iconAtMs
    }
}

/// Play's SiteFace: all a site tile needs — the name, its first character, the
/// colour (without an icon), the icon file and its version.
public struct BrowserSiteFace: Equatable, Sendable {
    public let host: String
    public let name: String
    public let initial: String
    /// ARGB, one of BrowserSiteTiles.palette.
    public let color: UInt32
    public let icon: URL?
    public let iconAtMs: Int64
}

/// Where BrowserSiteLooks keeps its names. nil from `load` means nothing could be read (start empty).
public protocol BrowserSiteLookStoring: AnyObject {
    func load() -> [String: BrowserSiteLook]?
    func save(_ looks: [String: BrowserSiteLook])
}

/// Play's file: browser_sites.json, `{host: {name, rank, iconAt}}`. The App keeps
/// the same entries in an encrypted vault instead, as it does the browser library.
public final class BrowserSiteLookJSONFile: BrowserSiteLookStoring {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func load() -> [String: BrowserSiteLook]? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var map: [String: BrowserSiteLook] = [:]
        for (host, value) in object {
            guard let entry = value as? [String: Any] else { continue }
            map[host] = BrowserSiteLook(name: entry["name"] as? String, rank: Self.number(entry["rank"])?.intValue ?? 0,
                                        iconAtMs: Self.number(entry["iconAt"])?.int64Value)
        }
        return map
    }

    public func save(_ looks: [String: BrowserSiteLook]) {
        let object: [String: [String: Any]] = looks.mapValues { look in
            var entry: [String: Any] = ["rank": look.rank]
            if let name = look.name { entry["name"] = name }
            if let at = look.iconAtMs { entry["iconAt"] = at }
            return entry
        }
        // Written to a temporary file and moved, so a write cut short leaves no half file (Play does the same).
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        try? BrowserSiteLooks.makeFolder(url.deletingLastPathComponent())
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func number(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number
    }
}

/// Play's SiteLooks: the names and icons of websites, noted while the person
/// browses (the name from the page, the icon the page declares), for 常用網站,
/// 最近開啟, the address pill and the 更多 panel. Kept per host, and also on the
/// registrable domain while that has nothing better, so the other subdomains of
/// a website know it too. Names go to `store` (Play: one JSON file), icons are
/// PNG files in an icons folder; what cannot be read starts again from nothing.
/// Unlike Play, an icon file is named by a digest of its host, so the folder
/// does not list the sites visited; it stays on this device (not in backups).
public final class BrowserSiteLooks: @unchecked Sendable {
    /// Play's ICON_REFRESH_MS: a host's icon is saved again after a day (a site that changed its icon catches up).
    public static let iconRefreshMs: Int64 = 24 * 60 * 60 * 1000
    static let fileName = "browser_sites.json"
    static let iconFolderName = "browser_icons"

    private let store: any BrowserSiteLookStoring
    private let iconFolder: URL
    private let clock: () -> Int64
    private let lock = NSLock()
    private var stored: [String: BrowserSiteLook]
    /// Called after every change with the new entries (the workspace republishes them).
    public var onChange: (([String: BrowserSiteLook]) -> Void)?

    /// `store` defaults to Play's browser_sites.json in `directory`.
    public init(directory: URL, store: (any BrowserSiteLookStoring)? = nil,
                clock: @escaping () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }) {
        let names = store ?? BrowserSiteLookJSONFile(url: directory.appendingPathComponent(Self.fileName))
        self.store = names
        iconFolder = directory.appendingPathComponent(Self.iconFolderName, isDirectory: true)
        self.clock = clock
        stored = Self.readable(names.load() ?? [:])
    }

    /// Host → look.
    public var entries: [String: BrowserSiteLook] { lock.lock(); defer { lock.unlock() }; return stored }

    /// Play's named: a name the page gave; it replaces one that came from a source no better.
    public func named(host: String, name: String, rank: Int) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let changed: [String: BrowserSiteLook]? = locked {
            var map = stored
            for (index, key) in Self.keys(host).enumerated() {
                let current = map[key]
                // The host itself takes an equally reliable new name; the registrable domain only a more
                // reliable one (another subdomain's page does not take the home page's name).
                let replace = current?.name == nil || (index == 0 ? rank >= current!.rank : rank > current!.rank)
                if replace && current?.name != trimmed {
                    map[key] = BrowserSiteLook(name: trimmed, rank: rank, iconAtMs: current?.iconAtMs)
                }
            }
            guard map != stored else { return nil }
            save(map)
            return map
        }
        if let changed { onChange?(changed) }
    }

    /// Play's iconTargets: the hosts an icon is written to before `iconFile`. The host itself when it has no icon
    /// or its icon is older than `iconRefreshMs`; the registrable domain too while it has none. Every page gives
    /// an icon, so this keeps it from being written each time.
    public func iconTargets(_ host: String) -> [String] {
        locked { () -> [String] in
            let now = clock()
            var targets: [String] = []
            for (index, key) in Self.keys(host).enumerated() {
                guard let at = stored[key]?.iconAtMs else { targets.append(key); continue }
                if index == 0 && now - at >= Self.iconRefreshMs { targets.append(key) }
            }
            return targets
        }
    }

    /// The icon file of this host (it may not exist yet). Play names it `<host>.png`; here a digest of the host.
    public func iconFile(_ host: String) -> URL {
        let digest = SHA256.hash(data: Data(host.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
        return iconFolder.appendingPathComponent(digest + ".png")
    }

    /// Writes a PNG to the host's icon file, on this device only; true when it was written.
    public func writeIcon(_ png: Data, host: String) -> Bool {
        do {
            try Self.makeFolder(iconFolder)
            try png.write(to: iconFile(host), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }

    /// Play's iconSaved: the icon is now in `iconFile`.
    public func iconSaved(_ host: String) {
        let key = host.lowercased()
        let changed: [String: BrowserSiteLook] = locked {
            let current = stored[key]
            var map = stored
            map[key] = BrowserSiteLook(name: current?.name, rank: current?.rank ?? 0, iconAtMs: clock())
            save(map)
            return map
        }
        onChange?(changed)
    }

    /// Play's face: the host itself first, then its registrable domain; without either the name and colour
    /// come from the host.
    public func face(_ host: String) -> BrowserSiteFace { Self.faceOf(host, looks: entries, iconFile: iconFile) }

    public func clear() {
        let changed: [String: BrowserSiteLook] = locked {
            if let icons = try? FileManager.default.contentsOfDirectory(at: iconFolder, includingPropertiesForKeys: nil) {
                for icon in icons { try? FileManager.default.removeItem(at: icon) }
            }
            save([:])
            return [:]
        }
        onChange?(changed)
    }

    /// Play's keys: the host itself, then its registrable domain when that differs.
    public static func keys(_ host: String) -> [String] {
        var h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if h.hasPrefix("www.") { h.removeFirst(4) }
        guard !h.isEmpty else { return [] }
        guard let site = BrowserSiteKey.registrable(h), site != h else { return [h] }
        return [h, site]
    }

    /// Play's faceOf.
    public static func faceOf(_ host: String, looks: [String: BrowserSiteLook], iconFile: (String) -> URL?) -> BrowserSiteFace {
        let hostKeys = Self.keys(host)
        let found = hostKeys.compactMap { looks[$0] }
        let name = found.lazy.compactMap { $0.name }.first ?? BrowserSiteNames.fallback(host)
        let iconKey = hostKeys.first { looks[$0]?.iconAtMs != nil }
        return BrowserSiteFace(host: host, name: name, initial: BrowserSiteNames.initial(name),
                               color: BrowserSiteTiles.color(host),
                               icon: iconKey.flatMap(iconFile), iconAtMs: iconKey.flatMap { looks[$0]?.iconAtMs } ?? 0)
    }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    /// Play's load: a name taken earlier from another page's title may be wrong (see BrowserSiteNames); it goes,
    /// and the home page or the declared site name names the site again.
    private static func readable(_ loaded: [String: BrowserSiteLook]) -> [String: BrowserSiteLook] {
        loaded.mapValues { look in
            let name = look.rank >= BrowserSiteNames.rankHomeTitle ? look.name : nil
            return BrowserSiteLook(name: name, rank: name == nil ? 0 : look.rank, iconAtMs: look.iconAtMs)
        }
    }

    /// Called with the lock held.
    private func save(_ map: [String: BrowserSiteLook]) {
        stored = map
        store.save(map)
    }

    static func makeFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}

/// Play's SiteNames: where a website's name comes from, the more reliable the
/// larger `rank`. A name the page declares (og:site_name, application-name) is
/// the most reliable; the home page's title next (it mostly starts with the
/// site's name). Other pages' titles never name the site: which part is the
/// site is unclear, and a sign-in or error page often ends with a page name such
/// as 統一登入. Without either the name comes from the host.
public enum BrowserSiteNames {
    public static let rankDeclared = 3
    /// Names from a lower source (taken earlier from another page's title) are no longer used and are dropped
    /// when read (see BrowserSiteLooks).
    public static let rankHomeTitle = 2
    /// Play's MAX_LEN: a longer name is cut to this many characters (a grid cell holds no more).
    public static let maximumLength = 12

    /// Play's SEPARATORS (Java's `\s` is ASCII whitespace): a dash or colon with spaces on both sides, or a
    /// bar, underscore or middle dot.
    private static let separators = try! NSRegularExpression(
        pattern: "[ \\t\\n\\u000B\\f\\r]+[-–—:：][ \\t\\n\\u000B\\f\\r]+|[ \\t\\n\\u000B\\f\\r]*[|｜_·•][ \\t\\n\\u000B\\f\\r]*")
    private static let spaces = try! NSRegularExpression(pattern: "[ \\t\\n\\u000B\\f\\r]+")

    /// Play's pick: a name and its source from what the page showed — the declared site name, or the first part
    /// of the home page's title; nil when neither gives one.
    public static func pick(declared: String?, title: String?, homePage: Bool) -> (name: String, rank: Int)? {
        if let name = clean(declared) { return (name, rankDeclared) }
        guard homePage, let title else { return nil }
        let parts = split(title)
        guard let first = parts.lazy.compactMap(clean).first else { return nil }
        return (first, rankHomeTitle)
    }

    /// Play's SCRIPT, word for word: reads the declared site name and the title in the page's main frame, only
    /// reading; the result is a JSON string `{site, title}`.
    public static let script = """
    (function(){try{function m(s){var e=document.querySelector(s);return e&&e.content?String(e.content):'';}
    return JSON.stringify({site:m('meta[property="og:site_name"]')||m('meta[name="application-name"]')||m('meta[name="apple-mobile-web-app-title"]'),title:String(document.title||'')});}catch(x){return null;}})()
    """

    /// Play's parse: (declared site name, title) from what `script` returned, nil when it cannot be read.
    /// WebKit hands back the script's string itself (Android wraps it in one more JSON string).
    public static func parse(_ raw: String?) -> (declared: String?, title: String?)? {
        guard let raw, let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func text(_ key: String) -> String? {
            guard let value = object[key] as? String,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value
        }
        return (text("site"), text("title"))
    }

    /// Play's isHomePage: the path is empty or /.
    public static func isHomePage(_ url: String) -> Bool {
        let path = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines))?.percentEncodedPath ?? ""
        return path.isEmpty || path == "/"
    }

    /// Play's fallback without a name read: the registrable domain without its suffix
    /// (shop.example.com → example); an address and the like as they are.
    public static func fallback(_ host: String) -> String {
        var h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if h.hasPrefix("www.") { h.removeFirst(4) }
        if !h.contains(".") || h.hasPrefix("[") || h.allSatisfy({ $0.isNumber || $0 == "." }) { return h }
        if let site = BrowserSiteKey.registrable(h) { return String(site.prefix { $0 != "." }) }
        guard let dot = h.lastIndex(of: ".") else { return h }
        return String(h[..<dot])
    }

    /// Play's initial: the name's first character (upper case for Latin letters); ? for an empty name.
    public static func initial(_ name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.first else { return "?" }
        return String(first).uppercased()
    }

    private static func split(_ title: String) -> [String] {
        let whole = title as NSString
        var parts: [String] = []
        var start = 0
        for match in separators.matches(in: title, range: NSRange(location: 0, length: whole.length)) {
            parts.append(whole.substring(with: NSRange(location: start, length: match.range.location - start)))
            start = match.range.location + match.range.length
        }
        parts.append(whole.substring(from: start))
        return parts
    }

    private static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let collapsed = spaces.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length),
                                                        withTemplate: " ")
        let trimmed = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Play counts UTF-16 units; whole characters are kept here.
        guard trimmed.utf16.count > maximumLength else { return trimmed }
        var cut = ""
        for character in trimmed {
            guard cut.utf16.count + character.utf16.count <= maximumLength else { break }
            cut.append(character)
        }
        while cut.last?.isWhitespace == true { cut.removeLast() }
        return cut
    }
}

/// Play's SiteTiles: a tile's colour without an icon, picked by the host (not
/// counting www), the same for a website every time.
public enum BrowserSiteTiles {
    /// Colours that hold white letters in light and dark (ARGB).
    public static let palette: [UInt32] = [
        0xFFE5533D, 0xFFF08A24, 0xFFC9A100, 0xFF2E9E5B, 0xFF16A0A0,
        0xFF2F7DE1, 0xFF5B5BD6, 0xFF9A4FD0, 0xFFD6457F, 0xFF6B7280,
    ]

    public static func color(_ host: String) -> UInt32 {
        var key = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.hasPrefix("www.") { key.removeFirst(4) }
        // FNV-1a over UTF-16 units in 32-bit integers, as Play computes it: close hosts still differ, every run alike.
        var hash = Int32(bitPattern: 0x811C9DC5)
        for unit in key.utf16 { hash = (hash ^ Int32(unit)) &* 0x01000193 }
        let count = Int32(palette.count)
        return palette[Int(((hash % count) + count) % count)]
    }
}

/// Play takes a site's icon from what its WebView receives (WebTab onIcon), at
/// least 16 pixels and saved at most 128 pixels square as PNG. WebKit on iOS
/// gives no icon, so the page's declared icon (link rel="icon"), or the site's
/// /favicon.ico as browsers use without one, is read once the page has loaded;
/// it is fetched only when BrowserSiteLooks.iconTargets says the host needs one.
public enum BrowserSiteIcons {
    /// Play's MIN_ICON_PX and MAX_ICON_PX.
    public static let minimumPixels = 16
    public static let maximumPixels = 128
    /// An icon file larger than this is not read.
    public static let maximumBytes = 512 * 1024

    /// Reads, only reading, the declared icon in the main frame: the largest declared size up to 256 pixels, else
    /// the first; SVG is left out (it is not a bitmap). The result is its absolute address, or "".
    public static let script = """
    (function(){try{var best='',score=-1,ls=document.querySelectorAll('link[rel][href]');for(var i=0;i<ls.length;i++){var l=ls[i];var rel=' '+String(l.getAttribute('rel')||'').toLowerCase().replace(/\\s+/g,' ')+' ';if(rel.indexOf(' icon ')<0)continue;var t=String(l.getAttribute('type')||'').toLowerCase(),h=String(l.href||'');if(!h||t.indexOf('svg')>=0||/\\.svg([?#]|$)/i.test(h))continue;var m=String(l.getAttribute('sizes')||'').match(/(\\d+)[xX](\\d+)/),n=m?parseInt(m[1],10):0,s=n>0&&n<=256?n:(n>256?0:1);if(s>score){score=s;best=h;}}return best;}catch(x){return '';}})()
    """

    /// Where to fetch the icon of `page`: the declared address when it is a bitmap the browser may open (https
    /// the browser allows, or the page's own host and scheme), a small data: image, or the site's /favicon.ico.
    public static func source(declared: String?, page: URL) -> URL? {
        guard let scheme = page.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = page.host, !host.isEmpty else { return nil }
        if let declared = declared?.trimmingCharacters(in: .whitespacesAndNewlines), !declared.isEmpty,
           let url = URL(string: declared) {
            if url.scheme?.lowercased() == "data" {
                if declared.utf8.count <= maximumBytes * 2, declared.lowercased().hasPrefix("data:image/"),
                   !declared.lowercased().hasPrefix("data:image/svg") { return url }
            } else if allows(url, page: page) {
                return url
            }
        }
        var parts = URLComponents()
        parts.scheme = scheme; parts.host = host; parts.port = page.port; parts.path = "/favicon.ico"
        return parts.url
    }

    /// An icon address (also after a redirect) may be fetched: https the browser allows, or the page's own host
    /// with the page's scheme.
    public static func allows(_ icon: URL, page: URL) -> Bool {
        guard let scheme = icon.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = icon.host?.lowercased(), !host.isEmpty else { return false }
        if host == page.host?.lowercased(), scheme == page.scheme?.lowercased(), icon.port == page.port { return true }
        return BrowserManualNavigationPolicy.allows(icon)
    }

    /// Play's onIcon size rule: nil below `minimumPixels` on either side, otherwise the square side it is saved at.
    public static func side(width: Int, height: Int) -> Int? {
        guard width >= minimumPixels, height >= minimumPixels else { return nil }
        return min(max(width, height), maximumPixels)
    }
}
