// The click watcher: swallows a click on the frontmost app's Dock icon and minimizes (or hides) that app.

import Cocoa
import ApplicationServices

// MARK: - Preferences

enum Prefs {
    static let enabled = "enabled"
    static let showMenuBarIcon = "showMenuBarIcon"
    static let action = "action"
    static let modifierBypass = "modifierBypass"

    static func register() {
        UserDefaults.standard.register(defaults: [
            enabled: true,
            showMenuBarIcon: true,
            action: ClickAction.minimizeAll.rawValue,
            modifierBypass: true,
        ])
    }

    static var currentAction: ClickAction {
        ClickAction(rawValue: UserDefaults.standard.string(forKey: action) ?? "") ?? .minimizeAll
    }
}

enum ClickAction: String, CaseIterable, Identifiable {
    case minimizeAll
    case minimizeFront
    case hide

    var id: String { rawValue }

    var title: String {
        switch self {
        case .minimizeAll: return "Minimize all of its windows"
        case .minimizeFront: return "Minimize only the front window"
        case .hide: return "Hide the app (like ⌘H)"
        }
    }
}

// MARK: - Accessibility helpers

func axAttr<T>(_ element: AXUIElement, _ attribute: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
    return value as? T
}

func normalizedPath(_ url: URL) -> String {
    url.standardizedFileURL.resolvingSymlinksInPath().path
}

// MARK: - Click watcher

final class DockMinimizer {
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
            if UserDefaults.standard.bool(forKey: Prefs.enabled) && actOnOwnDockIconClick(event) {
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

    /// Returns true if the click was on the frontmost app's Dock icon and we acted on it.
    private func actOnOwnDockIconClick(_ event: CGEvent) -> Bool {
        if UserDefaults.standard.bool(forKey: Prefs.modifierBypass) {
            let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
            if !event.flags.intersection(modifiers).isEmpty { return false }
        }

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

        // Only act if there is something visible; otherwise let the Dock do its normal thing.
        let windows = minimizableWindows(of: front.processIdentifier)
        guard !windows.isEmpty else { return false }

        let targets: [AXUIElement]
        switch Prefs.currentAction {
        case .hide:
            DispatchQueue.main.async { _ = front.hide() }
            return true
        case .minimizeAll:
            targets = windows
        case .minimizeFront:
            let appElement = AXUIElementCreateApplication(front.processIdentifier)
            if let focused: AXUIElement = axAttr(appElement, kAXFocusedWindowAttribute),
               windows.contains(where: { CFEqual($0, focused) }) {
                targets = [focused]
            } else {
                targets = [windows[0]]
            }
        }

        // Minimize after the event tap returns, so the tap never blocks.
        DispatchQueue.main.async {
            for window in targets {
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
