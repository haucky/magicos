import Foundation
import MagicCore

let usage = """
magicos – CLI für die Kernlogik

  magicos windows list [--json] [--scrollback]
  magicos windows search "<query>" [--limit N] [--focus] [--scrollback]
      Präfix "t " = nur Terminal, "f " = nur Finder
  magicos windows focus <id>          z.B. t:12345:2 (IDs aus "list")
  magicos launcher "<query>"          komplette Launcher-Suche (Fenster + Programme + Befehle)
  magicos preview "<query>" [--limit N]  Vorschau des ersten (bzw. N-ten) Treffers
  magicos terminal last               zum zuletzt benutzten Terminal-Tab springen
  magicos shell recent [<filter>]     zuletzt geloggte Shell-Befehle (zsh-Hook)
  magicos focus history [--limit N]   Fokus-Verlauf (geschrieben von der App)
  magicos focus track                 Fokus-Tracker im Vordergrund laufen lassen (Ctrl-C beendet)
  magicos ax                          Status der Bedienungshilfen-Berechtigung
  magicos app search "<query>"        Suche in der laufenden App ausführen (Ausgabe aus deren Log)
  magicos app focus "<query>"         dito, und den besten Treffer in der App fokussieren

Hinweis: Die CLI läuft mit den Berechtigungen deines Terminals, nicht mit denen der App.
"""

var args = Array(CommandLine.arguments.dropFirst())

