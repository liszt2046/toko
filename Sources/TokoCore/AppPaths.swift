import Foundation

/// Every location Toko reads or writes. Built from an environment
/// dictionary so tests can point the whole app at a temporary folder.
public struct AppPaths: Sendable, Equatable {
    public var home: URL
    /// Toko's own data folder.
    public var support: URL
    /// Claude Code's configuration folder, normally `~/.claude`.
    public var claudeConfig: URL

    public init(home: URL, support: URL, claudeConfig: URL) {
        self.home = home
        self.support = support
        self.claudeConfig = claudeConfig
    }

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        func directory(_ key: String) -> URL? {
            guard let value = environment[key], !value.isEmpty else { return nil }
            return URL(fileURLWithPath: value, isDirectory: true)
        }
        let home = directory("HOME") ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        self.home = home
        support = directory("TOKO_SUPPORT_DIR")
            ?? home.appendingPathComponent("Library/Application Support/Toko", isDirectory: true)
        claudeConfig = directory("CLAUDE_CONFIG_DIR")
            ?? home.appendingPathComponent(".claude", isDirectory: true)
    }

    public var snapshotFile: URL { support.appendingPathComponent("snapshot.json") }
    public var snapshotLock: URL { support.appendingPathComponent("snapshot.lock") }
    public var integrationFile: URL { support.appendingPathComponent("integration.json") }
    public var queryFolder: URL { support.appendingPathComponent("query", isDirectory: true) }
    public var integrationLock: URL { support.appendingPathComponent("integration.lock") }
    public var installedHelper: URL { support.appendingPathComponent("bin/toko-helper") }
    public var settingsFile: URL { claudeConfig.appendingPathComponent("settings.json") }
    public var projects: URL { claudeConfig.appendingPathComponent("projects", isDirectory: true) }
}
