import Foundation

/// Terminal.app windows and tabs via AppleScript.
public struct TerminalSource: WindowSource {
    public let name = "Terminal"
    public let app = WindowApp.terminal
    /// Also read each tab's scrollback (slow on big buffers) as a weak search field.
    public var includeScrollback = false
    /// How many trailing characters of scrollback to index.
    public var scrollbackLimit = 4000

    /// Field weights. Tweak here to tune ranking.
    public enum Weight {
        public static let customTitle = 3.0
        public static let cwdName = 2.5
        public static let cwd = 2.0
        public static let process = 1.5
        public static let windowTitle = 1.0
        public static let tty = 0.5
        public static let scrollback = 0.2
        // Same as for other apps (AXWindowSource): typing the app name lists its windows.
        public static let appName = 2.0
        public static let runningCommand = 2.5
        public static let gitBranch = 1.5
        public static let command = 1.2
    }

    /// Commands logged by the zsh hook (nil = don't use).
    public var history: ShellHistory?

    public init(includeScrollback: Bool = false, history: ShellHistory? = ShellHistory()) {
        self.includeScrollback = includeScrollback
        self.history = history
    }

    struct RawTab {
        var windowID: Int
        var windowName: String
        var miniaturized: Bool
        var zOrder: Int
        var tabIndex: Int
        var tty: String
        var customTitle: String
        var processes: [String]
        var busy: Bool
        var selected: Bool
        var history: String
    }

    /// Reads everything with a few bulk queries ("… of every tab of every window"): one Apple event
    /// per property instead of one per tab and property — ~10× faster with several windows.
    func script() -> String {
        let historyBlock = includeScrollback
            ? """
              try
                set h to history of tab ti of window wi of application "Terminal"
                set n to count of characters of h
                if n > \(scrollbackLimit) then set h to text (n - \(scrollbackLimit) + 1) thru n of h
              end try
              """
            : ""
        return """
        set RS to character id 30
        set US to character id 31
        tell application "Terminal"
          set wids to id of every window
          set wnames to name of every window
          set wminis to miniaturized of every window
          set ttys to tty of every tab of every window
          set cts to custom title of every tab of every window
          set tdcs to title displays custom title of every tab of every window
          set procs to processes of every tab of every window
          set busys to busy of every tab of every window
          set sels to selected of every tab of every window
          -- The profile's default title (usually "Terminal") is noise, not a user-set title.
          set defTitle to custom title of default settings
        end tell
        set out to ""
        set AppleScript's text item delimiters to ","
        repeat with wi from 1 to count of wids
          set wt to item wi of ttys
          repeat with ti from 1 to count of wt
            set ct to item ti of item wi of cts
            if not (item ti of item wi of tdcs) or ct is defTitle then set ct to ""
            set ptxt to (item ti of item wi of procs) as text
            set h to ""
            \(historyBlock)
            set out to out & (item wi of wids) & US & (item wi of wnames) & US & (item wi of wminis) & US & (wi - 1) & US & ti & US & (item ti of wt) & US & ct & US & ptxt & US & (item ti of item wi of busys) & US & (item ti of item wi of sels) & US & h & RS
          end repeat
        end repeat
        set AppleScript's text item delimiters to ""
        return out
        """
    }

