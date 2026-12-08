import AppKit
import Foundation

public enum MagicError: Error, CustomStringConvertible {
    case appleScript(String)
    case notRunning(String)
    case notFound(String)
    case process(String)

    public var description: String {
        switch self {
        case let .appleScript(m): return "AppleScript: \(m)"
        case let .notRunning(m): return "\(m) läuft nicht"
        case let .notFound(m): return "Nicht gefunden: \(m)"
        case let .process(m): return "Prozess: \(m)"
        }
    }
}

public enum AppleScript {
    /// Record/unit separators used to pass tabular data out of AppleScript without escaping issues.
    public static let RS: Character = "\u{1E}"
    public static let US: Character = "\u{1F}"

    /// NSAppleScript is not thread-safe: all scripts run one at a time (from any thread).
    private static let lock = NSRecursiveLock()

    /// Runs an AppleScript in-process and returns its string result. Callable from any thread.
    @discardableResult
    public static func run(_ source: String) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else {
            throw MagicError.appleScript("Skript konnte nicht kompiliert werden")
        }
        let result = script.executeAndReturnError(&error)
        if let error {
            let msg = error[NSAppleScript.errorMessage] as? String ?? "\(error)"
            let num = error[NSAppleScript.errorNumber] as? Int ?? 0
            if num == -1743 {
                throw MagicError.appleScript("Keine Automation-Berechtigung (Systemeinstellungen → Datenschutz → Automation)")
            }
            throw MagicError.appleScript("\(msg) (\(num))")
        }
        return result.stringValue ?? ""
    }

    /// Splits RS/US-delimited output into rows of columns.
    public static func table(_ output: String) -> [[String]] {
        output.split(separator: RS, omittingEmptySubsequences: true)
            .map { $0.split(separator: US, omittingEmptySubsequences: false).map(String.init) }
    }

    /// Escapes a Swift string for embedding into AppleScript string literals.
    public static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    public static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }
}

public enum Shell {
    /// Runs an executable and returns stdout. Non-zero exit is tolerated (lsof exits 1 for partial results).
    public static func run(_ path: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
