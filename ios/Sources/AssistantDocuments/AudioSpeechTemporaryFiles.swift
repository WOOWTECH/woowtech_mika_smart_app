import Foundation

/// Owns only speech-UUID.caf files in its dedicated directory. A share holds a
/// lease until the sheet closes, then a grace period lets receivers finish reading.
public final class AudioSpeechTemporaryFiles {
    public enum Failure: Error { case capacity }
    public static let retention: TimeInterval = 24 * 60 * 60
    public static let shareGrace: TimeInterval = 30
    private let directory: URL
    private let legacyDirectory: URL?
    private let lock = NSLock()
    private var reserved: Set<URL> = []
    private var sharing: Set<URL> = []
    private var grace: [URL: Date] = [:]
    private var retired: Set<URL> = []
    private let maximumFiles: Int
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let removeItem: (URL) throws -> Void
    private var retrying: Set<URL> = []

    public init(directory: URL, legacyDirectory: URL? = nil, maximumFiles: Int = 8,
                schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: work)
                }, removeItem: @escaping (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) {
        self.directory = directory.standardizedFileURL
        self.legacyDirectory = legacyDirectory?.standardizedFileURL
        self.maximumFiles = max(1, maximumFiles)
        self.schedule = schedule
        self.removeItem = removeItem
    }

    public func reserve(now: Date = Date()) throws -> URL {
        lock.lock(); defer { lock.unlock() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        cleanLocked(now: now)
        let scan = managedFiles(in: directory)
        // Refuse new files when the bounded scan cannot account for the directory.
        // Foundation may enumerate /var/... as /private/var/... on macOS.
        // Within this one directory the filename is the stable file identity.
        let names = Set(scan.files.map(\.lastPathComponent)).union(reserved.map(\.lastPathComponent))
        guard !scan.incomplete, names.count < maximumFiles else { throw Failure.capacity }
        let url = directory.appendingPathComponent("speech-\(UUID().uuidString).caf")
        reserved.insert(url)
        return url
    }

    /// Protect a source before presenting the share sheet.
    public func beginShare(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        guard reserved.contains(url), !retired.contains(url) else { return }
        sharing.insert(url)
    }

    /// Safe to call twice, e.g. completion followed by sheet dismissal.
    public func endShare(_ url: URL, now: Date = Date()) {
        lock.lock()
        guard sharing.remove(url) != nil else { lock.unlock(); return }
        grace[url] = now.addingTimeInterval(Self.shareGrace)
        let needsCleanup = retired.contains(url)
        lock.unlock()
        if needsCleanup { scheduleCleanup(after: Self.shareGrace) }
    }

    /// Remove an unused result, or defer removal if a share may still read it.
    @discardableResult public func retire(_ url: URL, now: Date = Date()) -> Bool {
        lock.lock()
        guard reserved.contains(url) else { lock.unlock(); return true }
        retired.insert(url)
        if sharing.contains(url) { lock.unlock(); return true }
        let wait = max(0, (grace[url] ?? .distantPast).timeIntervalSince(now))
        if wait > 0 { lock.unlock(); scheduleCleanup(after: wait); return true }
        let removed = removeLocked(url)
        lock.unlock()
        return removed
    }

    /// Retry a failed removal at most three times. Failed files remain tracked
    /// for a later clean/reserve, even after this bounded retry has finished.
    @discardableResult public func retireWithRetry(_ url: URL) -> Bool {
        guard !retire(url) else { return true }
        lock.lock()
        let start = retired.contains(url) && retrying.insert(url).inserted
        lock.unlock()
        if start { retryRetirement(url, remaining: 3, delay: 1) }
        return false
    }

    public func pendingRetiredCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        return retired.count
    }

    private func retryRetirement(_ url: URL, remaining: Int, delay: TimeInterval) {
        // Retain the owner through the bounded retries, including if the view
        // controller is released. retire() still honors share leases and grace.
        schedule(delay) { [self] in
            let removed = retire(url)
            if !removed && remaining > 1 {
                retryRetirement(url, remaining: remaining - 1, delay: delay * 2)
            } else {
                lock.lock(); retrying.remove(url); lock.unlock()
            }
        }
    }

    /// Retry deferred/failed removals and purge old files from this feature only.
    public func clean(now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        cleanLocked(now: now)
    }

    private func scheduleCleanup(after delay: TimeInterval) {
        schedule(delay) { [weak self] in self?.clean() }
    }

    private func cleanLocked(now: Date) {
        for url in retired where !sharing.contains(url) && (grace[url] ?? .distantPast) <= now {
            _ = removeLocked(url)
        }
        let reservedNames = Set(reserved.map(\.lastPathComponent))
        for root in [directory, legacyDirectory].compactMap({ $0 }) {
            for url in managedFiles(in: root).files {
                // Directory enumeration can resolve an ancestor symlink even
                // though the URL returned by reserve() still uses its alias.
                if root == directory && reservedNames.contains(url.lastPathComponent) { continue }
                guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      now.timeIntervalSince(modified) >= Self.retention else { continue }
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func removeLocked(_ url: URL) -> Bool {
        do {
            if FileManager.default.fileExists(atPath: url.path) { try removeItem(url) }
            reserved.remove(url); retired.remove(url); grace.removeValue(forKey: url)
            return true
        } catch { return false }
    }

    private func managedFiles(in root: URL) -> (files: [URL], incomplete: Bool) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        guard FileManager.default.fileExists(atPath: root.path) else { return ([], false) }
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                               options: [.skipsSubdirectoryDescendants]) else { return ([], true) }
        var matches: [URL] = []
        var scanned = 0
        while let url = enumerator.nextObject() as? URL {
            scanned += 1
            if scanned > 2_048 { return (matches, true) }
            let name = url.lastPathComponent
            guard name.hasPrefix("speech-"), name.hasSuffix(".caf"),
                  let id = UUID(uuidString: String(name.dropFirst(7).dropLast(4))),
                  name == "speech-\(id.uuidString).caf",
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            matches.append(url)
        }
        return (matches, false)
    }
}
