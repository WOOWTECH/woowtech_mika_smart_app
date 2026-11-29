import Foundation

/// Whose a ledger cell is: the provider (its id, or the host of a request that names none), the model and
/// what the request was for. The purpose is only a dimension of the numbers; the page does not show it.
public struct ModelUsageKey: Hashable, Sendable {
    public let providerID: String
    public let model: String
    public let purpose: ModelUsagePurpose

    public init(providerID: String, model: String, purpose: ModelUsagePurpose) {
        self.providerID = providerID; self.model = model; self.purpose = purpose
    }
}

/// What a cell adds up (Android UsageCounts): input with its cache hits, output with its reasoning, the cache
/// hits, the requests made and how many of them brought no usable report. Sums saturate instead of wrapping.
public struct ModelUsageCounts: Equatable, Sendable {
    public var input: Int64
    public var output: Int64
    public var cached: Int64
    public var calls: Int64
    public var callsWithoutUsage: Int64

    public init(input: Int64 = 0, output: Int64 = 0, cached: Int64 = 0, calls: Int64 = 0, callsWithoutUsage: Int64 = 0) {
        self.input = input; self.output = output; self.cached = cached
        self.calls = calls; self.callsWithoutUsage = callsWithoutUsage
    }

    /// Input and output; cache hits are part of input and never added again.
    public var tokens: Int64 { Self.add(input, output) }

    public static func + (lhs: ModelUsageCounts, rhs: ModelUsageCounts) -> ModelUsageCounts {
        ModelUsageCounts(input: add(lhs.input, rhs.input), output: add(lhs.output, rhs.output), cached: add(lhs.cached, rhs.cached),
                         calls: add(lhs.calls, rhs.calls), callsWithoutUsage: add(lhs.callsWithoutUsage, rhs.callsWithoutUsage))
    }

    static func add(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : sum
    }
}

/// One cell: `hour` is a whole UTC hour, counted from 1970-01-01T00:00Z.
public struct ModelUsageRow: Equatable, Sendable {
    public let hour: Int64
    public let key: ModelUsageKey
    public let counts: ModelUsageCounts

    public init(hour: Int64, key: ModelUsageKey, counts: ModelUsageCounts) {
        self.hour = hour; self.key = key; self.counts = counts
    }
}

/// Everything the ledger holds; `providerNames` is each provider's name at its latest record, kept after the
/// provider is deleted.
public struct ModelUsageSnapshot: Equatable, Sendable {
    public let rows: [ModelUsageRow]
    public let providerNames: [String: String]
    public static let empty = ModelUsageSnapshot(rows: [], providerNames: [:])

    public init(rows: [ModelUsageRow], providerNames: [String: String]) {
        self.rows = rows; self.providerNames = providerNames
    }
}

/// The token usage ledger of this device (Android core/usage/UsageLedger.kt): every metered model request adds
/// to its cell of UTC hour × provider × model × purpose, and nothing else is kept: no text, key, address or
/// header. It lives only in [fileURL] (JSON, the Android layout), outside backups.
///
/// A record only adds in memory, from any thread; the whole file is written [flushDelay] later on a background
/// queue (atomically, so a write cut short leaves the previous file), so a process killed at once loses at most
/// those seconds. Only the last [keepDays] days are kept, pruned when read and when written; a file that cannot
/// be read starts an empty ledger. A nil [fileURL] keeps the ledger in memory.
public final class ModelUsageLedger: @unchecked Sendable {
    /// As Android (owner 11/29: kept 400 days).
    public static let keepDays = 400
    /// A bound on the file: past it the oldest hours go first. Far above a year of hourly use of a few models.
    public static let maximumRows = 100_000
    /// Posted after every record, on the recording thread; the page counts again.
    public static let didChange = Notification.Name("ModelUsageLedger.didChange")
    static let hourSeconds: Int64 = 3_600
    private static let format = 1

    private struct Cell: Hashable {
        let hour: Int64
        let key: ModelUsageKey
    }

    public let fileURL: URL?
    private let now: @Sendable () -> Date
    private let flushDelay: TimeInterval
    private let keepDays: Int
    private let lock = NSLock()
    private let writeLock = NSLock()
    private let queue = DispatchQueue(label: "ModelUsageLedger.flush", qos: .utility)
    private var cells: [Cell: ModelUsageCounts] = [:]
    private var names: [String: String] = [:]
    private var dirty = false
    private var flushQueued = false
    private var changes = 0

    public init(fileURL: URL?, now: @escaping @Sendable () -> Date = { Date() }, flushDelay: TimeInterval = 2,
                keepDays: Int = ModelUsageLedger.keepDays) {
        self.fileURL = fileURL; self.now = now; self.flushDelay = flushDelay; self.keepDays = keepDays
        load()
    }

    /// Moves on every record.
    public var version: Int {
        lock.lock(); defer { lock.unlock() }
        return changes
    }

