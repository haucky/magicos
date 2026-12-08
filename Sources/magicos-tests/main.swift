import Foundation
import MagicCore

// Minimal test runner (XCTest is unavailable with Command Line Tools only). Run: swift run magicos-tests
var failures = 0
var count = 0

func check(_ cond: @autoclosure () -> Bool, _ msg: String, line: Int = #line) {
    count += 1
    if !cond() { failures += 1; print("✗ line \(line): \(msg)") }
}

func entry(_ id: Int, _ fields: [SearchField], app: WindowApp = .terminal, z: Int = 0, lastUsed: Date? = nil) -> WindowEntry {
    WindowEntry(app: app, ref: .terminalTab(windowID: id, tabIndex: 1, tty: "/dev/ttys\(id)"),
                title: "e\(id)", subtitle: "", fields: fields, lastUsed: lastUsed, zOrder: z)
}

// MARK: FuzzyMatcher
check(FuzzyMatcher.match(word: "magicos", in: "~/CODE/magicos")?.kind == .exact, "whole token is exact")
check(FuzzyMatcher.match(word: "notes", in: "Notes")?.kind == .full, "whole field match")
check(FuzzyMatcher.match(word: "mag", in: "~/CODE/magicos")?.kind == .prefix, "token prefix")
check(FuzzyMatcher.match(word: "gico", in: "magicos")?.kind == .substring, "substring")
check(FuzzyMatcher.match(word: "mgcs", in: "magicos")?.kind == .fuzzy, "subsequence")
check(FuzzyMatcher.match(word: "MAGIC", in: "magicos") != nil, "case-insensitive")
check(FuzzyMatcher.match(word: "uber", in: "Über") != nil, "diacritic-insensitive")
check(FuzzyMatcher.match(word: "xyz", in: "magicos") == nil, "no match")
check(FuzzyMatcher.match(word: "vsc", in: "Visual Studio Code")?.kind == .initials, "initials")
check(FuzzyMatcher.match(word: "gc", in: "GoogleChrome")?.kind == .initials, "camelCase initials")
check(FuzzyMatcher.match(word: "ms", in: "m a a a a a a a a a a a s") == nil, "too spread out")

// MARK: Query parsing
check(WindowQuery.parse("t foo bar") == WindowQuery(app: .terminal, words: ["foo", "bar"]), "t prefix")
check(WindowQuery.parse("f docs") == WindowQuery(app: .finder, words: ["docs"]), "f prefix")
check(WindowQuery.parse("t") == WindowQuery(app: .terminal, words: []), "lone t")
check(WindowQuery.parse("tests") == WindowQuery(app: nil, words: ["tests"]), "word starting with t is no prefix")

// MARK: Ranker
let ranker = Ranker()
let a = entry(1, [SearchField("custom title", "deploy", weight: 3), SearchField("path", "~/CODE/shop", weight: 2)])
let b = entry(2, [SearchField("path", "~/CODE/deploy-tools", weight: 2), SearchField("process", "vim", weight: 1.5)], z: 1)
let finder = entry(3, [SearchField("name", "deploy", weight: 2)], app: .finder)

var r = ranker.rank([a, b, finder], query: "deploy")
check(r.map(\.entry.id) == [a.id, finder.id, b.id], "custom title outranks path: \(r.map(\.entry.id))")
check(ranker.rank([a, b], query: "deploy vim").map(\.entry.id) == [b.id], "all words must match")
check(ranker.rank([a, b, finder], query: "f deploy").map(\.entry.id) == [finder.id], "app filter")
check(ranker.rank([a, b], query: "").count == 2, "empty query lists all")
check(ranker.rank([b, a], query: "").first?.entry.id == a.id, "empty query sorted by z-order")
check(r.first?.reasons.first?.contains("custom title") == true, "reason mentions field")

let now = Date()
let old = entry(4, [SearchField("path", "x", weight: 1)], lastUsed: now.addingTimeInterval(-7200))
let fresh = entry(5, [SearchField("path", "x", weight: 1)], z: 3, lastUsed: now.addingTimeInterval(-30))
r = ranker.rank([old, fresh], query: "x", now: now)
check(r.first?.entry.id == fresh.id, "recency breaks ties")

// MARK: Registry
let registry = CommandRegistry()
registry.register(Command(id: "x", title: "Einstellungen", keywords: ["settings"]) {})
check(registry.items(for: "sett").first?.id == "cmd:x", "command found by keyword")
check(registry.items(for: "").isEmpty, "commands hidden for empty query")
check(registry.items(for: "t sett").isEmpty, "commands hidden with app prefix")

