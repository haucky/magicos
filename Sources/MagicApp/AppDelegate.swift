import AppKit
import KeyboardShortcuts
import MagicCore
import SwiftUI

extension KeyboardShortcuts.Name {
    static let toggleLauncher = Self("toggleLauncher", default: .init(.space, modifiers: [.control, .option]))
    static let jumpLastTerminal = Self("jumpLastTerminal", default: .init(.t, modifiers: [.control, .option]))

    /// Hotkeys referenced by `Command.hotkeyName` (listed here so their defaults get registered).
    static let commandHotkeys: [String: Self] = ["jumpLastTerminal": .jumpLastTerminal]
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    let registry = CommandRegistry()
    let store = FocusStore()
    lazy var service = WindowService.standard(store: store)
    lazy var tracker = FocusTracker(store: store)
    lazy var launcher = LauncherController(registry: registry)
    let files = FileProvider()
    let claude = ClaudeProvider()

    func applicationDidFinishLaunching(_ notification: Notification) {
        registry.register(WindowProvider(service: service))
        registry.register(AppProvider())
        registry.register(files)
        registry.register(claude)
        files.onUpdate = { [weak self] in self?.launcher.providerDidUpdate() }
        launcher.askClaude = { [weak self] text in try self?.claude.ask(text) }
        registry.register(Command(id: "terminal.last", title: "Zum letzten Terminal springen",
                                  keywords: ["terminal", "letztes", "previous", "last"],
                                  hotkeyName: "jumpLastTerminal") { [weak self] in
            guard let self else { return }
            let r = try self.service.jumpToPreviousTerminal()
            Log.write("jump last terminal → \(r.title)")
        })
        registry.register(Command(id: "browser.close-other-tabs", title: "Andere Tabs schließen",
                                  keywords: ["close all tabs", "close other tabs", "alle tabs schließen",
                                             "tabs aufräumen"],
                                  appliesTo: BrowserTabs.supported) { ctx in
            // Run after the launcher has disappeared; the browser stays the front app throughout.
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try BrowserTabs.closeOtherTabs(bundleID: ctx.bundleID, pid: ctx.pid)
                    Log.write("close other tabs (\(ctx.appName)): \(result)")
                } catch {
                    Log.write("close other tabs (\(ctx.appName)) failed: \(error)")
                    DispatchQueue.main.async { NSSound.beep() }
                }
            }
        })
        registry.register(Command(id: "finder.close-all", title: "Alle Finder-Fenster schließen",
                                  keywords: ["close all windows", "close all finder", "alle fenster schließen"],
                                  appliesTo: [WindowApp.finder.bundleID]) { _ in
            let n = try FinderSource.closeAllWindows()
            Log.write("close all Finder windows: \(n)")
        })
        if !WindowServer.canCapture {
            registry.register(Command(id: "app.capture", title: "magicos: Fensterbilder erlauben (Bildschirmaufnahme)",
                                      keywords: ["screen recording", "bildschirmaufnahme", "vorschau", "bild"]) {
                WindowServer.requestCapturePermission()
                WindowServer.openCaptureSettings()
            })
        }
        if !AX.isTrusted {
            registry.register(Command(id: "app.ax", title: "magicos: Bedienungshilfen-Zugriff erlauben",
                                      keywords: ["accessibility", "berechtigung", "fenster", "chrome"]) {
                AX.requestTrust()
                AX.openSettings()
            })
        }
        registry.register(Command(id: "app.settings", title: "magicos Einstellungen",
                                  keywords: ["settings", "hotkey", "preferences"]) { [weak self] in
            self?.openSettings()
        })
        registry.register(Command(id: "app.quit", title: "magicos beenden", keywords: ["quit", "exit"]) {
            NSApp.terminate(nil)
        })

        setUpStatusItem()
        // Key *down* like Spotlight: the panel appears the moment the shortcut is pressed.
        KeyboardShortcuts.onKeyDown(for: .toggleLauncher) { [weak self] in self?.launcher.toggle() }
        registerCommandHotkeys()
        tracker.onChange = { [weak self] r in
            Log.write("focus → \(r.bundleID) \(r.title)")
            self?.launcher.prefetch()
        }
        tracker.start()
        launcher.prefetch()
        LoginItem.enableOnFirstLaunch()
        Log.write("started (accessibility: \(AX.isTrusted))")

        // Debug: `magicos app search "<q>"` → refresh + search inside the running app, result to the log.
        DistributedNotificationCenter.default().addObserver(forName: DebugBridge.searchNotification,
                                                            object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            var query = note.object as? String ?? ""
            // "#closetabs-dry:<bundle id>" → walk the close-other-tabs path without closing anything.
            if query.hasPrefix("#closetabs-dry:") {
                let bid = String(query.dropFirst(15))
                guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first else {
                    Log.write("closetabs-dry: \(bid) not running"); return
                }
                DispatchQueue.global().async {
                    do { Log.write("closetabs-dry \(bid): " + (try BrowserTabs.closeOtherTabs(bundleID: bid, pid: app.processIdentifier, dryRun: true))) }
                    catch { Log.write("closetabs-dry \(bid) failed: \(error)") }
                }
                return
            }
            // "#preview:<query>" → preview of the top hit (built inside the app, with its permissions).
            if query.hasPrefix("#preview:") {
                let q = String(query.dropFirst(9))
                self.registry.refreshProviders()
                guard let top = self.registry.items(for: q).first, let build = top.preview else {
                    Log.write("preview: no hit / no preview"); return
                }
                DispatchQueue.global().async {
                    let t0 = Date()
                    let text = build()?.text ?? "(nil)"
                    Log.write(String(format: "preview \"%@\" in %.0fms:\n", q, Date().timeIntervalSince(t0) * 1000) + text)
                }
                return
            }
            // "#dump:<bundle id>" → AX tree of that app's first window into the log.
            if query.hasPrefix("#dump:") {
                let bid = String(query.dropFirst(6))
                guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first else {
                    Log.write("dump: \(bid) not running"); return
                }
                AX.enableFullTree(pid: app.processIdentifier)
                RunLoop.current.run(until: Date().addingTimeInterval(1.0))
                let wins = AX.allWindows(pid: app.processIdentifier)
                Log.write("dump \(bid): \(wins.count) windows")
                if let w = wins.first { AX.dump(w).forEach { Log.write("  " + $0) } }
                return
            }
            let focus = query.hasPrefix("!")
            if focus { query.removeFirst() }
            self.registry.refreshProviders()
            let items = self.registry.items(for: query)
            if focus, let top = items.first {
                Log.write("debug focus → \(top.id) \(top.title)")
                do { try top.action() } catch { Log.write("debug focus error: \(error)") }
            }
            Log.write("debug search \"\(query)\" → \(items.count) items")
            for i in items.prefix(40) {
                Log.write(String(format: "  %.2f %@ | %@ | %@", i.score, i.title, i.subtitle, i.reasons.joined(separator: "; ")))
            }
        }
    }

    /// Commands with their own hotkeyName get a global shortcut (user-assignable in settings).
    private func registerCommandHotkeys() {
        for command in registry.commands {
            guard let name = command.hotkeyName else { continue }
            KeyboardShortcuts.onKeyUp(for: KeyboardShortcuts.Name.commandHotkeys[name] ?? .init(name)) {
                do { try command.action(nil) } catch {
                    NSSound.beep()
                    Log.write("hotkey \(name) failed: \(error)")
                }
            }
        }
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "sparkle.magnifyingglass",
                                           accessibilityDescription: "magicos")
        let menu = NSMenu()
        menu.addItem(withTitle: "Launcher öffnen", action: #selector(openLauncher), keyEquivalent: "")
        menu.addItem(withTitle: "Einstellungen…", action: #selector(openSettingsAction), keyEquivalent: ",")
        if !AX.isTrusted {
            menu.addItem(withTitle: "Bedienungshilfen-Zugriff erlauben…", action: #selector(grantAccessibility), keyEquivalent: "")
        }
        if !WindowServer.canCapture {
            menu.addItem(withTitle: "Fensterbilder erlauben (Bildschirmaufnahme)…", action: #selector(grantCapture), keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        statusItem.menu = menu
    }

    @objc private func openLauncher() { launcher.show() }
    @objc private func openSettingsAction() { openSettings() }
    @objc private func grantAccessibility() { AX.requestTrust(); AX.openSettings() }
    @objc private func grantCapture() { WindowServer.requestCapturePermission(); WindowServer.openCaptureSettings() }

    func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "magicos Einstellungen"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            settingsWindow = w
        }
        settingsWindow?.center()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @State private var axTrusted = AX.isTrusted
    @State private var autostart = LoginItem.isEnabled
    @State private var captureAllowed = WindowServer.canCapture
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            KeyboardShortcuts.Recorder("Launcher öffnen:", name: .toggleLauncher)
            KeyboardShortcuts.Recorder("Zum letzten Terminal:", name: .jumpLastTerminal)
            Toggle("Beim Anmelden starten", isOn: $autostart)
                .onChange(of: autostart) { LoginItem.set(enabled: $0) }
            Divider().padding(.vertical, 6)
            HStack {
                Text(axTrusted ? "✓ Bedienungshilfen erlaubt" : "✗ Bedienungshilfen nicht erlaubt")
                Spacer()
                if !axTrusted {
                    Button("Erlauben…") { AX.requestTrust(); AX.openSettings() }
                }
            }
            Text("Nötig für Fenster aller Apps (z. B. Chrome) und Finder-Tabs.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(captureAllowed ? "✓ Bildschirmaufnahme erlaubt" : "✗ Bildschirmaufnahme nicht erlaubt")
                Spacer()
                if !captureAllowed {
                    Button("Erlauben…") { WindowServer.requestCapturePermission(); WindowServer.openCaptureSettings() }
                }
            }
            Text("Für Fensterbilder in der Vorschau. Nach dem Erlauben magicos neu starten.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 420)
        .onReceive(timer) { _ in
            axTrusted = AX.isTrusted
            captureAllowed = WindowServer.canCapture
        }
    }
}

import ServiceManagement

/// Start at login via the system's login items (visible in System Settings → General → Login Items).
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            Log.write("login item → \(enabled) (status \(SMAppService.mainApp.status.rawValue))")
        } catch {
            Log.write("login item error: \(error)")
        }
    }

    /// Turned on once by default; after that the setting is the user's.
    static func enableOnFirstLaunch() {
        let key = "loginItemConfigured"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        set(enabled: true)
    }
}
