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
    /// Details of the highlighted row (right column).
    @Published var preview: MagicCore.Preview?
    @Published var previewLoading = false
    /// The right column only for files/apps/commands: for windows the picture sits on the window itself.
    @Published var showsPreviewColumn = false
}

final class LauncherController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let registry: CommandRegistry
    private let model = LauncherModel()
    private let panel: LauncherPanel
    private let field = NSTextField()
    private let highlighter = WindowHighlighter()

    init(registry: CommandRegistry) {
        self.registry = registry
        panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: Layout.listWidth, height: Layout.height),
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
        previewCache = [:]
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

    func hide() {
        highlighter.hide()
        panel.orderOut(nil)
    }

    enum Layout {
        static let listWidth: CGFloat = 440
        static let previewWidth: CGFloat = 460
        static let height: CGFloat = 440
        static let margin: CGFloat = 12
    }

    /// Screen the launcher opened on (the one with the mouse).
    private var screenFrame = NSRect.zero

    /// Default place: top center of the screen with the mouse.
    private func position() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        screenFrame = screen?.visibleFrame ?? .zero
        model.showsPreviewColumn = false
        panel.setFrame(NSRect(origin: candidates(for: NSSize(width: Layout.listWidth, height: Layout.height))[0],
                              size: NSSize(width: Layout.listWidth, height: Layout.height)), display: true)
    }

    /// Possible places, preferred first: top center, top left/right, bottom center/left/right.
    private func candidates(for size: NSSize) -> [NSPoint] {
        let f = screenFrame, m = Layout.margin
        let top = f.maxY - size.height - m, bottom = f.minY + m
        let center = f.midX - size.width / 2, left = f.minX + m, right = f.maxX - size.width - m
        return [NSPoint(x: center, y: top), NSPoint(x: left, y: top), NSPoint(x: right, y: top),
                NSPoint(x: center, y: bottom), NSPoint(x: left, y: bottom), NSPoint(x: right, y: bottom)]
    }

    /// Shows/hides the preview column and moves the launcher out of the way of the highlighted
    /// window. Stays put while it doesn't cover the window, so it doesn't jump around needlessly.
    private func arrange(previewColumn: Bool, avoiding window: CGRect?) {
        let size = NSSize(width: Layout.listWidth + (previewColumn ? Layout.previewWidth : 0), height: Layout.height)
        var origin = panel.frame.origin
        var frame = NSRect(origin: origin, size: size)
        // Growing to the right must not push the panel off screen.
        if frame.maxX > screenFrame.maxX - Layout.margin { origin.x = screenFrame.maxX - Layout.margin - size.width }
        frame.origin = origin

        if let window, frame.intersects(window) {
            let overlap = { (o: NSPoint) -> CGFloat in
                let r = NSRect(origin: o, size: size).intersection(window)
                return r.isNull ? 0 : r.width * r.height
            }
            // First place without overlap, otherwise the one with the least.
            let places = candidates(for: size)
            frame.origin = places.first { overlap($0) == 0 } ?? places.min { overlap($0) < overlap($1) }!
        }
        if model.showsPreviewColumn != previewColumn { model.showsPreviewColumn = previewColumn }
        guard frame != panel.frame else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().setFrame(frame, display: true)
        }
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
        updatePreview()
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
            model.selection = min(model.selection + 1, max(model.items.count - 1, 0))
            updatePreview(); return true
        case #selector(NSResponder.moveUp(_:)):
            model.selection = max(model.selection - 1, 0)
            updatePreview(); return true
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

    // MARK: Preview

    private let previewQueue = DispatchQueue(label: "magicos.preview", qos: .userInitiated)
    /// Previews built during this opening of the launcher (Terminal contents etc. are fetched once).
    private var previewCache: [String: MagicCore.Preview] = [:]
    private var previewGeneration = 0

    /// Builds the preview of the highlighted row in the background. Short delay so holding ↓
    /// doesn't start a preview per row; stale results are dropped.
    private func updatePreview() {
        guard model.items.indices.contains(model.selection) else {
            model.preview = nil
            highlighter.hide()
            arrange(previewColumn: false, avoiding: nil)
            return
        }
        let item = model.items[model.selection]
        let windowFrame = item.windowNumber.flatMap { WindowServer.info(number: $0) }.map { WindowServer.appKitFrame($0.frame) }
        arrange(previewColumn: item.windowNumber == nil, avoiding: windowFrame)
        highlighter.show(windowNumber: item.windowNumber, below: panel)
        if let cached = previewCache[item.id] {
            model.preview = cached
            model.previewLoading = false
            highlighter.update(image: cached.image, for: item.windowNumber)
            return
        }
        previewGeneration += 1
        let generation = previewGeneration
        guard let build = item.preview else {
            model.preview = MagicCore.Preview(title: item.title, facts: [.init("", item.subtitle)])
            return
        }
        model.previewLoading = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, generation == self.previewGeneration else { return }
            self.previewQueue.async {
                let t0 = Date()
                let preview = build()
                Log.write(String(format: "preview %@ in %.0fms", item.id, Date().timeIntervalSince(t0) * 1000))
                DispatchQueue.main.async {
                    if let preview { self.previewCache[item.id] = preview }
                    guard generation == self.previewGeneration else { return }
                    self.highlighter.update(image: preview?.image, for: item.windowNumber)
                    self.model.preview = preview
                    self.model.previewLoading = false
                }
            }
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
        HStack(spacing: 0) {
            list.frame(width: LauncherController.Layout.listWidth)
            if model.showsPreviewColumn {
                Divider().padding(.bottom, 12)
                PreviewPane(preview: model.preview, loading: model.previewLoading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var list: some View {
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

struct PreviewPane: View {
    let preview: MagicCore.Preview?
    let loading: Bool

    var body: some View {
        ScrollView {
            if let preview {
                VStack(alignment: .leading, spacing: 12) {
                    if let image = preview.image {
                        VStack(alignment: .leading, spacing: 4) {
                            Image(decorative: image, scale: 2)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity, maxHeight: 280)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                            if let caption = preview.imageCaption {
                                Text(caption).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text(preview.title).font(.system(size: 15, weight: .semibold)).lineLimit(3)
                    if !preview.facts.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(preview.facts, id: \.self) { fact in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(fact.label).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
                                    Text(fact.value).lineLimit(3).textSelection(.enabled)
                                }
                                .font(.system(size: 12))
                            }
                        }
                    }
                    ForEach(preview.sections, id: \.self) { section in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(section.title.uppercased())
                                .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            Text(section.lines.joined(separator: "\n"))
                                .font(section.monospaced ? .system(size: 10.5, design: .monospaced) : .system(size: 12))
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(loading ? 0.5 : 1)
            } else if loading {
                ProgressView().controlSize(.small).padding(.top, 40)
            }
        }
    }
}
