import AppKit

/// Aggregates all window sources; the single entry point used by CLI and app.
public final class WindowService {
    public var sources: [WindowSource]
    public var store: FocusStore?
    public var ranker = Ranker()
    /// Duration per source of the last `entries()` call, for diagnostics.
    public private(set) var lastTimings: [String] = []

    public init(sources: [WindowSource], store: FocusStore? = nil) {
        self.sources = sources
        self.store = store
    }

    /// Default setup: Terminal, Finder, all other apps — with the shared focus history.
    public static func standard(store: FocusStore = FocusStore(), includeScrollback: Bool = false) -> WindowService {
        WindowService(sources: [TerminalSource(includeScrollback: includeScrollback),
                                FinderSource(store: store),
                                AXWindowSource()],
                      store: store)
    }

    /// Enumerates all windows (with lastUsed from the history). Errors from one source don't hide the others.
    public func entries() -> (entries: [WindowEntry], errors: [String]) {
        var all: [WindowEntry] = []
        var errors: [String] = []
        var timings: [String] = []
        for s in sources {
            let t0 = Date()
            do { all += try s.entries() } catch { errors.append("\(s.name): \(error)") }
            timings.append(String(format: "%@ %.0fms", s.name, Date().timeIntervalSince(t0) * 1000))
        }
        lastTimings = timings
        store?.apply(to: &all)
        return (all, errors)
    }

    public func search(_ query: String, in entries: [WindowEntry]) -> [RankedEntry] {
        ranker.rank(entries, query: query)
    }

    public func focus(_ entry: WindowEntry) throws {
        try focus(entry.ref)
    }

    public func focus(_ ref: WindowRef) throws {
        guard let source = sources.first(where: { $0.handles(ref) }) else {
            throw MagicError.notFound("Quelle für \(ref.id)")
        }
        try source.focus(ref)
    }

    /// Jumps to the most recently used Terminal tab — or, if Terminal is already in front,
    /// to the one used before the current tab (like ⌘Tab, but for Terminal tabs).
    @discardableResult
    public func jumpToPreviousTerminal() throws -> FocusRecord {
        guard let store else { throw MagicError.notFound("Fokus-Verlauf") }
        store.reload()
        let terminal = sources.first { $0.handles(.terminalTab(windowID: 0, tabIndex: 0, tty: "")) }
        guard let terminal else { throw MagicError.notFound("Terminal-Quelle") }

        let inFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == WindowApp.terminal.bundleID
        let current = inFront ? TerminalSource.frontTab()?.tty : nil
        for record in store.history(bundleID: WindowApp.terminal.bundleID) {
            guard let tty = record.tty, tty != current else { continue }
            // Tabs that were closed in the meantime fail to focus → try the next one.
            if (try? terminal.focus(.terminalTab(windowID: 0, tabIndex: 0, tty: tty))) != nil { return record }
        }
        throw MagicError.notFound("früheres Terminal-Fenster im Verlauf")
    }
}

/// Exposes open windows as launcher items.
public final class WindowProvider: LauncherProvider {
    public let name = "Fenster"
    public let service: WindowService
    public private(set) var cached: [WindowEntry] = []
    public private(set) var lastErrors: [String] = []

    public init(service: WindowService) {
        self.service = service
    }

    private let queue = DispatchQueue(label: "magicos.window-refresh", qos: .userInitiated)
    private var running = false
    private var pending: [() -> Void] = []

    /// Synchronous refresh (CLI).
    public func refresh() {
        service.store?.reload()
        (cached, lastErrors) = service.entries()
        Log.write("refresh: \(cached.count) windows" + (lastErrors.isEmpty ? "" : ", errors: \(lastErrors)"))
    }

    /// Reads windows on a background queue and publishes the result on main. Calls arriving while a
    /// refresh runs are coalesced into one follow-up refresh. Must be called from the main thread.
    public func refreshInBackground(_ done: @escaping () -> Void) {
        pending.append(done)
        guard !running else { return }
        running = true
        let callbacks = pending
        pending = []
        queue.async { [self] in
            service.store?.reload()
            let t0 = Date()
            let (entries, errors) = service.entries()
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            Log.write("refresh: \(entries.count) windows in \(ms)ms (\(service.lastTimings.joined(separator: ", ")))"
                      + (errors.isEmpty ? "" : ", errors: \(errors)"))
            DispatchQueue.main.async { [self] in
                cached = entries
                lastErrors = errors
                running = false
                callbacks.forEach { $0() }
                if !pending.isEmpty { refreshInBackground {} }
            }
        }
    }

    public func items(for query: String) -> [LauncherItem] {
        service.search(query, in: cached).map { r in
            let e = r.entry
            var item = LauncherItem(id: e.id, title: e.title, subtitle: e.subtitle,
                                badge: String(e.app.name.prefix(1)), iconBundleID: e.app.bundleID,
                                score: r.score, reasons: r.reasons,
                                preview: { PreviewBuilder.window(e) },
                                action: { [service] in try service.focus(e) })
            item.windowNumber = e.windowNumber
            return item
        }
    }
}
