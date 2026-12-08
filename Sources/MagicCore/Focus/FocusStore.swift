import Foundation

/// One remembered focus: which window/tab the user looked at, and when last.
public struct FocusRecord: Codable, Sendable, Equatable {
    public var key: String
    public var bundleID: String
    public var title: String
    /// Finder: folder path of that tab (lets us show paths for background tabs).
    public var path: String?
    /// Terminal: tty of the tab.
    public var tty: String?
    public var lastUsed: Date

    public init(key: String, bundleID: String, title: String, path: String? = nil, tty: String? = nil, lastUsed: Date) {
        self.key = key
        self.bundleID = bundleID
        self.title = title
        self.path = path
        self.tty = tty
        self.lastUsed = lastUsed
    }
}

/// Persistent focus history, shared between app (writes) and CLI (reads).
/// Stored as JSON in ~/Library/Application Support/magicos/focus.json.
public final class FocusStore {
    public static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/magicos/focus.json")

    public let url: URL
    /// Used from the tracker (background), launcher refresh (background) and hotkeys (main).
    private let lock = NSRecursiveLock()
    private var _records: [String: FocusRecord] = [:]
    public var records: [String: FocusRecord] {
        lock.lock(); defer { lock.unlock() }
        return _records
    }
    public var maxRecords = 1000

    public init(url: URL = FocusStore.defaultURL) {
        self.url = url
        reload()
    }

    // MARK: Keys (one per window/tab, stable across launcher refreshes)

    public static func terminalKey(tty: String) -> String { "t:\(tty)" }
    public static func finderKey(windowID: Int, name: String) -> String { "f:\(windowID):\(name)" }
    public static func windowKey(bundleID: String, title: String) -> String { "w:\(bundleID):\(title)" }

    public static func key(for entry: WindowEntry) -> String {
        switch entry.ref {
        case let .terminalTab(_, _, tty): return terminalKey(tty: tty)
        case let .finderTab(w, _, name): return finderKey(windowID: w, name: name)
        case let .axWindow(_, _, title): return windowKey(bundleID: entry.app.bundleID, title: title)
        }
    }

    // MARK: Read

    public func reload() {
        guard let data = try? Data(contentsOf: url) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let list = try? dec.decode([FocusRecord].self, from: data) {
            lock.lock(); defer { lock.unlock() }
            _records = Dictionary(list.map { ($0.key, $0) }, uniquingKeysWith: { a, b in a.lastUsed > b.lastUsed ? a : b })
        }
    }

    public func lastUsed(_ key: String) -> Date? { records[key]?.lastUsed }

    /// Most recent first.
    public func history(bundleID: String? = nil) -> [FocusRecord] {
        records.values.filter { bundleID == nil || $0.bundleID == bundleID }.sorted { $0.lastUsed > $1.lastUsed }
    }

    /// Copies lastUsed from the history into the entries.
    public func apply(to entries: inout [WindowEntry]) {
        for i in entries.indices {
            entries[i].lastUsed = lastUsed(Self.key(for: entries[i]))
        }
    }

    // MARK: Write

    /// Returns true if the focused window changed (vs. just refreshing the timestamp).
    @discardableResult
    public func record(_ r: FocusRecord) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let latest = history().first?.key
        var r = r
        if r.path == nil { r.path = _records[r.key]?.path }
        _records[r.key] = r
        return latest != r.key
    }

    public func save() {
        lock.lock(); defer { lock.unlock() }
        var list = history()
        if list.count > maxRecords { list = Array(list.prefix(maxRecords)) }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(list) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