func flag(_ name: String) -> Bool {
    if let i = args.firstIndex(of: name) { args.remove(at: i); return true }
    return false
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

func pad(_ s: String, _ n: Int) -> String {
    s.count >= n ? String(s.prefix(n - 1)) + "…" : s + String(repeating: " ", count: n - s.count)
}

let json = flag("--json")
let timing = flag("--timing")
let doFocus = flag("--focus")
let limit = option("--limit").flatMap(Int.init) ?? 10
let store = FocusStore()
let service = WindowService.standard(store: store, includeScrollback: flag("--scrollback"))

func loadEntries() -> [WindowEntry] {
    let (entries, errors) = service.entries()
    for e in errors { FileHandle.standardError.write("⚠︎ \(e)\n".data(using: .utf8)!) }
    if timing { FileHandle.standardError.write("⏱ \(service.lastTimings.joined(separator: ", "))\n".data(using: .utf8)!) }
    return entries
}

switch (args.first, args.dropFirst().first) {
case ("windows", "list"):
    let entries = loadEntries().sorted { $0.zOrder < $1.zOrder }
    if json {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        print(String(decoding: try enc.encode(entries), as: UTF8.self))
    } else {
        for e in entries {
            print("\(pad(e.id, 14)) \(pad(e.app.name, 10)) \(pad(e.title, 32)) \(e.subtitle)\(e.isMinimized ? "  [min]" : "")")
        }
        if entries.isEmpty { print("(keine Fenster)") }
    }

case ("windows", "search"):
    guard args.count >= 3 else { fail(usage) }
    let query = args[2...].joined(separator: " ")
    let parsed = WindowQuery.parse(query)
    let results = service.search(query, in: loadEntries())
    print("Query: words=\(parsed.words) app=\(parsed.app?.displayName ?? "alle")  →  \(results.count) Treffer\n")
    for (i, r) in results.prefix(limit).enumerated() {
        print(String(format: "%2d. %6.2f  ", i + 1, r.score) + "\(pad(r.entry.title, 28)) \(r.entry.subtitle)  [\(r.entry.id)]")
        for reason in r.reasons { print("              · \(reason)") }
    }
    if doFocus, let top = results.first {
        do { try service.focus(top.entry) } catch { fail("Fokus fehlgeschlagen: \(error)") }
    }

case ("windows", "focus"):
    guard args.count >= 3 else { fail(usage) }
    let id = args[2]
    guard let entry = loadEntries().first(where: { $0.id == id }) else { fail("Kein Fenster mit ID \(id)") }
    do { try service.focus(entry) } catch { fail("Fokus fehlgeschlagen: \(error)") }

case ("launcher", _), ("preview", _):
    let showPreview = args[0] == "preview"
    let query = args.dropFirst().joined(separator: " ")
    let registry = CommandRegistry()
    registry.register(WindowProvider(service: service))
    registry.register(AppProvider())
    let files = FileProvider()
    registry.register(files)
    registry.register(ClaudeProvider())
    registry.refreshProviders()
    // Spotlight answers asynchronously: start the query, wait for its results on the run loop.
    var filesDone = false
    files.onUpdate = { filesDone = true }
    _ = registry.items(for: query)
    let deadline = Date().addingTimeInterval(3)
    while !filesDone && Date() < deadline && !files.searchedFor.isEmpty {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    let results = registry.items(for: query)
    if showPreview {
        // Preview of the n-th hit (--limit N selects it, default: first).
        let index = min(max(limit == 10 ? 0 : limit - 1, 0), max(results.count - 1, 0))
        guard results.indices.contains(index) else { fail("Keine Treffer") }
        let t0 = Date()
        print(results[index].preview?()?.text ?? "(keine Vorschau)")
        FileHandle.standardError.write(String(format: "\n⏱ Vorschau in %.0fms\n", Date().timeIntervalSince(t0) * 1000).data(using: .utf8)!)
    } else {
        for (i, item) in results.prefix(limit).enumerated() {
            print(String(format: "%2d. %6.2f  ", i + 1, item.score) + "\(pad(item.title, 32)) \(item.subtitle)")
            for reason in item.reasons { print("              · \(reason)") }
        }
    }

case ("shell", "recent"):
    let history = ShellHistory()
    guard history.exists else { fail("Noch kein Befehlsverlauf – Hook installiert? scripts/install-hook.sh") }
    let fmt = DateFormatter()
    fmt.dateFormat = "dd.MM. HH:mm:ss"
    let filter = args.count > 2 ? args[2...].joined(separator: " ") : nil
    for c in history.recent(limit: limit, matching: filter).reversed() {
        let state = c.isRunning ? "▶" : (c.exit == 0 ? " " : "✗")
        print("\(fmt.string(from: c.started)) \(state) \(pad(c.tty.replacingOccurrences(of: "/dev/", with: ""), 8)) \(pad(CwdResolver.abbreviate(c.cwd), 28)) \(c.branch.isEmpty ? "" : "⎇\(c.branch) ")\(c.cmd)")
    }

case ("terminal", "last"):
    do {
        let r = try service.jumpToPreviousTerminal()
        print("→ \(r.title) (\(r.tty ?? ""))")
    } catch { fail("\(error)") }

case ("focus", "history"):
    let fmt = DateFormatter()
    fmt.dateFormat = "dd.MM. HH:mm:ss"
    for r in store.history().prefix(limit) {
        print("\(fmt.string(from: r.lastUsed))  \(pad(r.bundleID.components(separatedBy: ".").last ?? "", 12)) \(pad(r.title, 40)) \(r.path.map(CwdResolver.abbreviate) ?? r.tty ?? "")")
    }

case ("focus", "track"):
    let tracker = FocusTracker(store: store)
    tracker.onChange = { r in print("\(Date())  \(r.bundleID)  \(r.title)  \(r.path ?? r.tty ?? "")") }
    tracker.start()
    print("Tracker läuft – wechsle Fenster/Tabs. Ctrl-C beendet.")
    RunLoop.main.run()

case ("ax", _):
    print(AX.isTrusted ? "✓ Bedienungshilfen: erlaubt" : "✗ Bedienungshilfen: nicht erlaubt (für diesen Prozess)")

case ("app", "preview"):
    let before = (try? FileManager.default.attributesOfItem(atPath: Log.url.path)[.size] as? Int) ?? 0
    DistributedNotificationCenter.default().postNotificationName(DebugBridge.searchNotification,
                                                                 object: "#preview:" + args.dropFirst(2).joined(separator: " "),
                                                                 deliverImmediately: true)
    Thread.sleep(forTimeInterval: 4)
    if let h = FileHandle(forReadingAtPath: Log.url.path) {
        h.seek(toFileOffset: UInt64(before))
        print(String(decoding: h.readDataToEndOfFile(), as: UTF8.self), terminator: "")
    }

case ("app", "closetabs-dry"):
    // Walk the "close other tabs" path in the running app without closing anything.
    guard args.count >= 3 else { fail("magicos app closetabs-dry <bundle id>") }
    let before = (try? FileManager.default.attributesOfItem(atPath: Log.url.path)[.size] as? Int) ?? 0
    DistributedNotificationCenter.default().postNotificationName(DebugBridge.searchNotification,
                                                                 object: "#closetabs-dry:" + args[2], deliverImmediately: true)
    Thread.sleep(forTimeInterval: 4)
    if let h = FileHandle(forReadingAtPath: Log.url.path) {
        h.seek(toFileOffset: UInt64(before))
        print(String(decoding: h.readDataToEndOfFile(), as: UTF8.self), terminator: "")
    }

case ("app", "dump"):
    // AX tree of an app's window, dumped by the running app (which has the Accessibility permission).
    guard args.count >= 3 else { fail("magicos app dump <bundle id>") }
    let before = (try? FileManager.default.attributesOfItem(atPath: Log.url.path)[.size] as? Int) ?? 0
    DistributedNotificationCenter.default().postNotificationName(DebugBridge.searchNotification,
                                                                 object: "#dump:" + args[2], deliverImmediately: true)
    Thread.sleep(forTimeInterval: 3)
    if let h = FileHandle(forReadingAtPath: Log.url.path) {
        h.seek(toFileOffset: UInt64(before))
        print(String(decoding: h.readDataToEndOfFile(), as: UTF8.self), terminator: "")
    }

case ("app", "search"), ("app", "focus"):
    // Ask the running menu-bar app to search (tests the app's own permissions/state), then show its log.
    let query = (args[1] == "focus" ? "!" : "") + args.dropFirst(2).joined(separator: " ")
    let before = (try? FileManager.default.attributesOfItem(atPath: Log.url.path)[.size] as? Int) ?? 0
    DistributedNotificationCenter.default().postNotificationName(DebugBridge.searchNotification,
                                                                 object: query, deliverImmediately: true)
    Thread.sleep(forTimeInterval: 2)
    if let h = FileHandle(forReadingAtPath: Log.url.path) {
        h.seek(toFileOffset: UInt64(before))
        print(String(decoding: h.readDataToEndOfFile(), as: UTF8.self), terminator: "")
    }

default:
    print(usage)
}
