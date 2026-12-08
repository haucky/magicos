import AppKit

/// Finder windows and tabs.
/// - Active tab of each window (name + path): AppleScript.
/// - Background tabs (name only): Accessibility, from the window's tab bar. Their paths come from
///   the focus history (remembered when the tab was last active).
public struct FinderSource: WindowSource {
    public let name = "Finder"
    public let app = WindowApp.finder
    public var store: FocusStore?

    public enum Weight {
        public static let name = 3.0
        public static let path = 2.0
        // Same as for other apps (AXWindowSource): typing the app name lists its windows.
        public static let appName = 2.0
    }

    public init(store: FocusStore? = nil) {
        self.store = store
    }

    struct RawWindow {
        var id: Int
        var name: String
        var path: String?
        var minimized: Bool
        var zOrder: Int
        var bounds: CGRect // top-left origin, same as AX
    }

    struct Tab {
        var name: String
        var selected: Bool
        var element: AXUIElement
    }

    /// Bulk queries (one Apple event per property for all windows) — much faster than a per-window loop.
    static let script = """
    set RS to character id 30
    set US to character id 31
    tell application "Finder"
      set wids to id of every Finder window
      set wnames to name of every Finder window
      set wcols to collapsed of every Finder window
      set wbs to bounds of every Finder window
      set paths to {}
      try
        repeat with a in (target of every Finder window as alias list)
          set end of paths to POSIX path of a
        end repeat
      on error
        -- Some window shows no folder (Recents, AirDrop, search): fall back to one query per window.
        set paths to {}
        repeat with i from 1 to count of wids
          try
            set end of paths to POSIX path of (target of Finder window i as alias)
          on error
            set end of paths to ""
          end try
        end repeat
      end try
    end tell
    set out to ""
    repeat with i from 1 to count of wids
      set b to item i of wbs
      set out to out & (item i of wids) & US & (item i of wnames) & US & (item i of paths) & US & (item i of wcols) & US & (i - 1) & US & (item 1 of b) & US & (item 2 of b) & US & (item 3 of b) & US & (item 4 of b) & RS
    end repeat
    return out
    """

