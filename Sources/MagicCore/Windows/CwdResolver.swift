import Foundation

/// Finds the shell process and its working directory for a set of TTYs, using `ps` + `lsof`
/// (one call each, regardless of the number of tabs).
public enum CwdResolver {
    static let shells: Set<String> = ["zsh", "-zsh", "bash", "-bash", "fish", "-fish", "sh", "-sh"]

    public struct Info: Sendable {
        /// Login shell (lowest pid) of the tty.
        public var shellPID: Int32
        /// All shells on the tty (nested shells included) — the hook logs with each shell's own pid.
        public var allShellPIDs: [Int32]
        public var cwd: String?
    }

    /// - Parameter ttys: device paths like `/dev/ttys003`.
    public static func resolve(ttys: [String]) -> [String: Info] {
        let wanted = Set(ttys.map { $0.replacingOccurrences(of: "/dev/", with: "") })
        guard !wanted.isEmpty,
              let ps = try? Shell.run("/bin/ps", ["-A", "-o", "pid=,tty=,comm="]) else { return [:] }

        // Login shell = lowest-PID shell on that TTY.
        var shellByTTY: [String: Int32] = [:]
        var allByTTY: [String: [Int32]] = [:]
        for line in ps.split(separator: "\n") {
            // ps right-aligns the pid and pads columns with several spaces.
            let cols = line.split(whereSeparator: { $0 == " " })
            guard cols.count >= 3, let pid = Int32(cols[0]) else { continue }
            let tty = String(cols[1])
            guard wanted.contains(tty) else { continue }
            let comm = (cols[2...].joined(separator: " ") as NSString).lastPathComponent
            guard shells.contains(comm) else { continue }
            allByTTY[tty, default: []].append(pid)
            if let existing = shellByTTY[tty], existing < pid { continue }
            shellByTTY[tty] = pid
        }

        var cwdByPID: [Int32: String] = [:]
        if !shellByTTY.isEmpty {
            let pids = shellByTTY.values.map(String.init).joined(separator: ",")
            // -F pn: machine-readable "p<pid>" / "n<path>" lines.
            if let out = try? Shell.run("/usr/sbin/lsof", ["-a", "-d", "cwd", "-p", pids, "-F", "pn"]) {
                var current: Int32?
                for line in out.split(separator: "\n") {
                    if line.hasPrefix("p") { current = Int32(line.dropFirst()) }
                    else if line.hasPrefix("n"), let pid = current { cwdByPID[pid] = String(line.dropFirst()) }
                }
            }
        }

        var result: [String: Info] = [:]
        for (tty, pid) in shellByTTY {
            result["/dev/" + tty] = Info(shellPID: pid, allShellPIDs: allByTTY[tty] ?? [pid], cwd: cwdByPID[pid])
        }
        return result
    }

    /// `/Users/me/CODE/x` → `~/CODE/x`
    public static func abbreviate(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
