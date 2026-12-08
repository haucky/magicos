import AppKit
import MagicCore

/// Shows the highlighted window at its real position on screen — as a picture with a colored frame —
/// without moving or focusing anything. Sits below the launcher, click-through, and also appears
/// over full-screen apps.
final class WindowHighlighter {
    private let panel: NSPanel
    private let container = NSView()
    private let imageView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var currentNumber: Int?
    private var pointSize = NSSize.zero

    init() {
        // A non-activating panel (not a plain window): only those may appear on full-screen Spaces.
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false

        container.wantsLayer = true
        container.layer?.borderWidth = 4
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true

        imageView.imageScaling = .scaleAxesIndependently
        // Sized by the panel, never by the picture: pictures are captured at 2× (Retina), and an
        // Auto Layout image view would grow the panel to the picture's pixel size.
        imageView.translatesAutoresizingMaskIntoConstraints = true
        imageView.autoresizingMask = [.width, .height]

        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.wantsLayer = true
        label.drawsBackground = true
        label.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(imageView)
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
        ])
        panel.contentView = container
    }

    /// Frame at the window's position, with its remembered picture if there is one; the live
    /// picture follows via `update(image:for:)` once the preview has captured it.
    func show(windowNumber: Int?, below launcher: NSWindow) {
        guard let number = windowNumber, let info = WindowServer.info(number: number),
              info.frame.width > 50, info.frame.height > 50 else {
            hide()
            return
        }
        currentNumber = number
        let color = NSColor.controlAccentColor
        container.layer?.borderColor = color.cgColor
        container.layer?.backgroundColor = color.withAlphaComponent(0.12).cgColor
        let frame = WindowServer.appKitFrame(info.frame)
        pointSize = frame.size
        imageView.image = WindowServer.cachedPicture(number: number).map { nsImage($0.image) }

        // Where is it? Only worth saying when it's not simply here.
        let note = info.isOnScreen ? nil : "anderer Schreibtisch / Vollbild / minimiert"
        label.stringValue = note.map { "  \($0)  " } ?? ""
        label.isHidden = note == nil
        label.backgroundColor = color

        panel.setFrame(frame, display: false)
        imageView.frame = container.bounds
        panel.order(.below, relativeTo: launcher.windowNumber)
        if panel.frame.size != frame.size { Log.write("highlighter size mismatch: \(panel.frame.size) vs \(frame.size)") }
    }

    func update(image: CGImage?, for number: Int?) {
        guard let image, number == currentNumber, panel.isVisible else { return }
        imageView.image = nsImage(image)
    }

    func hide() {
        currentNumber = nil
        panel.orderOut(nil)
    }

    private func nsImage(_ cg: CGImage) -> NSImage {
        // Point size = the window's size (the picture has 2× as many pixels).
        NSImage(cgImage: cg, size: pointSize == .zero ? NSSize(width: cg.width / 2, height: cg.height / 2) : pointSize)
    }
}
