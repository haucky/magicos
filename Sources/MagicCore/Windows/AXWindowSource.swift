import AppKit

/// Windows of all other regular apps (Chrome, VS Code, Mail, …) via Accessibility.
/// Apps with a dedicated source (Terminal, Finder) and magicos itself are skipped.
/// Windows on other Spaces / in full screen are found via `AX.allWindows`.
public struct AXWindowSource: WindowSource {
    public let name = "Apps"
    public var excludedBundleIDs: Set<String>

    public enum Weight {
        public static let title = 2.5
        public static let appName = 2.0
    }

    public init(excluding: Set<String> = [WindowApp.terminal.bundleID, WindowApp.finder.bundleID]) {
        var ex = excluding
        if let own = Bundle.main.bundleIdentifier { ex.insert(own) }
        excludedBundleIDs = ex
    }

    public func handles(_ ref: WindowRef) -> Bool {
        if case .axWindow = ref { return true }
        return false
    }

    static func isStandardWindow(_ w: AXUIElement) -> Bool {
        // Skip panels, popovers, palettes etc.
        let sub = AX.subrole(w)
        return sub == nil || sub == kAXStandardWindowSubrole as String || sub == kAXDialogSubrole as String
    }

    public func entries() throws -> [WindowEntry] {
        // Without the permission there are simply no other-app windows; the app offers a command to grant it.
        guard AX.isTrusted else { return [] }
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !excludedBundleIDs.contains($0.bundleIdentifier ?? "")
        }
        // Approximate front-to-back: frontmost app first, then by launch order.
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let ordered = apps.sorted { ($0.processIdentifier == front ? 0 : 1) < ($1.processIdentifier == front ? 0 : 1) }

        var result: [WindowEntry] = []
        for (appIndex, app) in ordered.enumerated() {
            let appName = app.localizedName ?? app.bundleIdentifier ?? "?"
            let wa = WindowApp(bundleID: app.bundleIdentifier ?? appName, name: appName)
            let windows = AX.allWindows(pid: app.processIdentifier)
            for (i, w) in windows.enumerated() where Self.isStandardWindow(w) {
                let title = AX.title(w) ?? ""
                let minimized = AX.isMinimized(w)
                var fields = [SearchField("app", appName, weight: Weight.appName)]
                let number = AX.windowNumber(w)
                if !title.isEmpty { fields.append(.init("title", title, weight: Weight.title)) }
                result.append(WindowEntry(
                    app: wa, ref: .axWindow(pid: app.processIdentifier, index: i, title: title),
                    title: title.isEmpty ? appName : title,
                    subtitle: appName + (minimized ? " · minimiert" : "") + (app.isHidden ? " · ausgeblendet" : ""),
                    fields: fields, zOrder: appIndex * 10 + i, isMinimized: minimized))
                result[result.count - 1].windowNumber = number
            }
        }
        return result
    }

    public func focus(_ ref: WindowRef) throws {
        guard case let .axWindow(pid, index, title) = ref else { return }
        guard let app = NSRunningApplication(processIdentifier: pid) else { throw MagicError.notRunning("App \(pid)") }
        if app.isHidden { app.unhide() }
        let all = AX.allWindows(pid: pid)
        let windows = all.filter(Self.isStandardWindow)
        // By title first (window order changes with every focus), index as fallback.
        guard let w = windows.first(where: { AX.title($0) == title }) ?? (all.indices.contains(index) ? all[index] : nil) else {
            throw MagicError.notFound("Fenster \"\(title)\"")
        }
        AX.raise(window: w, pid: pid)
    }
}
