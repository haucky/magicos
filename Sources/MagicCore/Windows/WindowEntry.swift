import Foundation

/// The app a window belongs to. Equality is by bundle id.
public struct WindowApp: Codable, Sendable, Hashable {
    public var bundleID: String
    public var name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }

    public static let terminal = WindowApp(bundleID: "com.apple.Terminal", name: "Terminal")
    public static let finder = WindowApp(bundleID: "com.apple.finder", name: "Finder")

    public var displayName: String { name }

    public static func == (a: WindowApp, b: WindowApp) -> Bool { a.bundleID == b.bundleID }
    public func hash(into h: inout Hasher) { h.combine(bundleID) }
}

/// Stable reference to a concrete window/tab, enough to focus it again.
public enum WindowRef: Hashable, Codable, Sendable {
    /// Terminal.app: AppleScript window id + 1-based tab index; tty identifies the tab across reorders.
    case terminalTab(windowID: Int, tabIndex: Int, tty: String)
    /// Finder: AppleScript window id; tabIndex nil = window without tab bar (or tabs unknown).
    case finderTab(windowID: Int, tabIndex: Int?, name: String)
    /// Any other app's window via Accessibility: pid + position in the app's window list + title.
    case axWindow(pid: Int32, index: Int, title: String)

    /// Compact string id usable on the CLI, e.g. `t:1234:2`, `f:5678:1`, `w:812:0`.
    public var id: String {
        switch self {
        case let .terminalTab(w, t, _): return "t:\(w):\(t)"
        case let .finderTab(w, t, _): return t.map { "f:\(w):\($0)" } ?? "f:\(w)"
        case let .axWindow(pid, i, _): return "w:\(pid):\(i)"
        }
    }
}

/// A searchable text field with a ranking weight.
public struct SearchField: Codable, Hashable, Sendable {
    public var name: String
    public var value: String
    public var weight: Double

    public init(_ name: String, _ value: String, weight: Double) {
        self.name = name
        self.value = value
        self.weight = weight
    }
}

/// Unified model for anything the window switcher can show.
public struct WindowEntry: Codable, Hashable, Identifiable, Sendable {
    public var app: WindowApp
    public var ref: WindowRef
    public var title: String
    public var subtitle: String
    public var fields: [SearchField]
    /// Last time the user focused this window/tab (from the focus tracker), if known.
    public var lastUsed: Date?
    /// Front-to-back position at enumeration time (0 = frontmost). Fallback recency signal.
    public var zOrder: Int
    public var isMinimized: Bool
    /// Folder of a Terminal tab (working directory) or Finder window, if known.
    public var path: String?
    /// Window-server id of the window (for screenshots and the on-screen highlight), if known.
    public var windowNumber: Int?
    /// A tab that isn't the visible one in its window (the window's picture shows another tab).
    public var isBackgroundTab = false

    public var id: String { ref.id }

    public init(app: WindowApp, ref: WindowRef, title: String, subtitle: String,
                fields: [SearchField], lastUsed: Date? = nil, zOrder: Int = 0, isMinimized: Bool = false,
                path: String? = nil) {
        self.app = app
        self.ref = ref
        self.title = title
        self.subtitle = subtitle
        self.fields = fields
        self.lastUsed = lastUsed
        self.zOrder = zOrder
        self.isMinimized = isMinimized
        self.path = path
    }
}

/// Something that can enumerate and focus windows (of one app, or of many).
public protocol WindowSource {
    var name: String { get }
    func entries() throws -> [WindowEntry]
    func handles(_ ref: WindowRef) -> Bool
    func focus(_ ref: WindowRef) throws
}
