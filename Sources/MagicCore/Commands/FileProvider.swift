import AppKit

/// Files and folders from the Spotlight index (same data Spotlight uses — fast, no own indexing).
/// Queries run asynchronously; `onUpdate` fires (on main) when results arrive.
/// Must be used from the main thread (NSMetadataQuery runs on the main run loop).
public final class FileProvider: LauncherProvider {
    public let name = "Dateien"
    public var onUpdate: (() -> Void)?
    public var maxResults = 15
    /// Minimum query length before searching (short queries match half the disk).
    public var minLength = 2
    /// Paths containing one of these are noise for a launcher.
    public var excludedPathParts = ["/Library/", "/node_modules/", "/.git/", "/.build/", "/.Trash/",
                                    "/DerivedData/", "/__pycache__/", "/.venv/", "/venv/"]

    public enum Weight {
        public static let name = 1.6
        public static let folder = 0.6
    }

    public struct Hit: Sendable {
        public var url: URL
        public var lastUsed: Date?
        public var isFolder: Bool
    }

    public private(set) var hits: [Hit] = []
    public private(set) var searchedFor = ""
    private var query: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []

    public init() {}

    public func refresh() {}

    public func items(for raw: String) -> [LauncherItem] {
        let q = WindowQuery.parse(raw)
        let text = q.words.joined(separator: " ")
        guard q.app == nil, text.count >= minLength else {
            stop()
            return []
        }
        if text != searchedFor { start(words: q.words) }

        // Results may still be from the previous query: re-scoring drops what no longer matches.
        return hits.enumerated().compactMap { i, hit in
            let fileName = hit.url.lastPathComponent
            let folder = hit.url.deletingLastPathComponent().path
            let fields = [SearchField("file name", fileName, weight: Weight.name),
                          SearchField("folder", CwdResolver.abbreviate(folder), weight: Weight.folder)]
            guard var (score, reasons) = Ranker().score(fields: fields, words: q.words) else { return nil }
            // Spotlight sorts by last use: keep a little of that order.
            let bonus = 0.3 / Double(1 + i)
            score += bonus
            reasons.append(String(format: "zuletzt geöffnet #%d = %.2f", i + 1, bonus))
            return LauncherItem(id: "file:\(hit.url.path)", title: fileName,
                                subtitle: CwdResolver.abbreviate(folder) + (hit.isFolder ? " · Ordner" : ""),
                                badge: hit.isFolder ? "▸" : "◻︎", iconPath: hit.url.path,
                                score: score, reasons: reasons, preview: { PreviewBuilder.file(hit.url) }) {
                NSWorkspace.shared.open(hit.url)
            }
        }
    }

    // MARK: Spotlight query

    func start(words: [String]) {
        stop()
        searchedFor = words.joined(separator: " ")
        let q = NSMetadataQuery()
        var preds = words.map { NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, "*\($0)*") }
        // Apps come from the AppProvider.
        preds.append(NSPredicate(format: "NOT (%K == %@)", "kMDItemContentType", "com.apple.application-bundle"))
        q.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: preds)
        q.searchScopes = [NSMetadataQueryUserHomeScope]
        q.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
        let nc = NotificationCenter.default
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryGatheringProgress] {
            observers.append(nc.addObserver(forName: name, object: q, queue: .main) { [weak self] _ in
                self?.collect(q)
            })
        }
        query = q
        q.start()
    }

    func stop() {
        query?.stop()
        query = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        searchedFor = ""
    }

    private func collect(_ q: NSMetadataQuery) {
        guard q === query else { return }
        q.disableUpdates()
        defer { q.enableUpdates() }
        var found: [Hit] = []
        // Results are sorted by last use; scan a bounded prefix.
        for i in 0..<min(q.resultCount, 400) {
            guard let item = q.result(at: i) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  !excludedPathParts.contains(where: path.contains) else { continue }
            let type = item.value(forAttribute: NSMetadataItemContentTypeKey) as? String
            found.append(Hit(url: URL(fileURLWithPath: path),
                             lastUsed: item.value(forAttribute: "kMDItemLastUsedDate") as? Date,
                             isFolder: type == "public.folder"))
            if found.count >= maxResults { break }
        }
        hits = found
        onUpdate?()
    }
}

/// Last launcher row: "Claude fragen: …" opens a new claude.ai chat with the text in Firefox
/// (falls back to the default browser). Also reachable directly with ⌘↩.
public final class ClaudeProvider: LauncherProvider {
    public let name = "Claude"
    public var browserBundleID = "org.mozilla.firefox"

    public init() {}
    public func refresh() {}

    public static func url(for text: String) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let q = text.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "https://claude.ai/new?q=\(q)")
    }

    public func ask(_ text: String) throws {
        guard let url = Self.url(for: text) else { return }
        if let browser = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browserBundleID) {
            NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    public func items(for raw: String) -> [LauncherItem] {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, WindowQuery.parse(raw).app == nil else { return [] }
        return [LauncherItem(id: "claude", title: "Claude fragen: „\(text)“", subtitle: "Neuer Chat in Firefox · ⌘↩",
                             badge: "✳︎", iconBundleID: browserBundleID,
                             // Always last.
                             score: -1, reasons: ["immer letzter Eintrag"],
                             preview: { Preview(title: "Claude fragen",
                                                facts: [.init("Öffnet", "claude.ai – neuer Chat in Firefox"),
                                                        .init("Tipp", "⌘↩ geht von jeder Zeile aus")],
                                                sections: [.init("Text", [text])]) }) { [weak self] in
            try self?.ask(text)
        }]
    }
}
