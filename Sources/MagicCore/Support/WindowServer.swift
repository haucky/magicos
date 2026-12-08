import AppKit
import ScreenCaptureKit

/// Window-server view of windows: frames, on-screen state, and pictures (ScreenCaptureKit).
public enum WindowServer {
    public struct Info: Sendable {
        public var number: Int
        public var pid: pid_t
        /// Top-left origin (like Accessibility / AppleScript bounds).
        public var frame: CGRect
        public var isOnScreen: Bool
    }

    public static func windows(pid: pid_t? = nil) -> [Info] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let number = w[kCGWindowNumber as String] as? Int,
                  let owner = w[kCGWindowOwnerPID as String] as? pid_t, pid == nil || owner == pid,
                  let b = w[kCGWindowBounds as String] as? [String: Double] else { return nil }
            return Info(number: number, pid: owner,
                        frame: CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0),
                        isOnScreen: w[kCGWindowIsOnscreen as String] as? Bool ?? false)
        }
    }

    public static func info(number: Int) -> Info? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]],
              let w = list.first, let b = w[kCGWindowBounds as String] as? [String: Double] else { return nil }
        return Info(number: number, pid: w[kCGWindowOwnerPID as String] as? pid_t ?? 0,
                    frame: CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0),
                    isOnScreen: w[kCGWindowIsOnscreen as String] as? Bool ?? false)
    }

    static func sameFrame(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 3) -> Bool {
        abs(a.minX - b.minX) < tolerance && abs(a.minY - b.minY) < tolerance
            && abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance
    }

    /// Converts a top-left-origin frame to AppKit screen coordinates (bottom-left origin).
    public static func appKitFrame(_ topLeft: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: topLeft.minX, y: primaryHeight - topLeft.maxY, width: topLeft.width, height: topLeft.height)
    }

    // MARK: Pictures

    /// Screen Recording permission (System Settings → Privacy & Security → Screen & System Audio Recording).
    public static var canCapture: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt (only the first time) — takes effect after magicos restarts.
    public static func requestCapturePermission() { _ = CGRequestScreenCaptureAccess() }

    public static func openCaptureSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    // MARK: Picture cache
    // macOS can't capture windows on other Spaces / in full screen. So pictures are remembered
    // (in memory): from previews, and from the focus tracker for the window you're working in.

    public struct Picture: @unchecked Sendable {
        public var image: CGImage
        public var date: Date
        /// false = remembered picture (window currently not capturable)
        public var isLive: Bool
    }

    private static let cacheLock = NSLock()
    private static var cache: [Int: Picture] = [:]
    public static var maxCachedPictures = 80

    public static func cachedPicture(number: Int) -> Picture? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return cache[number].map { Picture(image: $0.image, date: $0.date, isLive: false) }
    }

    static func remember(_ image: CGImage, number: Int) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        cache[number] = Picture(image: image, date: Date(), isLive: true)
        if cache.count > maxCachedPictures, let oldest = cache.min(by: { $0.value.date < $1.value.date })?.key {
            cache.removeValue(forKey: oldest)
        }
    }

    /// Live picture if possible, otherwise the last remembered one.
    public static func picture(number: Int) -> Picture? {
        if let live = capture(number: number) { return Picture(image: live, date: Date(), isLive: true) }
        return cachedPicture(number: number)
    }

    /// The frontmost window of an app on the current screen (what the user is looking at).
    public static func frontWindow(pid: pid_t) -> Info? {
        // CGWindowList is ordered front to back.
        windows(pid: pid).first { $0.isOnScreen && $0.frame.width > 100 && $0.frame.height > 100 }
    }

    /// Picture of one window, also when it's covered by others. Blocks up to `timeout`; call off main.
    public static func capture(number: Int, maxSize: CGSize = CGSize(width: 900, height: 640),
                               timeout: TimeInterval = 1.5) -> CGImage? {
        guard canCapture else { return nil }
        guard #available(macOS 14.0, *) else { return nil }
        let done = DispatchSemaphore(value: 0)
        let box = ImageBox()
        Task.detached {
            defer { done.signal() }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let w = content.windows.first(where: { Int($0.windowID) == number }) else { return }
                let config = SCStreamConfiguration()
                // Retina-sharp but small: fit into maxSize points at 2×.
                let scale = min(1, maxSize.width / max(w.frame.width, 1), maxSize.height / max(w.frame.height, 1)) * 2
                config.width = max(1, Int(w.frame.width * scale))
                config.height = max(1, Int(w.frame.height * scale))
                config.showsCursor = false
                box.image = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: config)
            } catch {
                // Expected for windows on other Spaces / in full screen: the remembered picture is used.
            }
        }
        _ = done.wait(timeout: .now() + timeout)
        if let image = box.image { remember(image, number: number) }
        return box.image
    }

    private final class ImageBox: @unchecked Sendable {
        var image: CGImage?
    }
}
