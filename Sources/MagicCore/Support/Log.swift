import Foundation

/// Appends to ~/Library/Logs/magicos.log (readable with `tail -f`).
public enum Log {
    public static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/magicos.log")

    public static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}

/// Lets the CLI ask the running app to run a search and log the result (`magicos app search "<q>"`).
public enum DebugBridge {
    public static let searchNotification = Notification.Name("local.magicos.debug.search")
}
