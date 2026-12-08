import AppKit

/// Content of the launcher's preview column for the highlighted row.
public struct Preview: @unchecked Sendable {
    public struct Fact: Sendable, Hashable {
        public var label: String
        public var value: String
        public init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    public struct Section: Sendable, Hashable {
        public var title: String
        public var lines: [String]
        /// Terminal output, file contents: monospaced font.
        public var monospaced: Bool
        public init(_ title: String, _ lines: [String], monospaced: Bool = false) {
            self.title = title
            self.lines = lines
            self.monospaced = monospaced
        }
    }

    public var title: String
    public var facts: [Fact]
    public var sections: [Section]
    /// Picture of the window (needs the Screen Recording permission).
    public var image: CGImage?
    public var imageCaption: String?

    public init(title: String, facts: [Fact] = [], sections: [Section] = [], image: CGImage? = nil,
                imageCaption: String? = nil) {
        self.title = title
        self.facts = facts
        self.sections = sections
        self.image = image
        self.imageCaption = imageCaption
    }

    /// Plain-text rendering (CLI).
    public var text: String {
        var out = [title, String(repeating: "─", count: min(title.count, 60))]
        if let image { out.append("[Bild \(image.width)×\(image.height)\(imageCaption.map { " – " + $0 } ?? "")]") }
        let width = facts.map(\.label.count).max() ?? 0
        for f in facts { out.append(f.label.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + f.value) }
        for s in sections {
            out.append("")
            out.append("[\(s.title)]")
            out += s.lines
        }
        return out.joined(separator: "\n")
    }
}

/// Builds previews. Everything here may block briefly (AppleScript, disk) — call off the main thread.
public enum PreviewBuilder {
    public static var maxTerminalLines = 28
    public static var maxFolderItems = 40
    public static var maxFileLines = 30

    public static func relative(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, now.timeIntervalSince(date))
        if s < 60 { return "gerade eben" }
        if s < 3600 { return "vor \(Int(s / 60)) Min." }
        if s < 86400 { return "vor \(Int(s / 3600)) Std." }
        return "vor \(Int(s / 86400)) Tagen"
    }

    static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    // MARK: Windows

    public static func window(_ e: WindowEntry, history: ShellHistory? = ShellHistory()) -> Preview {
        var facts = [Preview.Fact("App", e.app.name)]
        if let path = e.path { facts.append(.init("Ordner", CwdResolver.abbreviate(path))) }
        if let branch = e.fields.first(where: { $0.name == "git branch" })?.value { facts.append(.init("Git-Branch", branch)) }
        if let running = e.fields.first(where: { $0.name == "running command" })?.value { facts.append(.init("Läuft gerade", running)) }
        facts.append(.init("Zuletzt benutzt", e.lastUsed.map { relative($0) } ?? "–"))
        if e.isMinimized { facts.append(.init("Status", "minimiert")) }

        // Picture + where the window is: recognising a window by its look and place is faster than reading.
        var image: CGImage?
        var caption: String?
        if let number = e.windowNumber {
            let info = WindowServer.info(number: number)
            let place = e.isMinimized ? "minimiert im Dock"
                : (info?.isOnScreen == true ? "auf diesem Schreibtisch" : "anderer Schreibtisch / Vollbild")
            facts.append(.init("Liegt", place))
            if let picture = WindowServer.picture(number: number) {
                image = picture.image
                var notes: [String] = []
                if !picture.isLive { notes.append("Bild von \(relative(picture.date))") }
                if e.isBackgroundTab { notes.append("Fenster zeigt gerade einen anderen Tab") }
                caption = notes.isEmpty ? nil : notes.joined(separator: " · ")
            }
        }
        if image == nil, !WindowServer.canCapture {
            facts.append(.init("Bild", "fehlt Berechtigung „Bildschirmaufnahme“ (magicos-Menü)"))
        }

        var sections: [Preview.Section] = []
        switch e.ref {
        case let .terminalTab(windowID, tabIndex, tty):
            facts.append(.init("Tab", tty.replacingOccurrences(of: "/dev/", with: "")))
            // Text only when the picture doesn't show this tab.
            if image == nil || e.isBackgroundTab,
               let lines = terminalContents(windowID: windowID, tabIndex: tabIndex), !lines.isEmpty {
                sections.append(.init("Terminal-Inhalt", lines, monospaced: true))
            }
            if let history {
                let pids = CwdResolver.resolve(ttys: [tty])[tty]?.allShellPIDs ?? []
                let cmds = history.commands(tty: tty, pids: pids, limit: 12)
                if !cmds.isEmpty {
                    sections.append(.init("Letzte Befehle", cmds.map { c in
                        let state = c.isRunning ? "▶" : (c.exit == 0 ? "✓" : "✗")
                        return "\(timeFormat.string(from: c.started))  \(state)  \(c.cmd)"
                    }, monospaced: true))
                }
            }
        case .finderTab:
            if let path = e.path, image == nil || e.isBackgroundTab { sections.append(folder(path)) }
        case .axWindow:
            if e.title.count > 40 { facts.insert(.init("Fenster", e.title), at: 1) }
        }
        return Preview(title: e.title, facts: facts, sections: sections, image: image, imageCaption: caption)
    }

