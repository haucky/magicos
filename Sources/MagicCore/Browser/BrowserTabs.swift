import AppKit

/// "Close all other tabs" in the front window of a browser.
/// - Chrome family + Safari: AppleScript (official scripting interface).
/// - Firefox: no scripting interface → uses Firefox's own "Close Multiple Tabs → Close Other Tabs"
///   from the tab context menu via Accessibility (keeps pinned tabs, undo with ⌘⇧T).
public enum BrowserTabs {
    public static let chromeFamily: Set<String> = ["com.google.Chrome", "com.brave.Browser",
                                                    "com.microsoft.edgemac", "com.vivaldi.Vivaldi"]
    public static let safari = "com.apple.Safari"
    public static let firefox: Set<String> = ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
                                              "org.mozilla.nightly"]
    public static var supported: Set<String> { chromeFamily.union(firefox).union([safari]) }

    /// Closes all tabs except the active one in the browser's front window.
    /// Returns a short description of what happened (for the log).
    @discardableResult
    public static func closeOtherTabs(bundleID: String, pid: pid_t, dryRun: Bool = false) throws -> String {
        if chromeFamily.contains(bundleID) {
            return try closeViaAppleScript(bundleID: bundleID, activeIndex: "active tab index of w", dryRun: dryRun)
        }
        if bundleID == safari {
            return try closeViaAppleScript(bundleID: bundleID, activeIndex: "index of current tab of w", dryRun: dryRun)
        }
        if firefox.contains(bundleID) {
            return try closeFirefox(pid: pid, dryRun: dryRun)
        }
        throw MagicError.notFound("Tab-Steuerung für \(bundleID)")
    }

    static func closeViaAppleScript(bundleID: String, activeIndex: String, dryRun: Bool) throws -> String {
        let close = dryRun ? "" : "close tab i of w"
        let n = try AppleScript.run("""
        tell application id "\(bundleID)"
          set w to front window
          set keep to \(activeIndex)
          set n to count of tabs of w
          repeat with i from n to 1 by -1
            if i is not keep then
              \(close)
            end if
          end repeat
          return (n - 1) as text
        end tell
        """)
        return "\(dryRun ? "würde schließen" : "geschlossen"): \(n) Tabs"
    }

    // MARK: Firefox

    static let closeMultipleTitles = ["Close Multiple Tabs", "Mehrere Tabs schließen"]
    static let closeOtherTitles = ["Close Other Tabs", "Andere Tabs schließen"]

    static func closeFirefox(pid: pid_t, dryRun: Bool) throws -> String {
        guard AX.isTrusted else { throw MagicError.notFound("Bedienungshilfen-Berechtigung") }
        AX.enableFullTree(pid: pid)
        let app = AX.app(pid, timeout: 1.0)
        let window: AXUIElement? = AX.attr(app, kAXFocusedWindowAttribute) ?? AX.allWindows(pid: pid).first
        guard let window else { throw MagicError.notFound("Firefox-Fenster") }

        // The tab strip may need a moment right after enabling the accessibility tree.
        var tabs: [AXUIElement] = []
        for _ in 0..<20 {
            tabs = tabStrip(in: window)
            if !tabs.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard let active = tabs.first(where: { isSelected($0) }) else { throw MagicError.notFound("Tab-Leiste") }
        if tabs.count <= 1 { return "nur ein Tab offen" }

        // Open the context menu of the active tab (sets Firefox's "context tab"), then the submenu.
        AX.perform(active, kAXShowMenuAction)
        guard let multiple = waitFor(in: window, { isMenuItem($0, closeMultipleTitles) }) else {
            cancelMenu(pid: pid)
            throw MagicError.notFound("Menüeintrag „Close Multiple Tabs“")
        }
        AX.perform(multiple, kAXPressAction)
        guard let other = waitFor(in: window, { isMenuItem($0, closeOtherTitles) }) else {
            cancelMenu(pid: pid)
            throw MagicError.notFound("Menüeintrag „Close Other Tabs“")
        }
        if dryRun {
            cancelMenu(pid: pid)
            return "würde schließen: \(tabs.count - 1) Tabs (Menüpfad gefunden)"
        }
        AX.perform(other, kAXPressAction)
        return "geschlossen: bis zu \(tabs.count - 1) Tabs (angeheftete bleiben)"
    }

    /// Tabs of the browser's tab strip: the tab group whose selected tab has a close button
    /// (distinguishes it from the sidebar's tab group).
    static func tabStrip(in window: AXUIElement) -> [AXUIElement] {
        for group in findAll(in: window, maxDepth: 6, { AX.role($0) == kAXTabGroupRole as String }) {
            let tabs = AX.children(group).filter { AX.subrole($0) == "AXTabButton" }
            if let sel = tabs.first(where: isSelected),
               AX.children(sel).contains(where: { AX.role($0) == kAXButtonRole as String }) {
                return tabs
            }
        }
        return []
    }

    static func isSelected(_ el: AXUIElement) -> Bool {
        ((AX.attr(el, kAXValueAttribute) as NSNumber?)?.intValue ?? 0) == 1
    }

    static func isMenuItem(_ el: AXUIElement, _ titles: [String]) -> Bool {
        AX.role(el) == kAXMenuItemRole as String && titles.contains(AX.title(el) ?? "")
    }

    static func waitFor(in root: AXUIElement, timeout: TimeInterval = 1.0, _ match: (AXUIElement) -> Bool) -> AXUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let el = findAll(in: root, maxDepth: 6, match).first { return el }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        return nil
    }

    static func findAll(in root: AXUIElement, maxDepth: Int, _ match: (AXUIElement) -> Bool) -> [AXUIElement] {
        var out: [AXUIElement] = []
        func walk(_ el: AXUIElement, _ depth: Int) {
            if match(el) { out.append(el) }
            guard depth < maxDepth else { return }
            for c in AX.children(el) { walk(c, depth + 1) }
        }
        walk(root, 0)
        return out
    }

    /// Closes open menus (Escape, twice for menu + submenu) in the given app.
    static func cancelMenu(pid: pid_t) {
        for _ in 0..<2 {
            for down in [true, false] {
                CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.postToPid(pid)
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }
}
