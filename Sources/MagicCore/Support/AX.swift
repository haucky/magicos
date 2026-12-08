import AppKit
import ApplicationServices

/// Thin helpers around the Accessibility (AX) API. Requires the Accessibility permission
/// (System Settings → Privacy & Security → Accessibility).
public enum AX {
    public static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that leads to the Accessibility settings.
    public static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    public static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    public static func app(_ pid: pid_t, timeout: Float = 0.3) -> AXUIElement {
        let el = AXUIElementCreateApplication(pid)
        // A hung app must not freeze the launcher.
        AXUIElementSetMessagingTimeout(el, timeout)
        return el
    }

    public static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    @discardableResult
    public static func set(_ el: AXUIElement, _ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(el, name as CFString, value) == .success
    }

    @discardableResult
    public static func perform(_ el: AXUIElement, _ action: String) -> Bool {
        AXUIElementPerformAction(el, action as CFString) == .success
    }

    public static func windows(_ app: AXUIElement) -> [AXUIElement] {
        attr(app, kAXWindowsAttribute) ?? []
    }

    public static func children(_ el: AXUIElement) -> [AXUIElement] {
        attr(el, kAXChildrenAttribute) ?? []
    }

    public static func role(_ el: AXUIElement) -> String? { attr(el, kAXRoleAttribute) }
    public static func subrole(_ el: AXUIElement) -> String? { attr(el, kAXSubroleAttribute) }
    public static func title(_ el: AXUIElement) -> String? { attr(el, kAXTitleAttribute) }

    public static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p: AXValue = attr(el, kAXPositionAttribute), let s: AXValue = attr(el, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p, .cgPoint, &point)
        AXValueGetValue(s, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    public static func isMinimized(_ el: AXUIElement) -> Bool {
        (attr(el, kAXMinimizedAttribute) as Bool?) ?? false
    }

    /// Breadth-first search for descendants with the given role (limited depth).
    public static func find(role: String, in el: AXUIElement, maxDepth: Int = 3) -> [AXUIElement] {
        var result: [AXUIElement] = []
        var level = [el]
        for _ in 0..<maxDepth {
            var next: [AXUIElement] = []
            for e in level {
                for c in children(e) {
                    if self.role(c) == role { result.append(c) } else { next.append(c) }
                }
            }
            if !result.isEmpty { break }
            level = next
        }
        return result
    }

    /// Un-minimizes, raises and makes the window main, then activates its app.
    public static func raise(window: AXUIElement, pid: pid_t) {
        if isMinimized(window) { set(window, kAXMinimizedAttribute, kCFBooleanFalse) }
        set(window, kAXMainAttribute, kCFBooleanTrue)
        perform(window, kAXRaiseAction)
        if let app = NSRunningApplication(processIdentifier: pid) {
            AppActivation.activateAndWait(bundleID: app.bundleIdentifier ?? "")
        }
        // Activation raises the app's previous key window; raise ours again.
        perform(window, kAXRaiseAction)
    }
}

// MARK: Windows on other Spaces (incl. full-screen apps)

/// Private but long-stable API (used by window switchers like AltTab): creates an AX element from a
/// "remote token". Brute-forcing element ids finds windows the public API hides (other Spaces).
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

@_silgen_name("_AXUIElementCreateWithRemoteToken")
private func _AXUIElementCreateWithRemoteToken(_ data: CFData) -> Unmanaged<AXUIElement>?

extension AX {
    /// Window-server id of an AX window (private but long-stable API, used by most window managers).
    public static func windowNumber(_ window: AXUIElement) -> Int? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(window, &id) == .success && id != 0 ? Int(id) : nil
    }

    /// Number of real (layer 0, not tiny) windows the window server knows for a pid, on all Spaces.
    static func windowServerCount(pid: pid_t) -> Int {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return 0 }
        return list.filter { w in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: Double] else { return false }
            return (b["Width"] ?? 0) > 150 && (b["Height"] ?? 0) > 150
        }.count
    }

    /// All windows of an app including other Spaces. Uses the public list, and only if the window
    /// server knows more windows, adds those found via remote tokens (time-boxed).
    public static func allWindows(pid: pid_t, budget: TimeInterval = 0.15) -> [AXUIElement] {
        var windows = windows(app(pid))
        guard windowServerCount(pid: pid) > windows.count else { return windows }

        var token = Data(count: 20)
        withUnsafeBytes(of: pid) { token.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: Int32(0)) { token.replaceSubrange(4..<8, with: $0) }
        withUnsafeBytes(of: Int32(0x636f_636f)) { token.replaceSubrange(8..<12, with: $0) } // "coco"
        let deadline = Date().addingTimeInterval(budget)
        for id in UInt64(0)..<1000 {
            if Date() > deadline { break }
            withUnsafeBytes(of: id) { token.replaceSubrange(12..<20, with: $0) }
            guard let el = _AXUIElementCreateWithRemoteToken(token as CFData)?.takeRetainedValue() else { continue }
            AXUIElementSetMessagingTimeout(el, 0.1)
            let sub = subrole(el)
            guard sub == kAXStandardWindowSubrole as String || sub == kAXDialogSubrole as String,
                  !windows.contains(where: { CFEqual($0, el) }) else { continue }
            windows.append(el)
        }
        return windows
    }
}

extension AX {
    public static func describe(_ el: AXUIElement) -> String {
        var parts = [role(el) ?? "?"]
        if let s = subrole(el) { parts.append("(\(s))") }
        if let t = title(el), !t.isEmpty { parts.append("title=\"\(t.prefix(60))\"") }
        if let d: String = attr(el, kAXDescriptionAttribute), !d.isEmpty { parts.append("desc=\"\(d.prefix(60))\"") }
        if let i: String = attr(el, kAXIdentifierAttribute), !i.isEmpty { parts.append("id=\(i)") }
        if let v: Any = attr(el, kAXValueAttribute) as AnyObject?, let n = v as? NSNumber { parts.append("value=\(n)") }
        var actions: CFArray?
        if AXUIElementCopyActionNames(el, &actions) == .success, let a = actions as? [String], !a.isEmpty {
            parts.append("actions=\(a.filter { !$0.hasPrefix("AXScroll") }.joined(separator: ","))")
        }
        return parts.joined(separator: " ")
    }

    /// Browsers (Firefox, Chromium) only build their accessibility tree once an assistive client asks
    /// for it. This is the switch screen readers flip; harmless, but costs the app some memory.
    public static func enableFullTree(pid: pid_t) {
        let a = app(pid)
        set(a, "AXEnhancedUserInterface", kCFBooleanTrue)
        set(a, "AXManualAccessibility", kCFBooleanTrue)
    }

    /// Indented dump of an element tree (debugging), limited in depth and lines.
    public static func dump(_ el: AXUIElement, maxDepth: Int = 14, maxLines: Int = 500) -> [String] {
        var lines: [String] = []
        func walk(_ e: AXUIElement, _ depth: Int) {
            guard lines.count < maxLines else { return }
            lines.append(String(repeating: "  ", count: depth) + describe(e))
            guard depth < maxDepth else { return }
            for c in children(e) { walk(c, depth + 1) }
        }
        walk(el, 0)
        return lines
    }
}
