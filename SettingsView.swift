// The Settings window: a permission guide when Accessibility access is missing, settings otherwise.

import SwiftUI
import ServiceManagement
import ApplicationServices

let accessibilitySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

// MARK: - Shared state

final class AppState: ObservableObject {
    @Published var hasAccessibility = AXIsProcessTrusted()
    @Published var isWatching = false
    @Published var lastClick = "No Dock icon clicks yet."
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var loginItemNeedsApproval = SMAppService.mainApp.status == .requiresApproval

    var onPermissionChanged: ((Bool) -> Void)?
    private var timer: Timer?

    func startMonitoring() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let trusted = AXIsProcessTrusted()
        if trusted != hasAccessibility {
            hasAccessibility = trusted
            onPermissionChanged?(trusted)
        }
        let status = SMAppService.mainApp.status
        if (status == .enabled) != launchAtLogin { launchAtLogin = status == .enabled }
        if (status == .requiresApproval) != loginItemNeedsApproval { loginItemNeedsApproval = status == .requiresApproval }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("DockMinimize: launch-at-login change failed: \(error)")
        }
        refresh()
    }
}

// MARK: - Root view

struct SettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var updater: Updater
    var restart: () -> Void
    /// Shown as a page in MacMod's Settings: no update header, login or menu bar rows (MacMod's has its own).
    var embedded = false

    var body: some View {
        Group {
            if state.hasAccessibility {
                SettingsForm(state: state, updater: updater, restart: restart, embedded: embedded)
            } else {
                PermissionGuide(updater: updater, restart: restart, embedded: embedded)
            }
        }
        .frame(width: embedded ? 520 : 500, height: embedded ? 560 : 680)
        .task { if !embedded { await updater.check() } }
    }
}

// MARK: - Header with version and update button

struct UpdateHeader: View {
    @ObservedObject var updater: Updater

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dock Minimize").font(.title2.bold())
                    Text("Version \(updater.currentVersion) (build \(updater.currentBuild))")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            switch updater.state {
            case .available(let remote):
                Button {
                    Task { await updater.install() }
                } label: {
                    Label("Update to \(remote.version)", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Text("Downloads, installs and reopens by itself. Your settings are kept.")
                    .font(.caption).foregroundStyle(.secondary)
            case .checking:
                bigStatus("Checking for updates…")
            case .downloading:
                bigStatus("Downloading update…")
            case .installing:
                bigStatus("Installing and reopening…")
            case .failed(let message):
                checkButton("Try Again")
                Text(message)
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            case .upToDate:
                checkButton("Check for Updates")
                Label("You're on the latest version.", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
            case .idle:
                checkButton("Check for Updates")
            }
        }
        .padding(.vertical, 4)
    }

    private func checkButton(_ title: String) -> some View {
        Button {
            Task { await updater.check() }
        } label: {
            Label(title, systemImage: "arrow.triangle.2.circlepath")
                .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
    }

    private func bigStatus(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
        }
        .frame(maxWidth: .infinity, minHeight: 28)
    }
}

// MARK: - Permission guide

struct PermissionGuide: View {
    @ObservedObject var updater: Updater
    var restart: () -> Void
    var embedded = false
    private var appName: String { AppDefaults.appName }
    @State private var showTroubleshooting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "hand.raised.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Allow Accessibility access")
                        .font(.title2.bold())
                    Text("\(appName) needs it to see which Dock icon you clicked and to minimize that app's windows. Nothing leaves your Mac.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                Step(number: 1, text: "Click **Open Accessibility Settings** below.")
                Step(number: 2, text: "Find **\(appName)** in the list and switch it **on**. You may need to enter your password.")
                Step(number: 3, text: "Not in the list? Click **+** at the bottom, choose **\(appName)** in Applications and click Open. You can also drag the app into the list (use **Show App in Finder**).")
                Step(number: 4, text: "Come back here. This window switches to the settings by itself once access is allowed.")
            }

            HStack {
                Button {
                    NSWorkspace.shared.open(accessibilitySettingsURL)
                } label: {
                    Label("Open Accessibility Settings", systemImage: "gearshape")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button("Show App in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
                .controlSize(.large)
            }

            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for permission…").foregroundStyle(.secondary)
            }

            DisclosureGroup("It's already switched on, but this still says waiting", isExpanded: $showTroubleshooting) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("This happens after installing a new version: macOS still remembers the old copy. Select **\(appName)** in the list, click **–** to remove it, then add it again with **+** and switch it on.")
                        .fixedSize(horizontal: false, vertical: true)
                    Text("If it still doesn't switch over, restart the app:")
                    Button("Restart \(appName)", action: restart)
                }
                .padding(.top, 6)
            }

            Spacer()
            if !embedded {
                Divider()
                UpdateHeader(updater: updater)
            }
        }
        .padding(28)
    }
}

struct Step: View {
    let number: Int
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.callout.bold())
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor))
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Settings

struct SettingsForm: View {
    @ObservedObject var state: AppState
    @ObservedObject var updater: Updater
    var restart: () -> Void
    var embedded = false

    @AppStorage(Prefs.enabled, store: AppDefaults.store) private var enabled = true
    @AppStorage(Prefs.showMenuBarIcon, store: AppDefaults.store) private var showMenuBarIcon = true
    @AppStorage(Prefs.action, store: AppDefaults.store) private var action = ClickAction.minimizeAll.rawValue
    @AppStorage(Prefs.modifierBypass, store: AppDefaults.store) private var modifierBypass = true

    var body: some View {
        Form {
            if !embedded {
                Section {
                    UpdateHeader(updater: updater)
                }
            }

            if embedded {
                Section {
                    Toggle("Enabled", isOn: $enabled)
                }
            } else {
            Section("General") {
                Toggle("Enabled", isOn: $enabled)
                Toggle("Launch at login", isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { state.setLaunchAtLogin($0) }
                ))
                if state.loginItemNeedsApproval {
                    Text("macOS needs you to allow this in System Settings › General › Login Items.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("Show icon in menu bar", isOn: $showMenuBarIcon)
                if !showMenuBarIcon {
                    Text("To get back to these settings, open Dock Minimize again from your Applications folder.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            }

            Section("When you click the active app's Dock icon") {
                Picker("Action", selection: $action) {
                    ForEach(ClickAction.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Toggle("Hold ⌘, ⌥, ⌃ or ⇧ while clicking for the normal Dock behavior", isOn: $modifierBypass)
            }

            Section("Permissions") {
                HStack {
                    Label("Accessibility", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Spacer()
                    Button("Open Settings") {
                        NSWorkspace.shared.open(accessibilitySettingsURL)
                    }
                }
                HStack {
                    if state.isWatching {
                        Label(enabled ? "Running" : "Paused", systemImage: enabled ? "bolt.circle.fill" : "pause.circle.fill")
                            .foregroundStyle(enabled ? .green : .secondary)
                    } else {
                        Label("Not running yet", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    if !state.isWatching {
                        Button("Restart \(AppDefaults.appName)", action: restart)
                    }
                }
            }

            Section("Last Dock click") {
                Text(state.lastClick)
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !embedded {
                Section {
                    HStack {
                        Spacer()
                        Button("Quit Dock Minimize") { NSApp.terminate(nil) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
