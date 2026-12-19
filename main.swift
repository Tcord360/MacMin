// DockMinimize — click the Dock icon of the app you're already using to minimize its windows.
//
// How it works:
//   1. An event tap watches left mouse clicks.
//   2. On mouse-down, the Accessibility API checks what's under the cursor.
//      If it's the Dock icon of the frontmost app, and that app has visible windows,
//      the click is swallowed and the app's windows are minimized.
//   3. Anything else passes through untouched. Clicking the icon again later
//      (when everything is minimized) behaves as normal and restores the app.
//
// Hold Cmd / Option / Control / Shift while clicking to get the normal Dock behavior.

import Cocoa
import ApplicationServices
import ServiceManagement

// MARK: - Accessibility helpers

func axAttr<T>(_ element: AXUIElement, _ attribute: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
    return value as? T
}

func normalizedPath(_ url: URL) -> String {
    url.standardizedFileURL.resolvingSymlinksInPath().path
}

// MARK: - The click watcher

final class DockMinimizer {
    var isEnabled = true
    private var tap: CFMachPort?
    private var swallowingClick = false
    private let systemWide = AXUIElementCreateSystemWide()

    var isRunning: Bool { tap != nil }

    func start() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<DockMinimizer>.fromOpaque(refcon).takeUnretainedValue()
            return me.handle(type: type, event: event)
        }

        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        tap = newTap
        AXUIElementSetMessagingTimeout(systemWide, 0.3)
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap = tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .leftMouseDown:
            swallowingClick = false
            if isEnabled && minimizeIfClickedOwnDockIcon(event) {
                swallowingClick = true
                return nil
            }
        case .leftMouseDragged:
            if swallowingClick { return nil }
        case .leftMouseUp:
            if swallowingClick {
                swallowingClick = false
                return nil
            }
        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }

    /// Returns true if the click was on the frontmost app's Dock icon and its windows are being minimized.
    private func minimizeIfClickedOwnDockIcon(_ event: CGEvent) -> Bool {
        let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        if !event.flags.intersection(modifiers).isEmpty { return false }

        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != getpid(),
              let dockPID = NSRunningApplication
                .runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        else { return false }

        // What's under the cursor?
        let location = event.location
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(location.x), Float(location.y), &hit) == .success,
              var element = hit
        else { return false }

        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid == dockPID else { return false }

        // Find the Dock item (the hit element itself, or a close ancestor).
        var dockItem: AXUIElement?
        for _ in 0..<3 {
            if (axAttr(element, kAXSubroleAttribute) as String?) == "AXApplicationDockItem" {
                dockItem = element
                break
            }
            guard let parent: AXUIElement = axAttr(element, kAXParentAttribute) else { break }
            element = parent
        }
        guard let item = dockItem, isDockItem(item, for: front) else { return false }

        // Only act if there is something to minimize; otherwise let the Dock do its normal thing.
        let windows = minimizableWindows(of: front.processIdentifier)
        guard !windows.isEmpty else { return false }

        // Do the actual minimizing after the event tap returns, so the tap never blocks.
        DispatchQueue.main.async {
            for window in windows {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            }
        }
        return true
    }

    private func isDockItem(_ item: AXUIElement, for app: NSRunningApplication) -> Bool {
        if let itemURL: URL = axAttr(item, kAXURLAttribute), let bundleURL = app.bundleURL {
            return normalizedPath(itemURL) == normalizedPath(bundleURL)
        }
        if let title: String = axAttr(item, kAXTitleAttribute), let name = app.localizedName {
            return title == name
        }
        return false
    }

    private func minimizableWindows(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let windows: [AXUIElement] = axAttr(app, kAXWindowsAttribute) else { return [] }
        return windows.filter { window in
            guard (axAttr(window, kAXSubroleAttribute) as String?) == kAXStandardWindowSubrole,
                  (axAttr(window, kAXMinimizedAttribute) as Bool?) != true
            else { return false }
            var settable: DarwinBoolean = false
            AXUIElementIsAttributeSettable(window, kAXMinimizedAttribute as CFString, &settable)
            return settable.boolValue
        }
    }
}

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate {
    let minimizer = DockMinimizer()
    var statusItem: NSStatusItem!
    var enabledItem: NSMenuItem!
    var loginItem: NSMenuItem!
    var statusLine: NSMenuItem!
    var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setUpMenu()

        // Ask for Accessibility access (shows the system prompt the first time).
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(options) {
            startWatching()
        } else {
            statusLine.title = "Waiting for Accessibility permission…"
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                if AXIsProcessTrusted() {
                    timer.invalidate()
                    self?.startWatching()
                }
            }
        }
    }

    func startWatching() {
        statusLine.title = minimizer.start()
            ? "Active"
            : "Couldn't start — check Accessibility permission"
    }

    func setUpMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "dock.arrow.down.rectangle",
                                   accessibilityDescription: "Dock Minimize")
        }

        let menu = NSMenu()
        statusLine = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        enabledItem = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
        enabledItem.target = self
        enabledItem.state = .on
        menu.addItem(enabledItem)

        loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Dock Minimize",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc func toggleEnabled() {
        minimizer.isEnabled.toggle()
        enabledItem.state = minimizer.isEnabled ? .on : .off
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("DockMinimize: launch-at-login change failed: \(error)")
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
