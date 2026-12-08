import Foundation

/// Starting at login, through a LaunchAgent in ~/Library/LaunchAgents (macOS 12 has no
/// SMAppService). It opens the app with `--login`, which keeps the window hidden: the app
/// then lives in the menu bar.
enum LoginItem {
    static let label = "com.github.yorbott.humanmouse"
    static let argument = "--login"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    /// Whether this launch came from the login item.
    static var launchedAtLogin: Bool {
        CommandLine.arguments.contains(argument)
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try write()
        } else if isEnabled {
            try FileManager.default.removeItem(at: plistURL)
        }
    }

    /// Writes the agent for the app where it is now (also after the app was moved).
    /// launchd reads it at the next login; nothing is started now.
    static func write() throws {
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/usr/bin/open", "-g", "-a", Bundle.main.bundlePath, "--args", argument],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? Data(contentsOf: plistURL)) != data {
            try data.write(to: plistURL, options: .atomic)
        }
    }
}
