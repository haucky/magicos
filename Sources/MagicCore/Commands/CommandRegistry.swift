import Foundation

/// What the user was doing when the launcher opened (the launcher panel doesn't take focus away,
/// so this is the app that was in front).
public struct LauncherContext: Sendable {
    public var bundleID: String
    public var appName: String
    public var pid: pid_t

    public init(bundleID: String, appName: String, pid: pid_t) {
        self.bundleID = bundleID
        self.appName = appName
        self.pid = pid
    }
}

/// A launcher-invocable command.
public struct Command: Identifiable, @unchecked Sendable {
    public var id: String
    public var title: String
    public var keywords: [String]
    /// Optional own global hotkey name (registered by the app layer).
    public var hotkeyName: String?
    /// Context command: only offered while one of these apps was in front (nil = always).
    public var appliesTo: Set<String>?
    public var action: (LauncherContext?) throws -> Void

    public init(id: String, title: String, keywords: [String] = [], hotkeyName: String? = nil,
                action: @escaping () throws -> Void) {
        self.id = id
        self.title = title
        self.keywords = keywords
        self.hotkeyName = hotkeyName
        self.action = { _ in try action() }
    }

    /// A command for the app that was in front when the launcher opened.
    public init(id: String, title: String, keywords: [String] = [], appliesTo: Set<String>,
                action: @escaping (LauncherContext) throws -> Void) {
        self.id = id
        self.title = title
        self.keywords = keywords
        self.appliesTo = appliesTo
        self.action = { ctx in
            guard let ctx else { throw MagicError.notFound("Kontext (vordere App)") }
            try action(ctx)
        }
    }
}

/// One row in the launcher, whether from a static command or a dynamic provider.
public struct LauncherItem: Identifiable, @unchecked Sendable {
    public var id: String
    public var title: String
    public var subtitle: String
    /// Fallback text icon.
    public var badge: String
    /// Icon of this app (by bundle id) or of this file/app path, if any.
    public var iconBundleID: String?
    public var iconPath: String?
    public var score: Double
    public var reasons: [String]
    /// Builds the detail view for the preview column. Called lazily on a background queue
    /// (may run AppleScript or read files), only for the highlighted row.
    public var preview: (() -> Preview?)?
    /// Window-server id of the window this row stands for (on-screen highlight), if any.
    public var windowNumber: Int?
    public var action: () throws -> Void

    public init(id: String, title: String, subtitle: String, badge: String, iconBundleID: String? = nil,
                iconPath: String? = nil, score: Double, reasons: [String], preview: (() -> Preview?)? = nil,
                action: @escaping () throws -> Void) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.iconBundleID = iconBundleID
        self.iconPath = iconPath
        self.score = score
        self.reasons = reasons
        self.preview = preview
        self.action = action
    }
}

/// Produces dynamic launcher items for a query (e.g. open windows).
public protocol LauncherProvider: AnyObject {
    var name: String { get }
    /// Called when the launcher opens; may do expensive work (AppleScript etc.).
    func refresh()
    func items(for query: String) -> [LauncherItem]
    /// Refreshes without blocking the caller; `done` runs on the main thread.
    func refreshInBackground(_ done: @escaping () -> Void)
}

public extension LauncherProvider {
    /// Default: cheap providers just refresh synchronously.
    func refreshInBackground(_ done: @escaping () -> Void) {
        refresh()
        done()
    }
}

public final class CommandRegistry {
    public private(set) var commands: [Command] = []
    public private(set) var providers: [LauncherProvider] = []
    /// Set by the launcher when it opens.
    public var context: LauncherContext?
    /// Context commands match the current situation: rank them above general results.
    public var contextBoost = 1.5

    public init() {}

    public func register(_ command: Command) {
        commands.removeAll { $0.id == command.id }
        commands.append(command)
    }

    public func register(_ provider: LauncherProvider) {
        providers.append(provider)
    }

    public func command(id: String) -> Command? { commands.first { $0.id == id } }

    public func refreshProviders() { providers.forEach { $0.refresh() } }

    /// Refreshes all providers in the background; `onUpdate` runs on main after each one finishes.
    public func refreshProvidersInBackground(_ onUpdate: @escaping () -> Void) {
        providers.forEach { $0.refreshInBackground(onUpdate) }
    }

    /// Commands are matched like windows (title ×2, keywords ×1); results from all sources merged by score.
    public func items(for query: String) -> [LauncherItem] {
        let words = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var items: [LauncherItem] = []
        // Commands only without app prefix ("t …"/"f …" mean: windows of that app only).
        if !words.isEmpty, WindowQuery.parse(query).app == nil {
            let ctx = context
            for c in commands {
                if let apps = c.appliesTo, !apps.contains(ctx?.bundleID ?? "") { continue }
                let fields = [SearchField("title", c.title, weight: 2)]
                    + c.keywords.map { SearchField("keyword", $0, weight: 1) }
                guard var (score, reasons) = Ranker().score(fields: fields, words: words) else { continue }
                var subtitle = "Befehl"
                var icon: String?
                if c.appliesTo != nil, let ctx {
                    score += contextBoost
                    reasons.append(String(format: "Kontext %@ = %.2f", ctx.appName, contextBoost))
                    subtitle = "Befehl für \(ctx.appName)"
                    icon = ctx.bundleID
                }
                let action = c.action
                let title = c.title
                let preview = { () -> Preview? in
                    var facts = [Preview.Fact("Typ", "Befehl")]
                    if c.appliesTo != nil, let ctx { facts.append(.init("Gilt für", ctx.appName)) }
                    if !c.keywords.isEmpty { facts.append(.init("Stichwörter", c.keywords.joined(separator: ", "))) }
                    return Preview(title: title, facts: facts)
                }
                items.append(LauncherItem(id: "cmd:\(c.id)", title: c.title, subtitle: subtitle,
                                          badge: "⌘", iconBundleID: icon, score: score, reasons: reasons,
                                          preview: preview, action: { try action(ctx) }))
            }
        }
        for p in providers { items += p.items(for: query) }
        return items.sorted { $0.score > $1.score }
    }
}