    func rawTabs() throws -> [RawTab] {
        guard AppleScript.isRunning(app.bundleID) else { return [] }
        return AppleScript.table(try AppleScript.run(script())).compactMap { c in
            guard c.count >= 11, let wid = Int(c[0]), let z = Int(c[3]), let ti = Int(c[4]) else { return nil }
            return RawTab(windowID: wid, windowName: c[1], miniaturized: c[2] == "true", zOrder: z,
                          tabIndex: ti, tty: c[5], customTitle: c[6],
                          processes: c[7].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) },
                          busy: c[8] == "true", selected: c[9] == "true",
                          history: c[10...].joined(separator: String(AppleScript.US)))
        }
    }

    public func entries() throws -> [WindowEntry] {
        let tabs = try rawTabs()
        let cwds = CwdResolver.resolve(ttys: tabs.map(\.tty))
        let hookShells = history?.shells() ?? [:]
        return tabs.map { tab in
            let info = cwds[tab.tty]
            let pids = info?.allShellPIDs ?? []
            // The hook's state is exact (updated at every prompt) but only valid for a live shell of this tab.
            let hook = hookShells[tab.tty].flatMap { pids.contains($0.pid) ? $0 : nil }
            let cwd = hook?.cwd ?? info?.cwd  // lsof as fallback (tabs started before the hook was installed)
            let commands = history?.commands(tty: tab.tty, pids: pids) ?? []
            let running = commands.first { $0.isRunning && $0.started > Date().addingTimeInterval(-7 * 86400) }
            let branch = hook?.branch ?? ""
            // Shells and login are noise; the interesting process is the foreground one when busy.
            let interesting = tab.processes.filter {
                !CwdResolver.shells.contains($0) && $0 != "login"
            }

            var fields: [SearchField] = []
            if !tab.customTitle.isEmpty { fields.append(.init("custom title", tab.customTitle, weight: Weight.customTitle)) }
            if let cwd {
                fields.append(.init("dir name", (cwd as NSString).lastPathComponent, weight: Weight.cwdName))
                fields.append(.init("path", CwdResolver.abbreviate(cwd), weight: Weight.cwd))
            }
            for p in interesting { fields.append(.init("process", p, weight: Weight.process)) }
            if tab.busy, let running { fields.append(.init("running command", running.cmd, weight: Weight.runningCommand)) }
            if !branch.isEmpty { fields.append(.init("git branch", branch, weight: Weight.gitBranch)) }
            var seenCommands = Set<String>()
            for c in commands where seenCommands.insert(c.cmd).inserted && seenCommands.count <= 20 {
                fields.append(.init("command", c.cmd, weight: Weight.command))
            }
            fields.append(.init("window title", tab.windowName, weight: Weight.windowTitle))
            fields.append(.init("tty", tab.tty, weight: Weight.tty))
            fields.append(.init("app", "Terminal", weight: Weight.appName))
            if !tab.history.isEmpty { fields.append(.init("scrollback", tab.history, weight: Weight.scrollback)) }

            let title: String
            if !tab.customTitle.isEmpty { title = tab.customTitle }
            else if let cwd { title = (CwdResolver.abbreviate(cwd) as NSString).lastPathComponent }
            else { title = tab.windowName }

            var sub: [String] = []
            if let cwd { sub.append(CwdResolver.abbreviate(cwd)) }
            if !branch.isEmpty { sub.append("⎇ \(branch)") }
            if tab.busy, let running { sub.append("▶ \(running.cmd.prefix(40))") }
            else if tab.busy, let p = interesting.first { sub.append("▶ \(p)") }
            sub.append(tab.tty.replacingOccurrences(of: "/dev/", with: ""))

            // Background tabs of a window are "behind" its selected tab.
            let z = tab.zOrder * 10 + (tab.selected ? 0 : tab.tabIndex)
            var entry = WindowEntry(app: .terminal,
                                    ref: .terminalTab(windowID: tab.windowID, tabIndex: tab.tabIndex, tty: tab.tty),
                                    title: title, subtitle: sub.joined(separator: " · "),
                                    fields: fields, zOrder: z, isMinimized: tab.miniaturized, path: cwd)
            // Terminal's AppleScript window id is the window-server id.
            entry.windowNumber = tab.windowID
            entry.isBackgroundTab = !tab.selected
            return entry
        }
    }

    public func handles(_ ref: WindowRef) -> Bool {
        if case .terminalTab = ref { return true }
        return false
    }

    /// The selected tab of Terminal's front window: (window id, tty, window title).
    public static func frontTab() -> (windowID: Int, tty: String, title: String)? {
        guard AppleScript.isRunning(WindowApp.terminal.bundleID),
              let out = try? AppleScript.run("""
              tell application "Terminal"
                if (count of windows) is 0 then return ""
                set w to front window
                return ((id of w) as text) & (character id 31) & (tty of selected tab of w) & (character id 31) & (name of w)
              end tell
              """) else { return nil }
        let c = out.split(separator: AppleScript.US, omittingEmptySubsequences: false).map(String.init)
        guard c.count == 3, let id = Int(c[0]) else { return nil }
        return (id, c[1], c[2])
    }

    public func focus(_ ref: WindowRef) throws {
        guard case let .terminalTab(windowID, tabIndex, tty) = ref else { return }
        _ = (windowID, tabIndex)
        // 1. Locate the tab by tty (stable even if tabs were reordered or moved to another window),
        //    select it, un-minimize and raise the window within Terminal.
        let found = try AppleScript.run("""
        tell application "Terminal"
          set targetWindow to missing value
          repeat with w in windows
            repeat with t in tabs of w
              if tty of t is \(AppleScript.quote(tty)) then
                set targetWindow to contents of w
                set targetTab to contents of t
                exit repeat
              end if
            end repeat
            if targetWindow is not missing value then exit repeat
          end repeat
          if targetWindow is missing value then return ""
          if miniaturized of targetWindow then set miniaturized of targetWindow to false
          set selected tab of targetWindow to targetTab
          set index of targetWindow to 1
          return id of targetWindow
        end tell
        """)
        guard let wid = Int(found) else { throw MagicError.notFound("Terminal-Tab \(tty)") }

        // 2. Activate Terminal. Activation is asynchronous and raises Terminal's previous key window,
        //    so wait until it is frontmost and raise our window again afterwards.
        AppActivation.activateAndWait(bundleID: app.bundleID)
        try AppleScript.run("tell application \"Terminal\" to set index of window id \(wid) to 1")
    }
}
