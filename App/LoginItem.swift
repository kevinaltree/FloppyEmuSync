// Floppy Emu Sync · Copyright (c) 2026 Kevin Altree · SPDX-License-Identifier: MIT
import Foundation

/// Launch at Login via a per-user LaunchAgent that runs `open` on the app.
///
/// Apple's SMAppService refuses to register ad hoc signed apps ("Operation not
/// permitted"), and this app is ad hoc signed unless built with a Developer ID.
/// A LaunchAgent works for any app; macOS lists it under System Settings ›
/// General › Login Items. It's only read at login, so turning it on doesn't
/// start a second copy of the app now.
enum LoginItem {
    static let label = "local.floppyemu.sync.login"
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    static func enable() throws {
        let plist: [String: Any] = [
            "Label": label,
            // `open` launches the app like a normal double-click, so it isn't
            // tied to launchd; -g keeps it from stealing focus at login.
            "ProgramArguments": ["/usr/bin/open", "-g", Bundle.main.bundlePath],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: plistURL, options: .atomic)
    }

    static func disable() throws {
        // Unload it if launchd has it loaded (it is, after a login); ignore "not loaded".
        runTool("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
        if isEnabled { try FileManager.default.removeItem(at: plistURL) }
    }

    /// If the app has moved since Launch at Login was turned on, point the
    /// agent at its current location.
    static func refreshPathIfNeeded() {
        guard isEnabled,
              let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let args = plist["ProgramArguments"] as? [String],
              args.last != Bundle.main.bundlePath else { return }
        try? enable()
    }
}
