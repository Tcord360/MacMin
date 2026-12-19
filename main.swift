// Dock Minimize — click the Dock icon of the app you're already using to minimize its windows.
// App entry point, menu bar item and Settings window.

import Cocoa
import SwiftUI
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let minimizer = DockMinimizer()
    let state = AppState()
    var statusItem: NSStatusItem!
    var statusLine: NSMenuItem!
    var enabledItem: NSMenuItem!
    var settingsWindow: NSWindow?
    var defaultsObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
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

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.applyPrefs()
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
        let defaults = UserDefaults.standard
        statusItem.isVisible = defaults.bool(forKey: Prefs.showMenuBarIcon)
        enabledItem.state = defaults.bool(forKey: Prefs.enabled) ? .on : .off
        updateStatusLine()
    }

    // MARK: Menu bar

    func setUpMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = AppDelegate.menuBarIcon()
        }

        let menu = NSMenu()
        menu.delegate = self

        statusLine = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        enabledItem = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
        enabledItem.target = self
        menu.addItem(enabledItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Dock Minimize",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    /// A window dropping into the Dock, drawn as a template image so it matches the menu bar.
    static func menuBarIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.set()

            // Window with a filled title bar
            let windowRect = NSRect(x: 3, y: 1.75, width: 12, height: 8.5)
            let window = NSBezierPath(roundedRect: windowRect, xRadius: 2, yRadius: 2)
            window.lineWidth = 1.5
            window.stroke()
            NSGraphicsContext.saveGraphicsState()
            window.addClip()
            NSBezierPath.fill(NSRect(x: windowRect.minX, y: windowRect.minY, width: windowRect.width, height: 2.75))
            NSGraphicsContext.restoreGraphicsState()

            // Arrow down into the Dock
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 6.25, y: 11.75))
            arrow.line(to: NSPoint(x: 11.75, y: 11.75))
            arrow.line(to: NSPoint(x: 9, y: 14.5))
            arrow.close()
            arrow.fill()

            // Dock bar
            NSBezierPath(roundedRect: NSRect(x: 1.5, y: 15.25, width: 15, height: 2), xRadius: 1, yRadius: 1).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Dock Minimize"
        return image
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
            let view = SettingsView(state: state, restart: { [weak self] in self?.restart() })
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
