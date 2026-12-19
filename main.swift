// Dock Minimize — click the Dock icon of the app you're already using to minimize its windows.
// App entry point, menu bar item and Settings window.

import Cocoa
import SwiftUI
import ApplicationServices
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let minimizer = DockMinimizer()
    let state = AppState()
    let updater = Updater()
    var updateItem: NSMenuItem!
    var updateObserver: Any?
    var statusItem: NSStatusItem?
    var menu: NSMenu!
    private var lastShowIcon: Bool?
    private var lastEnabled: Bool?
    var statusLine: NSMenuItem!
    var enabledItem: NSMenuItem!
    var settingsWindow: NSWindow?
    var defaultsObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if handOffToOtherInstance() { return }
        Prefs.register()
        setUpMenu()

        state.onPermissionChanged = { [weak self] granted in
            if granted { self?.startWatching() }
            self?.updateStatusLine()
        }
        state.startMonitoring()
        minimizer.onDiagnostic = { [weak self] message in
            self?.state.lastClick = message
        }

        if AXIsProcessTrusted() {
            startWatching()
        } else {
            showSettings()
        }

        updateObserver = updater.$state.sink { [weak self] newState in
            guard let item = self?.updateItem else { return }
            if case .available(let remote) = newState {
                item.title = "Update to \(remote.version) available…"
                item.isHidden = false
            } else {
                item.isHidden = true
            }
        }
        Task { await updater.check() }

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Apply after the current change (e.g. a SwiftUI toggle) has finished.
            DispatchQueue.main.async { self?.applyPrefs() }
        }
        applyPrefs()
    }

    /// Opening the app again (e.g. from Applications) while it's running shows Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func startWatching() {
        state.isWatching = minimizer.start()
        updateStatusLine()
    }

    func applyPrefs() {
        // Only react to the values we care about, and only when they actually change.
        let defaults = UserDefaults.standard
        let showIcon = defaults.bool(forKey: Prefs.showMenuBarIcon)
        if showIcon != lastShowIcon {
            lastShowIcon = showIcon
            setStatusItemShown(showIcon)
        }
        let enabled = defaults.bool(forKey: Prefs.enabled)
        if enabled != lastEnabled {
            lastEnabled = enabled
            enabledItem.state = enabled ? .on : .off
        }
        updateStatusLine()
    }

    /// Adds or removes the menu bar icon (rather than toggling its visibility in place).
    func setStatusItemShown(_ shown: Bool) {
        if shown {
            guard statusItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.autosaveName = "DockMinimizeMenuIcon"
            item.isVisible = true
            item.button?.image = NSImage(systemSymbolName: "dock.arrow.down.rectangle",
                                         accessibilityDescription: "Dock Minimize")
            item.menu = menu
            statusItem = item
        } else if let item = statusItem {
            statusItem = nil
            NSStatusBar.system.removeStatusItem(item)
        }
    }

    /// If another copy of Dock Minimize is already running, the newest build keeps running.
    /// Returns true if this copy is quitting.
    func handOffToOtherInstance() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != getpid() }
        guard let other = others.first else { return false }

        func build(of url: URL?) -> Int {
            guard let url = url,
                  let value = Bundle(url: url)?.infoDictionary?["CFBundleVersion"] as? String else { return 0 }
            return Int(value) ?? 0
        }
        let myBuild = build(of: Bundle.main.bundleURL)

        if build(of: other.bundleURL) < myBuild {
            // The other copy is older: ask it to quit and carry on.
            others.forEach { $0.terminate() }
            return false
        }

        // The other copy is the same or newer: bring up its Settings and quit this one.
        if let url = other.bundleURL {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        } else {
            NSApp.terminate(nil)
        }
        return true
    }

    // MARK: Menu bar

    func setUpMenu() {
        menu = NSMenu()
        menu.delegate = self

        statusLine = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        enabledItem = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
        enabledItem.target = self
        menu.addItem(enabledItem)

        updateItem = NSMenuItem(title: "Update available…", action: #selector(openSettings), keyEquivalent: "")
        updateItem.target = self
        updateItem.isHidden = true
        menu.addItem(updateItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Dock Minimize",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    func menuWillOpen(_ menu: NSMenu) {
        state.refresh()
        updateStatusLine()
    }

    func updateStatusLine() {
        guard statusLine != nil else { return }
        if !AXIsProcessTrusted() {
            statusLine.title = "Needs Accessibility permission — open Settings"
        } else if !minimizer.isRunning {
            statusLine.title = "Not running — open Settings"
        } else {
            statusLine.title = UserDefaults.standard.bool(forKey: Prefs.enabled) ? "Active" : "Paused"
        }
    }

    @objc func toggleEnabled() {
        let defaults = UserDefaults.standard
        defaults.set(!defaults.bool(forKey: Prefs.enabled), forKey: Prefs.enabled)
    }

    @objc func openSettings() {
        showSettings()
    }

    // MARK: Settings window

    func showSettings() {
        if settingsWindow == nil {
            let view = SettingsView(state: state, updater: updater, restart: { [weak self] in self?.restart() })
            let host = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: host)
            window.title = "Dock Minimize Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        state.refresh()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func restart() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? process.run()
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
