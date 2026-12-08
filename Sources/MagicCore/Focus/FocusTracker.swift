import AppKit

/// Records which window/tab the user is looking at, into the FocusStore.
///
/// Polls once per second while an app is frontmost (plus immediately on every app switch).
/// Polling instead of AX notifications keeps it simple and also catches tab switches inside
/// Terminal/Finder, which don't always fire window-focus notifications.
public final class FocusTracker {
    public let store: FocusStore
    public var interval: TimeInterval = 1.0
    /// Called when the focused window changes (for logging / CLI output).
    public var onChange: ((FocusRecord) -> Void)?

    private var timer: Timer?
    /// AppleScript/AX calls take a few ms each; keep them off the main thread so typing never stutters.
    private let queue = DispatchQueue(label: "magicos.focus-tracker", qos: .utility)
    private var busy = false
    private var observer: NSObjectProtocol?
    private var lastSave = Date.distantPast
    private let ownBundleID = Bundle.main.bundleIdentifier

    public init(store: FocusStore) {
        self.store = store
    }

    public func start() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.tickInBackground()
        }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in self?.tickInBackground() }
        tickInBackground()
    }

    /// Runs `tick()` on the tracker queue; skips if the previous tick is still running.
    /// `onChange` is called on the main thread.
    public func tickInBackground() {
        if busy { return }
        busy = true
        queue.async { [weak self] in
            guard let self else { return }
            let change = self.tickReturningChange()
            DispatchQueue.main.async {
                self.busy = false
                if let change { self.onChange?(change) }
            }
        }
    }

    public func stop() {
        timer?.invalidate()
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    /// Reads the current focus once and records it. Returns the record if the focused window changed.
    @discardableResult
    public func tickReturningChange() -> FocusRecord? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let bundleID = app.bundleIdentifier, bundleID != ownBundleID,
              let record = current(app: app, bundleID: bundleID) else { return nil }
        let changed = store.record(record)
        rememberPicture(pid: app.processIdentifier, changed: changed)
        // Save on every change, otherwise at most every 10 s (timestamps only).
        if changed || Date().timeIntervalSince(lastSave) > 10 {
            store.save()
            lastSave = Date()
        }
        return changed ? record : nil
    }

    private var lastPicture: (number: Int, date: Date)?
    /// How often the picture of the window you're working in is refreshed.
    public var pictureInterval: TimeInterval = 10

    /// Keeps a recent picture of the window in use, so previews can show it later even when it's
    /// on another Space or in full screen (where live capture isn't possible).
    private func rememberPicture(pid: pid_t, changed: Bool) {
        guard WindowServer.canCapture, let front = WindowServer.frontWindow(pid: pid) else { return }
        if !changed, let last = lastPicture, last.number == front.number,
           Date().timeIntervalSince(last.date) < pictureInterval { return }
        if WindowServer.capture(number: front.number) != nil { lastPicture = (front.number, Date()) }
    }

    func current(app: NSRunningApplication, bundleID: String) -> FocusRecord? {
        let now = Date()
        switch bundleID {
        case WindowApp.terminal.bundleID:
            guard let t = TerminalSource.frontTab() else { return nil }
            return FocusRecord(key: FocusStore.terminalKey(tty: t.tty), bundleID: bundleID, title: t.title,
                               path: nil, tty: t.tty, lastUsed: now)
        case WindowApp.finder.bundleID:
            guard let f = FinderSource.frontTab() else { return nil }
            return FocusRecord(key: FocusStore.finderKey(windowID: f.windowID, name: f.name), bundleID: bundleID,
                               title: f.name, path: f.path, tty: nil, lastUsed: now)
        default:
            guard AX.isTrusted,
                  let w: AXUIElement = AX.attr(AX.app(app.processIdentifier), kAXFocusedWindowAttribute),
                  let title = AX.title(w), !title.isEmpty else { return nil }
            return FocusRecord(key: FocusStore.windowKey(bundleID: bundleID, title: title), bundleID: bundleID,
                               title: title, path: nil, tty: nil, lastUsed: now)
        }
    }
}
