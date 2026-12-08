import Foundation
import SQLite3

/// One command logged by the zsh hook (shell/magicos.zsh).
public struct ShellCommand: Sendable, Equatable {
    public var tty: String
    public var pid: Int32
    public var started: Date
    public var finished: Date?
    public var exit: Int?
    public var cwd: String
    public var branch: String
    public var cmd: String

    public var isRunning: Bool { finished == nil }
}

/// Current state of a shell (updated at every prompt).
public struct ShellState: Sendable, Equatable {
    public var tty: String
    public var pid: Int32
    public var cwd: String
    public var branch: String
    public var updated: Date
}

/// Read-only access to the hook's SQLite DB (~/Library/Application Support/magicos/shell.db).
public final class ShellHistory {
    public static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/magicos/shell.db")

    public let url: URL

    public init(url: URL = ShellHistory.defaultURL) {
        self.url = url
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Latest state per tty.
    public func shells() -> [String: ShellState] {
        var out: [String: ShellState] = [:]
        query("SELECT tty, pid, cwd, branch, updated FROM shells") { s in
            let st = ShellState(tty: s.text(0), pid: s.int32(1), cwd: s.text(2), branch: s.text(3), updated: s.date(4) ?? .distantPast)
            out[st.tty] = st
        }
        return out
    }

    /// Commands of the shells currently running on a tty (filtering by pid matters: ttys get reused
    /// by later tabs), newest first.
    public func commands(tty: String, pids: [Int32], limit: Int = 30) -> [ShellCommand] {
        guard !pids.isEmpty else { return [] }
        var out: [ShellCommand] = []
        let inList = pids.map { String($0) }.joined(separator: ",") // integers only: safe to inline
        query("""
            SELECT tty, pid, started, finished, exit, cwd, branch, cmd FROM commands
            WHERE tty = ? AND pid IN (\(inList)) ORDER BY started DESC LIMIT ?
            """, bind: [.text(tty), .int(limit)]) { out.append(Self.command($0)) }
        return out
    }

    /// Newest commands across all shells.
    public func recent(limit: Int = 50, matching: String? = nil) -> [ShellCommand] {
        var out: [ShellCommand] = []
        let filter = matching.map { _ in "WHERE cmd LIKE ? ESCAPE '\\'" } ?? ""
        var bind: [Value] = []
        if let m = matching {
            let esc = m.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            bind.append(.text("%\(esc)%"))
        }
        bind.append(.int(limit))
        query("SELECT tty, pid, started, finished, exit, cwd, branch, cmd FROM commands \(filter) ORDER BY started DESC LIMIT ?",
              bind: bind) { out.append(Self.command($0)) }
        return out
    }

    static func command(_ s: Row) -> ShellCommand {
        ShellCommand(tty: s.text(0), pid: s.int32(1), started: s.date(2) ?? .distantPast, finished: s.date(3),
                     exit: s.isNull(4) ? nil : Int(s.int32(4)), cwd: s.text(5), branch: s.text(6), cmd: s.text(7))
    }

    // MARK: Minimal SQLite

    public enum Value { case text(String), int(Int) }

    struct Row {
        let stmt: OpaquePointer
        func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
        func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        func int32(_ i: Int32) -> Int32 { sqlite3_column_int(stmt, i) }
        func date(_ i: Int32) -> Date? {
            isNull(i) ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, i))
        }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func query(_ sql: String, bind: [Value] = [], row: (Row) -> Void) {
        guard exists else { return }
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 300)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            Log.write("shell.db: \(String(cString: sqlite3_errmsg(db)))")
            return
        }
        defer { sqlite3_finalize(stmt) }
        for (i, v) in bind.enumerated() {
            switch v {
            case let .text(t): sqlite3_bind_text(stmt, Int32(i + 1), t, -1, Self.transient)
            case let .int(n): sqlite3_bind_int64(stmt, Int32(i + 1), Int64(n))
            }
        }
        while sqlite3_step(stmt) == SQLITE_ROW { row(Row(stmt: stmt)) }
    }
}
