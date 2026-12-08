import AppKit
import MagicCore
import SwiftUI

/// Borderless panel that can take keyboard focus without activating the app (Spotlight-style).
final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class LauncherModel: ObservableObject {
    @Published var items: [LauncherItem] = []
    @Published var selection = 0
    @Published var status: String?
}

final class LauncherController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let registry: CommandRegistry
    private let model = LauncherModel()
    private let panel: LauncherPanel
    private let field = NSTextField()

    init(registry: CommandRegistry) {
        self.registry = registry
        panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: 680, height: 420),
                              styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init()
        configurePanel()
    }

    private func configurePanel() {
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.state = .active
        background.blendingMode = .behindWindow

        field.placeholderString = "Fenster, Programme, Befehle …   (t = Terminal, f = Finder)"
        field.font = .systemFont(ofSize: 22, weight: .light)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self

        let results = NSHostingView(rootView: ResultsView(model: model) { [weak self] index in
            self?.model.selection = index
            self?.run()
        })

        // Size purely from the Auto Layout constraints below; otherwise the hosting view's own
        // (tiny) intrinsic size can squeeze the rows to a narrow column.
        results.sizingOptions = []

        for v in [field, results] {
            v.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(v)
        }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: background.topAnchor, constant: 18),
            field.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 18),
            field.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -18),
            results.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            results.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            results.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            results.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        panel.contentView = background
    }

    // MARK: Show / hide

    func toggle() { panel.isVisible ? hide() : show() }

    func show() {
        // The panel doesn't activate magicos, so the frontmost app is still the one the user was in.
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != Bundle.main.bundleIdentifier {
            registry.context = LauncherContext(bundleID: front.bundleIdentifier ?? "", appName: front.localizedName ?? "",
                                               pid: front.processIdentifier)
        }
        Log.write("launcher show (context: \(registry.context?.appName ?? "–"))")
        field.stringValue = ""
        model.status = nil
        position()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        // Refresh after the panel is on screen so it appears instantly.
        // Show the last known windows immediately (typing works right away), then update
        // once the background refresh is done.
        updateResults()
        registry.refreshProvidersInBackground { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.updateResults(keepSelection: true)
        }
    }

    var askClaude: ((String) throws -> Void)?

    /// A provider got async results (e.g. Spotlight files) for the current text.
    func providerDidUpdate() {
        guard panel.isVisible else { return }
        updateResults(keepSelection: true)
    }

    /// Keeps the cache warm so the launcher opens with current data (called on focus changes).
    func prefetch() {
        registry.refreshProvidersInBackground {}
    }

    func hide() { panel.orderOut(nil) }

    private func position() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + frame.height * 0.62 - size.height / 2))
    }

    func windowDidResignKey(_ notification: Notification) {
        Log.write("launcher lost focus → hide")
        hide()
    }

    // MARK: Search

    private func updateResults(keepSelection: Bool = false) {
        // On a background update, keep the highlighted row on the same item (not the same position),
        // so Enter doesn't suddenly hit something else.
        let selectedID = keepSelection && model.items.indices.contains(model.selection) ? model.items[model.selection].id : nil
        model.items = registry.items(for: field.stringValue)
        model.selection = selectedID.flatMap { id in model.items.firstIndex { $0.id == id } } ?? 0
        Log.write("launcher \"\(field.stringValue)\" → " + model.items.prefix(5).map(\.title).joined(separator: " | "))
        if let providerErrors = registry.providers.compactMap({ ($0 as? WindowProvider)?.lastErrors }).first,
           !providerErrors.isEmpty {
            model.status = providerErrors.joined(separator: "\n")
        }
    }

    func controlTextDidChange(_ obj: Notification) { updateResults() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            model.selection = min(model.selection + 1, max(model.items.count - 1, 0)); return true
        case #selector(NSResponder.moveUp(_:)):
            model.selection = max(model.selection - 1, 0); return true
        case #selector(NSResponder.insertNewline(_:)):
            // ⌘↩: ask Claude with the typed text, regardless of the selection.
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                let text = field.stringValue.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { return true }
                hide()
                do { try askClaude?(text) } catch { NSSound.beep() }
                return true
            }
            run(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide(); return true
        default:
            return false
        }
    }

    private func run() {
        guard model.items.indices.contains(model.selection) else { return }
        let item = model.items[model.selection]
        Log.write("launcher run \(item.id) \(item.title)")
        hide()
        do { try item.action() } catch {
            NSSound.beep()
            show()
            model.status = "\(error)"
        }
    }
}

struct ResultsView: View {
    @ObservedObject var model: LauncherModel
    var onActivate: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let status = model.status {
                Text(status).font(.caption).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.bottom, 6)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    // Identity must be the item id (not the row index), otherwise SwiftUI keeps
                    // showing rows from the previous query. Plain VStack: few rows, no lazy reuse.
                    VStack(spacing: 2) {
                        ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                            row(item, selected: index == model.selection)
                                .contentShape(Rectangle())
                                .onTapGesture { onActivate(index) }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 8).padding(.bottom, 8)
                }
                .onChange(of: model.selection) { index in
                    if model.items.indices.contains(index) { proxy.scrollTo(model.items[index].id) }
                }
            }
            if model.items.isEmpty {
                Text("Keine Treffer").foregroundStyle(.secondary).frame(maxHeight: .infinity)
            }
        }
    }

    private func row(_ item: LauncherItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            if let icon = IconCache.icon(bundleID: item.iconBundleID, path: item.iconPath) {
                Image(nsImage: icon).resizable().frame(width: 26, height: 26)
            } else {
                Text(item.badge)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.25)))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                Text(item.subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.35) : .clear))
    }
}

/// App icons by bundle id or file path, cached (loading icons is comparatively slow).
enum IconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(bundleID: String?, path: String?) -> NSImage? {
        let key = path ?? bundleID ?? ""
        if key.isEmpty { return nil }
        if let hit = cache[key] { return hit }
        var file = path
        if file == nil, let bundleID {
            file = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
        }
        guard let file else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: file)
        cache[key] = icon
        return icon
    }
}
