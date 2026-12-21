// Dock Minimize as a MacMod's plug-in: the app's own click watcher and settings, driven by
// MacMod's instead of the app's AppDelegate. Built by macmod/build_module.sh.

import Cocoa
import SwiftUI
import ApplicationServices

@MainActor
@objc(MMDockTool)
final class DockTool: NSObject, MacModPlugin {
    static let id = "dock"
    let toolID = DockTool.id
    let title = "Dock Minimize"
    let symbol = "dock.arrow.down.rectangle"
    let blurb = "Click the Dock icon of the app you're using to minimize it."
    let canStopLive = true

    private let minimizer = DockMinimizer()
    private let state = AppState()
    /// Not used for updates (MacMod's does those); the settings view just needs one.
    private let updater = Updater()
    private var started = false

    override init() {
        // Share settings with the stand-alone Dock Minimize app.
        AppDefaults.store = UserDefaults(suiteName: "local.dockminimize") ?? .standard
        super.init()
    }

    func attach(host: MacModHost) { ModHost.host = host }

    func start() {
        guard !started else { return }
        started = true
        Prefs.register()
        state.onPermissionChanged = { [weak self] granted in
            MainActor.assumeIsolated { if granted { self?.startWatching() } }
        }
        state.startMonitoring()
        minimizer.onDiagnostic = { [weak self] message in
            MainActor.assumeIsolated { self?.state.lastClick = message }
        }
        if AXIsProcessTrusted() {
            startWatching()
        } else {
            ModHost.openSettings(Self.id)
        }
    }

    func stop() {
        guard started else { return }
        started = false
        minimizer.stop()
        state.stopMonitoring()
        state.onPermissionChanged = nil
        state.isWatching = false
    }

    private func startWatching() {
        state.isWatching = minimizer.start()
    }

    var statusText: String {
        if !AXIsProcessTrusted() { return "Needs Accessibility permission" }
        if !minimizer.isRunning { return "Not running" }
        return AppDefaults.store.bool(forKey: Prefs.enabled) ? "Active" : "Paused"
    }

    var needsAttention: Bool { !AXIsProcessTrusted() }

    func buildMenu(_ menu: NSMenu) {
        state.refresh()
        menu.addItem(ModMenu.disabled(statusText))
        menu.addItem(.separator())
        let enabled = ModMenu.item("Minimize on Dock Click", target: self, action: #selector(toggleEnabled))
        enabled.state = AppDefaults.store.bool(forKey: Prefs.enabled) ? .on : .off
        menu.addItem(enabled)
    }

    @objc private func toggleEnabled() {
        let d = AppDefaults.store
        d.set(!d.bool(forKey: Prefs.enabled), forKey: Prefs.enabled)
    }

    func makeSettingsController() -> NSViewController {
        state.refresh()
        return NSHostingController(rootView: SettingsView(state: state, updater: updater, restart: { MainActor.assumeIsolated { ModHost.restart() } }, embedded: true))
    }
}