    func rawWindows() throws -> [RawWindow] {
        guard AppleScript.isRunning(app.bundleID) else { return [] }
        return AppleScript.table(try AppleScript.run(Self.script)).compactMap { c in
            guard c.count >= 9, let id = Int(c[0]), let z = Int(c[4]),
                  let x1 = Double(c[5]), let y1 = Double(c[6]), let x2 = Double(c[7]), let y2 = Double(c[8]) else { return nil }
            return RawWindow(id: id, name: c[1], path: Self.cleanPath(c[2]), minimized: c[3] == "true",
                             zOrder: z, bounds: CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1))
        }
    }

    /// "" → nil, "/a/b/" → "/a/b" (AppleScript POSIX paths of folders end with a slash).
    static func cleanPath(_ p: String) -> String? {
        if p.isEmpty { return nil }
        return p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
    }

    // MARK: Accessibility (tabs)

    static var finderPID: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: WindowApp.finder.bundleID).first?.processIdentifier
    }

    /// Finds the AX window matching an AppleScript window (by frame; title as tie-breaker).
    static func axWindow(for w: RawWindow, in axWindows: [AXUIElement]) -> AXUIElement? {
        let close = axWindows.filter { ax in
            guard let f = AX.frame(ax) else { return false }
            return abs(f.minX - w.bounds.minX) < 3 && abs(f.minY - w.bounds.minY) < 3
                && abs(f.width - w.bounds.width) < 3 && abs(f.height - w.bounds.height) < 3
        }
        return close.first { AX.title($0) == w.name } ?? close.first
    }

    static func tabs(of window: AXUIElement) -> [Tab] {
        guard let group = AX.find(role: kAXTabGroupRole, in: window, maxDepth: 2).first else { return [] }
        return AX.children(group).filter { AX.role($0) == kAXRadioButtonRole }.map { el in
            Tab(name: AX.title(el) ?? "", selected: ((AX.attr(el, kAXValueAttribute) as NSNumber?)?.intValue ?? 0) == 1, element: el)
        }
    }

    /// Front Finder window: (id, name of active tab, path).
    public static func frontTab() -> (windowID: Int, name: String, path: String?)? {
        guard AppleScript.isRunning(WindowApp.finder.bundleID),
              let out = try? AppleScript.run("""
              tell application "Finder"
                if (count of Finder windows) is 0 then return ""
                set w to Finder window 1
                set p to ""
                try
                  set p to POSIX path of (target of w as alias)
                end try
                return ((id of w) as text) & (character id 31) & (name of w) & (character id 31) & p
              end tell
              """) else { return nil }
        let c = out.split(separator: AppleScript.US, omittingEmptySubsequences: false).map(String.init)
        guard c.count == 3, let id = Int(c[0]) else { return nil }
        return (id, c[1], cleanPath(c[2]))
    }

    /// Closes every Finder window (with all its tabs). Returns how many windows were open.
    @discardableResult
    public static func closeAllWindows(dryRun: Bool = false) throws -> Int {
        guard AppleScript.isRunning(WindowApp.finder.bundleID) else { return 0 }
        let out = try AppleScript.run("""
        tell application "Finder"
          set n to count of Finder windows
          \(dryRun ? "" : "close every Finder window")
          return n as text
        end tell
        """)
        return Int(out) ?? 0
    }

    // MARK: WindowSource

    public func handles(_ ref: WindowRef) -> Bool {
        if case .finderTab = ref { return true }
        return false
    }

    public func entries() throws -> [WindowEntry] {
        let windows = try rawWindows()
        let axWindows = (AX.isTrusted ? Self.finderPID.map { AX.windows(AX.app($0)) } : nil) ?? []

        // Finder's AppleScript ids aren't window-server ids: match by frame instead.
        let serverWindows = Self.finderPID.map { WindowServer.windows(pid: $0) } ?? []

        var result: [WindowEntry] = []
        for w in windows {
            let number = serverWindows.first { WindowServer.sameFrame($0.frame, w.bounds) }?.number
            let tabs = Self.axWindow(for: w, in: axWindows).map(Self.tabs(of:)) ?? []
            if tabs.isEmpty {
                var e = entry(window: w, tabIndex: nil, name: w.name, path: w.path, selected: true)
                e.windowNumber = number
                result.append(e)
                continue
            }
            for (i, tab) in tabs.enumerated() {
                let path = tab.selected
                    ? w.path
                    : store?.records[FocusStore.finderKey(windowID: w.id, name: tab.name)]?.path
                var e = entry(window: w, tabIndex: i + 1, name: tab.name, path: path, selected: tab.selected)
                e.windowNumber = number
                e.isBackgroundTab = !tab.selected
                result.append(e)
            }
        }
        return result
    }

    func entry(window w: RawWindow, tabIndex: Int?, name: String, path: String?, selected: Bool) -> WindowEntry {
        var fields = [SearchField("name", name, weight: Weight.name)]
        if let path { fields.append(.init("path", CwdResolver.abbreviate(path), weight: Weight.path)) }
        fields.append(.init("app", "Finder", weight: Weight.appName))

        var sub: [String] = [path.map(CwdResolver.abbreviate) ?? "Pfad unbekannt (Tab noch nicht aktiv gewesen)"]
        if !selected { sub.append("Hintergrund-Tab") }
        let z = w.zOrder * 10 + (selected ? 0 : (tabIndex ?? 0))
        return WindowEntry(app: app, ref: .finderTab(windowID: w.id, tabIndex: tabIndex, name: name),
                           title: name, subtitle: sub.joined(separator: " · "),
                           fields: fields, zOrder: z, isMinimized: w.minimized, path: path)
    }

    public func focus(_ ref: WindowRef) throws {
        guard case let .finderTab(windowID, tabIndex, name) = ref else { return }
        let w = try rawWindows().first { $0.id == windowID }
        guard let w else { throw MagicError.notFound("Finder-Fenster \(windowID)") }

        // Un-minimize first: a minimized window has no usable AX tab bar.
        try AppleScript.run("""
        tell application "Finder"
          if collapsed of window id \(windowID) then set collapsed of window id \(windowID) to false
          set index of window id \(windowID) to 1
        end tell
        """)

        if tabIndex != nil {
            guard AX.isTrusted else { throw MagicError.appleScript("Tabs wechseln braucht die Bedienungshilfen-Berechtigung") }
            // Re-read the frame: un-minimizing may have changed nothing, but be safe.
            let fresh = (try? rawWindows().first { $0.id == windowID }) ?? w
            let axWindows = Self.finderPID.map { AX.windows(AX.app($0)) } ?? []
            if let axw = Self.axWindow(for: fresh, in: axWindows) {
                let tabs = Self.tabs(of: axw)
                // By name first (tabs may have been reordered), index as fallback.
                let tab = tabs.first { $0.name == name } ?? tabIndex.flatMap { tabs.indices.contains($0 - 1) ? tabs[$0 - 1] : nil }
                if let tab, !tab.selected { AX.perform(tab.element, kAXPressAction) }
            }
        }

        AppActivation.activateAndWait(bundleID: app.bundleID)
        try AppleScript.run("tell application \"Finder\" to set index of window id \(windowID) to 1")
    }
}
