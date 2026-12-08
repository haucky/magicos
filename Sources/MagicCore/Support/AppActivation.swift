import AppKit

public enum AppActivation {
    /// Activates the app and spins the run loop until it is frontmost (max `timeout`).
    public static func activateAndWait(bundleID: String, timeout: TimeInterval = 1.0) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return }
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID { return }
        app.activate(options: [])
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID { break }
        }
        // Give the app a moment to finish raising its own key window before we re-raise ours.
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
}