    /// One request as the transport saw it. A request never handed over (it failed while being built) has neither
    /// a request nor tokens to count, as Android leaves out a call without an HTTP attempt; a request without a
    /// usable report (failed, cut, cancelled, or the provider sent none) counts as a call without usage.
    public func record(providerID: String, providerName: String, model: String, purpose: ModelUsagePurpose,
                       usage: ModelTokenUsage?, dispatched: Bool, at date: Date) {
        guard dispatched else { return }
        let reported = usage?.isReported == true ? usage : nil
        let counts = ModelUsageCounts(input: Int64(reported?.inputTokens ?? 0), output: Int64(reported?.outputTokens ?? 0),
                                      cached: Int64(reported?.cachedInputTokens ?? 0), calls: 1,
                                      callsWithoutUsage: reported == nil ? 1 : 0)
        let cell = Cell(hour: Self.hour(of: date), key: ModelUsageKey(providerID: providerID, model: model, purpose: purpose))
        lock.lock()
        cells[cell] = (cells[cell] ?? ModelUsageCounts()) + counts
        if !providerName.isEmpty { names[providerID] = providerName }
        dirty = true
        changes &+= 1
        let schedule = !flushQueued && fileURL != nil
        if schedule { flushQueued = true }
        lock.unlock()
        if schedule {
            queue.asyncAfter(deadline: .now() + flushDelay) { [weak self] in try? self?.flush() }
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    public func snapshot() -> ModelUsageSnapshot {
        lock.lock(); defer { lock.unlock() }
        let rows = cells.map { ModelUsageRow(hour: $0.key.hour, key: $0.key.key, counts: $0.value) }
        return ModelUsageSnapshot(rows: rows.sorted(by: Self.ordered), providerNames: names)
    }

    /// Writes what has not been written yet, now (the queue calls it; also before the app goes to the background,
    /// and in tests). A failed write keeps the changes for the next one.
    public func flush() throws {
        guard let fileURL else { return }
        writeLock.lock(); defer { writeLock.unlock() }
        lock.lock()
        flushQueued = false
        guard dirty else { lock.unlock(); return }
        dirty = false
        prune()
        let data: Data
        do { data = try encoded() } catch { dirty = true; lock.unlock(); throw error }
        lock.unlock()
        do { try Self.write(data, to: fileURL) }
        catch {
            lock.lock(); dirty = true; lock.unlock()
            throw error
        }
    }

    static func hour(of date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 / Double(hourSeconds)).rounded(.down))
    }

    private static func ordered(_ lhs: ModelUsageRow, _ rhs: ModelUsageRow) -> Bool {
        if lhs.hour != rhs.hour { return lhs.hour < rhs.hour }
        if lhs.key.providerID != rhs.key.providerID { return lhs.key.providerID < rhs.key.providerID }
        if lhs.key.model != rhs.key.model { return lhs.key.model < rhs.key.model }
        return lhs.key.purpose.rawValue < rhs.key.purpose.rawValue
    }

    private var cutoffHour: Int64 { Self.hour(of: now()) - Int64(keepDays) * 24 }

    /// Under `lock`.
    private func prune() {
        let cutoff = cutoffHour
        cells = cells.filter { $0.key.hour >= cutoff }
        guard cells.count > Self.maximumRows else { return }
        let hours = cells.keys.map(\.hour).sorted()
        let first = hours[cells.count - Self.maximumRows]
        cells = cells.filter { $0.key.hour >= first }
    }

    // MARK: File (the Android layout: names, keys, rows of [hour, key, input, output, cached, calls, without usage])

    private struct File: Codable {
        var version: Int
        var names: [String: String]
        var keys: [Key]
        var rows: [[Int64]]
    }

    private struct Key: Codable {
        var provider: String
        var model: String
        var purpose: String
    }

    /// Under `lock`.
    private func encoded() throws -> Data {
        let rows = cells.map { ModelUsageRow(hour: $0.key.hour, key: $0.key.key, counts: $0.value) }.sorted(by: Self.ordered)
        var keys: [ModelUsageKey] = []
        var index: [ModelUsageKey: Int64] = [:]
        for row in rows where index[row.key] == nil {
            index[row.key] = Int64(keys.count)
            keys.append(row.key)
        }
        let file = File(version: Self.format, names: names,
                        keys: keys.map { Key(provider: $0.providerID, model: $0.model, purpose: $0.purpose.rawValue) },
                        rows: rows.map { row in
                            let c = row.counts
                            return [row.hour, index[row.key] ?? 0, c.input, c.output, c.cached, c.calls, c.callsWithoutUsage]
                        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(file)
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.version == Self.format else { return }
        let keys = file.keys.map { ModelUsageKey(providerID: $0.provider, model: $0.model,
                                                 purpose: ModelUsagePurpose(rawValue: $0.purpose) ?? .other) }
        let cutoff = cutoffHour
        var read: [Cell: ModelUsageCounts] = [:]
        for row in file.rows {
            // A row that is not seven counts, names no key or holds a negative count is skipped.
            guard row.count == 7, row[2...].allSatisfy({ $0 >= 0 }), keys.indices.contains(Int(clamping: row[1])) else { continue }
            guard row[0] >= cutoff else { continue }
            let cell = Cell(hour: row[0], key: keys[Int(row[1])])
            read[cell] = (read[cell] ?? ModelUsageCounts()) + ModelUsageCounts(input: row[2], output: row[3], cached: row[4],
                                                                             calls: row[5], callsWithoutUsage: row[6])
        }
        cells = read
        names = file.names
    }

    private static func write(_ data: Data, to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        let manager = FileManager.default
        if !manager.fileExists(atPath: folder.path) {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            // Like the conversation archive's folder: these numbers stay on this device, out of backups.
            var resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            var excluded = folder
            try? excluded.setResourceValues(resources)
        }
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}

/// The transport's sink (ModelProviderClient's `usageSink`): every metered request of every client lands here,
/// under the provider its configuration names (ModelConfiguration.usageSource).
extension ModelUsageLedger: ModelUsageSink {
    public func record(_ event: ModelUsageEvent) {
        // A request without a provider (the single setting before its import) is kept under its host.
        let host = event.baseURL.host ?? event.baseURL.absoluteString
        record(providerID: event.source?.providerID ?? host, providerName: event.source?.providerName ?? host,
               model: event.model, purpose: event.purpose, usage: event.usage, dispatched: event.dispatched, at: event.at)
    }
}