    /// Visible text of a Terminal tab, trailing empty lines removed, last `maxTerminalLines` lines.
    static func terminalContents(windowID: Int, tabIndex: Int) -> [String]? {
        guard let text = try? AppleScript.run(
            "tell application \"Terminal\" to get contents of tab \(tabIndex) of window id \(windowID)") else { return nil }
        var lines = text.components(separatedBy: "\n").map { line -> String in
            var l = line
            while l.last?.isWhitespace == true { l.removeLast() }
            return l
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return Array(lines.suffix(maxTerminalLines))
    }

    static func folder(_ path: String) -> Preview.Section {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: path) else {
            return .init("Inhalt", ["(nicht lesbar)"])
        }
        let visible = names.filter { !$0.hasPrefix(".") }
        let entries = visible.map { name -> (String, Bool) in
            var isDir: ObjCBool = false
            fm.fileExists(atPath: (path as NSString).appendingPathComponent(name), isDirectory: &isDir)
            return (name, isDir.boolValue && !name.hasSuffix(".app"))
        }.sorted { a, b in
            a.1 != b.1 ? a.1 : a.0.localizedStandardCompare(b.0) == .orderedAscending
        }
        var lines = entries.prefix(maxFolderItems).map { ($0.1 ? "▸ " : "   ") + $0.0 }
        if entries.count > maxFolderItems { lines.append("   … und \(entries.count - maxFolderItems) weitere") }
        return .init("Inhalt (\(entries.count) Objekte)", lines.isEmpty ? ["(leer)"] : lines)
    }

    // MARK: Apps & files

    public static func app(name: String, url: URL, bundleID: String?) -> Preview {
        var facts = [Preview.Fact("Typ", "Programm")]
        let bundle = Bundle(url: url)
        if let v = bundle?.infoDictionary?["CFBundleShortVersionString"] as? String { facts.append(.init("Version", v)) }
        facts.append(.init("Ort", CwdResolver.abbreviate(url.deletingLastPathComponent().path)))
        let running = bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
        facts.append(.init("Status", running != nil ? "läuft – ↩ holt es nach vorne" : "↩ startet es"))
        return Preview(title: name, facts: facts)
    }

    public static func file(_ url: URL) -> Preview {
        let fm = FileManager.default
        let attrs = (try? fm.attributesOfItem(atPath: url.path)) ?? [:]
        var isDir: ObjCBool = false
        fm.fileExists(atPath: url.path, isDirectory: &isDir)
        var facts = [Preview.Fact("Ort", CwdResolver.abbreviate(url.deletingLastPathComponent().path))]
        if let modified = attrs[.modificationDate] as? Date { facts.append(.init("Geändert", relative(modified))) }
        if isDir.boolValue {
            return Preview(title: url.lastPathComponent, facts: [.init("Typ", "Ordner")] + facts, sections: [folder(url.path)])
        }
        if let size = attrs[.size] as? Int64 {
            facts.append(.init("Größe", ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))
        }
        var sections: [Preview.Section] = []
        // Small text files: show the beginning.
        if let size = attrs[.size] as? Int64, size < 512_000,
           let data = fm.contents(atPath: url.path), !data.prefix(4096).contains(0),
           let text = String(data: data, encoding: .utf8) {
            let lines = text.components(separatedBy: .newlines).prefix(maxFileLines).map { String($0.prefix(200)) }
            sections.append(.init("Anfang der Datei", Array(lines), monospaced: true))
        }
        return Preview(title: url.lastPathComponent, facts: facts, sections: sections)
    }
}