// MARK: Recency by focus history
let never = entry(6, [SearchField("path", "y", weight: 1)], z: 0)
let daysAgo = entry(7, [SearchField("path", "y", weight: 1)], z: 5, lastUsed: now.addingTimeInterval(-3 * 86400))
check(ranker.rank([never, daysAgo], query: "y", now: now).first?.entry.id == daysAgo.id,
      "a window used days ago beats one never focused")

// MARK: FocusStore
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("magicos-test-\(UUID().uuidString).json")
let fs = FocusStore(url: tmp)
func rec(_ key: String, _ t: TimeInterval, path: String? = nil) -> FocusRecord {
    FocusRecord(key: key, bundleID: "com.apple.finder", title: key, path: path, tty: nil, lastUsed: now.addingTimeInterval(t))
}
check(fs.record(rec("f:1:a", -10, path: "/a")), "first record is a change")
check(!fs.record(rec("f:1:a", -5)), "same window again is no change")
check(fs.records["f:1:a"]?.path == "/a", "path kept when a later record has none")
fs.record(rec("f:1:b", -1))
fs.save()
let fs2 = FocusStore(url: tmp)
check(fs2.history().map(\.key) == ["f:1:b", "f:1:a"], "history persisted, newest first")
var es = [WindowEntry(app: .finder, ref: .finderTab(windowID: 1, tabIndex: 2, name: "a"), title: "a", subtitle: "", fields: [])]
fs2.apply(to: &es)
check(es[0].lastUsed != nil, "lastUsed applied to entries")
try? FileManager.default.removeItem(at: tmp)

// MARK: Context commands
let reg2 = CommandRegistry()
reg2.register(Command(id: "tabs", title: "Andere Tabs schließen", keywords: ["close all tabs"],
                      appliesTo: ["org.mozilla.firefox"]) { _ in })
check(reg2.items(for: "close all").isEmpty, "context command hidden without context")
reg2.context = LauncherContext(bundleID: "com.apple.Terminal", appName: "Terminal", pid: 1)
check(reg2.items(for: "close all").isEmpty, "context command hidden in other app")
reg2.context = LauncherContext(bundleID: "org.mozilla.firefox", appName: "Firefox", pid: 1)
check(reg2.items(for: "close all").first?.subtitle == "Befehl für Firefox", "context command shown in its app")
check(reg2.items(for: "tabs schl").count == 1, "context command found by title")

// MARK: Claude link
check(ClaudeProvider.url(for: "was ist 2+2 & warum?")?.absoluteString
      == "https://claude.ai/new?q=was%20ist%202%2B2%20%26%20warum%3F", "claude url encoding")

// MARK: ShellHistory (DB written by the zsh hook's schema)
let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("magicos-shell-\(UUID().uuidString).db")
let sqlite = Process()
sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
sqlite.arguments = [dbURL.path, """
CREATE TABLE commands(id INTEGER PRIMARY KEY, tty TEXT NOT NULL, pid INTEGER, started REAL NOT NULL, finished REAL,
  exit INTEGER, cwd TEXT, branch TEXT, cmd TEXT, UNIQUE(tty, started));
CREATE TABLE shells(tty TEXT PRIMARY KEY, pid INTEGER, cwd TEXT, branch TEXT, updated REAL);
INSERT INTO commands VALUES(1,'/dev/ttys001',100,1000,1001,0,'/a','main','ls');
INSERT INTO commands VALUES(2,'/dev/ttys001',100,1002,NULL,NULL,'/a','main','npm run dev');
INSERT INTO commands VALUES(3,'/dev/ttys001',99,900,901,0,'/old','','old tab reused tty');
INSERT INTO shells VALUES('/dev/ttys001',100,'/a/b','feature',1003);
"""]
try? sqlite.run(); sqlite.waitUntilExit()
let sh = ShellHistory(url: dbURL)
let cmds = sh.commands(tty: "/dev/ttys001", pids: [100])
check(cmds.map(\.cmd) == ["npm run dev", "ls"], "commands of live shell only, newest first: \(cmds.map(\.cmd))")
check(cmds.first?.isRunning == true, "unfinished command is running")
check(sh.shells()["/dev/ttys001"]?.branch == "feature", "shell state")
check(sh.recent(matching: "npm").count == 1, "recent with filter")
check(sh.recent(matching: "%").isEmpty, "LIKE wildcards escaped")
try? FileManager.default.removeItem(at: dbURL)

print(failures == 0 ? "✓ \(count) checks passed" : "\(failures)/\(count) checks failed")
exit(failures == 0 ? 0 : 1)
