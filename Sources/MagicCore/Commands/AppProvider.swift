import AppKit

/// Installed applications as launcher items (the "Spotlight" part): Enter launches/activates the app.
public final class AppProvider: LauncherProvider {
    public let name = "Programme"
    public static let directories = ["/Applications", "/System/Applications",
                                     "/System/Library/CoreServices/Applications",
                                     NSHomeDirectory() + "/Applications"]

    /// Single apps outside the scanned folders (CoreServices holds dozens of helper apps we don't want).
    public static let extraApps = ["/System/Library/CoreServices/Finder.app"]

    public struct AppInfo: Sendable {
        public var name: String
        public var url: URL
        public var bundleID: String?
    }

    public private(set) var apps: [AppInfo] = []
    private var lastScan = Date.distantPast

    public enum Weight {
        public static let name = 2.5
        public static let fileName = 2.0
    }

    public init() {}

    private let queue = DispatchQueue(label: "magicos.app-scan", qos: .utility)
    private var scanning = false

    /// Synchronous scan (CLI).
    public func refresh() {
        guard Date().timeIntervalSince(lastScan) > 60 else { return }
        lastScan = Date()
        apps = Self.scan()
    }

    /// Rescans at most once per minute, off the main thread. Must be called from main.
    public func refreshInBackground(_ done: @escaping () -> Void) {
        guard !scanning, Date().timeIntervalSince(lastScan) > 60 else { return done() }
        scanning = true
        queue.async { [self] in
            let found = Self.scan()
            DispatchQueue.main.async { [self] in
                apps = found
                lastScan = Date()
                scanning = false
                done()
            }
        }
    }

    /// Scans the app folders including subfolders (e.g. "~/Applications/Chrome Apps" for PWAs,
    /// "Setapp", vendor folders) — but never inside an .app bundle.
    static func scan(maxDepth: Int = 3) -> [AppInfo] {
        var seen = Set<String>()
        var found: [AppInfo] = []
        let fm = FileManager.default

        func visit(_ dir: URL, depth: Int) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
            for n in names where !n.hasPrefix(".") {
                let url = dir.appendingPathComponent(n)
                if n.hasSuffix(".app") {
                    let bundle = Bundle(url: url)
                    let id = bundle?.bundleIdentifier ?? url.path
                    guard seen.insert(id).inserted else { continue }
                    let display = fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                    found.append(AppInfo(name: display, url: url, bundleID: bundle?.bundleIdentifier))
                } else if depth < maxDepth {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                        visit(url, depth: depth + 1)
                    }
                }
            }
        }
        for dir in Self.directories { visit(URL(fileURLWithPath: dir), depth: 1) }
        for path in extraApps where fm.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            let bundle = Bundle(url: url)
            guard seen.insert(bundle?.bundleIdentifier ?? path).inserted else { continue }
            found.append(AppInfo(name: fm.displayName(atPath: path).replacingOccurrences(of: ".app", with: ""),
                                 url: url, bundleID: bundle?.bundleIdentifier))
        }
        return found
    }

    public func items(for query: String) -> [LauncherItem] {
        let q = WindowQuery.parse(query)
        // Apps only for free-text queries (not for "t …"/"f …" or the empty launcher).
        guard q.app == nil, !q.words.isEmpty else { return [] }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return apps.compactMap { app in
            var fields = [SearchField("app name", app.name, weight: Weight.name)]
            let fileName = app.url.deletingPathExtension().lastPathComponent
            if fileName != app.name { fields.append(.init("file name", fileName, weight: Weight.fileName)) }
            guard let (score, reasons) = Ranker().score(fields: fields, words: q.words) else { return nil }
            let isRunning = app.bundleID.map(running.contains) ?? false
            return LauncherItem(id: "app:\(app.url.path)", title: app.name,
                                subtitle: isRunning ? "Programm · läuft" : "Programm",
                                badge: "A", iconPath: app.url.path, score: score, reasons: reasons,
                                preview: { PreviewBuilder.app(name: app.name, url: app.url, bundleID: app.bundleID) }) {
                NSWorkspace.shared.openApplication(at: app.url, configuration: .init())
            }
        }
    }
}
