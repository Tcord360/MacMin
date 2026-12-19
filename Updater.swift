// One-click updates from the GitHub release: check, download, replace this copy of the app, relaunch.
// Settings live in UserDefaults (keyed by bundle identifier), so they survive the swap.

import Cocoa

struct RemoteVersion: Decodable, Equatable {
    let version: String
    let build: Int
}

final class Updater: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(RemoteVersion)
        case downloading
        case installing
        case failed(String)
    }

    @Published var state: State = .idle

    private let releaseBase = "https://github.com/Tcord360/MacMin/releases/download/latest/"

    let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    let currentBuild = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") ?? 0

    private func set(_ newState: State) async {
        await MainActor.run { self.state = newState }
    }

    var availableVersion: RemoteVersion? {
        if case .available(let remote) = state { return remote }
        return nil
    }

    private func request(_ file: String) -> URLRequest {
        var request = URLRequest(url: URL(string: releaseBase + file)!)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 30
        return request
    }

    func check() async {
        switch state {
        case .checking, .downloading, .installing: return
        default: break
        }
        await set(.checking)
        do {
            let (data, response) = try await URLSession.shared.data(for: request("version.json"))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw UpdateError("GitHub didn't return version information.")
            }
            let remote = try JSONDecoder().decode(RemoteVersion.self, from: data)
            await set(remote.build > currentBuild ? .available(remote) : .upToDate)
        } catch {
            await set(.failed("Couldn't check for updates: \(error.localizedDescription)"))
        }
    }

    func install() async {
        let appURL = Bundle.main.bundleURL
        let parent = appURL.deletingLastPathComponent()

        if appURL.path.contains("/AppTranslocation/") {
            await set(.failed("Move Dock Minimize to your Applications folder first, open it from there, then update."))
            return
        }
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            await set(.failed("Dock Minimize can't write to \(parent.path). Move it to your Applications folder and try again."))
            return
        }

        await set(.downloading)
        do {
            let (downloaded, response) = try await URLSession.shared.download(for: request("DockMinimize-app.zip"))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw UpdateError("The download from GitHub failed.")
            }

            let work = FileManager.default.temporaryDirectory
                .appendingPathComponent("DockMinimizeUpdate-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let zip = work.appendingPathComponent("update.zip")
            try FileManager.default.moveItem(at: downloaded, to: zip)

            await set(.installing)
            try await Updater.run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])

            let newApp = work.appendingPathComponent("Dock Minimize.app")
            guard let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")),
                  (info["CFBundleIdentifier"] as? String) == Bundle.main.bundleIdentifier
            else { throw UpdateError("The downloaded update doesn't look like Dock Minimize.") }

            try await Updater.run("/usr/bin/codesign", ["--verify", "--deep", newApp.path])
            try? await Updater.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])

            // A small script waits for this copy to quit, swaps in the new one (restoring the old
            // one if anything fails), reopens the app and cleans up.
            let script = """
            while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
            rm -rf "$2.old"
            if mv "$2" "$2.old" && /usr/bin/ditto "$3" "$2"; then
                rm -rf "$2.old"
            else
                rm -rf "$2"; mv "$2.old" "$2"
            fi
            /usr/bin/open "$2"
            rm -rf "$4"
            """
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script, "dockminimize-update",
                                 String(getpid()), appURL.path, newApp.path, work.path]
            try process.run()
            await MainActor.run { NSApp.terminate(nil) }
        } catch {
            await set(.failed("Update failed: \(error.localizedDescription)"))
        }
    }

    static func run(_ tool: String, _ arguments: [String]) async throws {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw UpdateError("\((tool as NSString).lastPathComponent) failed (code \(process.terminationStatus)).")
            }
        }.value
    }
}

struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
