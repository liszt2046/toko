import Foundation
import Testing
@testable import TokoCore

final class IntegrationSettingsTests {
    private let root: URL
    private let paths: AppPaths
    private let helper: URL
    private var integration: StatusLineIntegration { StatusLineIntegration(paths: paths) }

    init() throws {
        // A space and a quote, as real folder names can have.
        root = FileManager.default.temporaryDirectory.appendingPathComponent("it's a test \(UUID().uuidString)")
        paths = AppPaths(environment: ["HOME": root.path])
        try FileManager.default.createDirectory(at: paths.claudeConfig, withIntermediateDirectories: true)
        helper = root.appendingPathComponent("helper")
        try Data("#!/bin/sh\n".utf8).write(to: helper)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func write(_ text: String) throws { try Data(text.utf8).write(to: paths.settingsFile) }
    private func settings() throws -> String { try String(contentsOf: paths.settingsFile, encoding: .utf8) }
    private func statusLine() throws -> [String: Any]? {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: paths.settingsFile)) as? [String: Any]
        return object?["statusLine"] as? [String: Any]
    }

    @Test func roundTripRestoresExactBytes() throws {
        let original = "{\n  \"model\": \"opus\",\n  \"statusLine\": { \"type\": \"command\", \"command\": \"~/s.sh\", \"padding\": 2 },\n  \"env\": {}\n}\n"
        try write(original)
        try integration.enable(helper: helper)
        #expect(integration.isEnabled)
        #expect(integration.originalCommand == "~/s.sh")
        #expect(try (statusLine()?["padding"] as? Int) == 2)
        #expect(try integration.disable() == .restored)
        #expect(try settings() == original)
        #expect(!integration.isEnabled)
    }

    @Test func backsUpBeforeChanging() throws {
        try write("{\"model\":\"opus\"}")
        try integration.enable(helper: helper, now: date(42))
        let backup = paths.claudeConfig.appendingPathComponent("settings.json.toko-backup-42")
        #expect(try String(contentsOf: backup, encoding: .utf8) == "{\"model\":\"opus\"}")
    }

    @Test func keepsSettingsChangedAfterwards() throws {
        try write("{\"a\": 1}")
        try integration.enable(helper: helper)
        try write(try settings().replacingOccurrences(of: "\"a\": 1", with: "\"a\": 2, \"b\": 3"))
        try integration.disable()
        #expect(try settings() == "{\"a\": 2, \"b\": 3}")
    }

    @Test func leavesAStatusLineSomeoneElseSetLater() throws {
        try write("{}")
        try integration.enable(helper: helper)
        let changed = "{\"statusLine\":{\"type\":\"command\",\"command\":\"other\"}}"
        try write(changed)
        #expect(!integration.isEnabled)
        #expect(try integration.disable() == .leftUserChange)
        #expect(try settings() == changed)
    }

    @Test func createsAndRemovesMissingSettings() throws {
        try integration.enable(helper: helper)
        #expect(integration.isEnabled)
        try integration.disable()
        #expect(!FileManager.default.fileExists(atPath: paths.settingsFile.path))
    }

    @Test func invalidSettingsAreNeverTouched() throws {
        try write("{ broken")
        #expect(throws: (any Error).self) { try integration.enable(helper: helper) }
        #expect(try settings() == "{ broken")
        #expect(!integration.isEnabled)
    }

    @Test func enablingTwiceKeepsTheFirstOriginal() throws {
        try write("{\"statusLine\":{\"type\":\"command\",\"command\":\"mine\"}}")
        try integration.enable(helper: helper)
        try integration.enable(helper: helper)
        #expect(integration.originalCommand == "mine")
    }

    /// Having had no status line is not the same as not knowing.
    @Test func disconnectingKnowsThatThereWasNoStatusLine() throws {
        for original in ["{}", "{\"a\":1}"] {
            try write(original)
            try integration.enable(helper: helper)
            #expect(try integration.disable() == .restored)
            #expect(try settings() == original)
        }
    }

    @Test func lostRecordNeverChainsToItselfAndCanBeCleaned() throws {
        try write("{\"a\":1}")
        try integration.enable(helper: helper)
        try FileManager.default.removeItem(at: paths.integrationFile)
        try integration.enable(helper: helper)
        #expect(integration.originalCommand == nil)
        try FileManager.default.removeItem(at: paths.integrationFile)
        #expect(try integration.disable() == .restored)
        #expect(try settings() == "{\"a\":1}")
    }

    @Test func keepsSymbolicLinkAndPermissions() throws {
        let real = root.appendingPathComponent("dotfiles.json")
        try Data("{}".utf8).write(to: real)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: real.path)
        try FileManager.default.createSymbolicLink(at: paths.settingsFile, withDestinationURL: real)
        try integration.enable(helper: helper)
        #expect(throws: Never.self) { try FileManager.default.destinationOfSymbolicLink(atPath: paths.settingsFile.path) }
        #expect(try String(contentsOf: real, encoding: .utf8).contains("toko-helper"))
        let mode = try FileManager.default.attributesOfItem(atPath: real.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o640)
    }

    private func backups() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: paths.claudeConfig, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("toko-backup") }
    }

    @Test func aDamagedRecordIsMadeGoodFromTheBackup() throws {
        let original = "{\"statusLine\":{\"type\":\"command\",\"command\":\"precious\"},\"a\":1}"
        try write(original)
        try integration.enable(helper: helper, now: date(99))
        try Data("damaged".utf8).write(to: paths.integrationFile)
        #expect(try integration.disable() == .restored)
        #expect(try settings() == original)

        // And when connecting again, the earlier one still gets drawn.
        try integration.enable(helper: helper, now: date(100))
        try Data("damaged".utf8).write(to: paths.integrationFile)
        try integration.enable(helper: helper, now: date(101))
        #expect(integration.originalCommand == "precious")
    }

    @Test func saysSoWhenTheOriginalCannotBeKnown() throws {
        try write("{\"statusLine\":{\"type\":\"command\",\"command\":\"precious\"}}")
        try integration.enable(helper: helper)
        for backup in try backups() { try FileManager.default.removeItem(at: backup) }
        try FileManager.default.removeItem(at: paths.integrationFile)
        #expect(try integration.disable() == .removedOriginalUnknown)
        #expect(try settings() == "{}")
    }

    @Test func backupsArePrivateAndDoNotPileUp() throws {
        func connectAndDisconnect() throws {
            try integration.enable(helper: helper, now: date(42))
            try integration.disable()
        }
        try write("{\"a\":1}")
        for _ in 0..<3 { try connectAndDisconnect() }
        #expect(try backups().count == 1)

        // Another status line isn't in that backup, so it gets its own, even
        // in the same second.
        try write("{\"a\":1,\"statusLine\":{\"type\":\"command\",\"command\":\"new\"}}")
        for _ in 0..<3 { try connectAndDisconnect() }
        #expect(try backups().count == 2)
        for backup in try backups() {
            let mode = try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o600)
        }
    }

    @Test func aChangeMadeInTheMeantimeIsNotOverwritten() throws {
        try write("old")
        let written = try FileSupport.atomicWrite(Data("mine".utf8), to: paths.settingsFile) {
            try? Data("theirs".utf8).write(to: paths.settingsFile)
            return (try? settings()) == "old"
        }
        #expect(!written)
        #expect(try settings() == "theirs")
        let files = try FileManager.default.contentsOfDirectory(atPath: paths.claudeConfig.path)
        #expect(files == ["settings.json"])
    }

    @Test func refusesALinkToAMissingFile() throws {
        let missing = root.appendingPathComponent("not mounted/settings.json")
        try FileManager.default.createSymbolicLink(at: paths.settingsFile, withDestinationURL: missing)
        #expect(throws: StatusLineIntegration.IntegrationError.unreadableSettings(paths.settingsFile.path)) {
            try integration.enable(helper: helper)
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: paths.settingsFile.path) == missing.path)
    }

    @Test func movingToAnotherSettingsFolderTidiesTheFirst() throws {
        try write("{\"a\":1}")
        try integration.enable(helper: helper)
        var second = paths
        second.claudeConfig = root.appendingPathComponent("other")
        let moved = StatusLineIntegration(paths: second)
        #expect(!moved.isEnabled)
        try moved.enable(helper: helper)
        #expect(moved.isEnabled)
        #expect(moved.settingsPath == second.settingsFile.path)
        #expect(try settings() == "{\"a\":1}")
    }

    @Test func noticesWhenSomeonesOwnScriptUsesTheHelper() throws {
        try write("{}")
        try integration.enable(helper: helper)
        try Data("toko-helper statusline".utf8).write(to: root.appendingPathComponent("s.sh"))
        for command in ["toko-helper statusline | cat", "$HOME/s.sh -x", "sh '~/s.sh'"] {
            let raw = String(decoding: try JSONEncoder().encode(command), as: UTF8.self)
            try write("{\"statusLine\":{\"type\":\"command\",\"command\":\(raw)}}")
            #expect(try integration.disable() == .stillUsesHelper)
        }
    }

    @Test func aStuckProcessDoesNotBlockTheOthers() throws {
        try FileSupport.makePrivateDirectory(paths.support)
        let store = SnapshotStore(paths: paths)
        func waiting(_ body: () throws -> Void) -> TimeInterval {
            let started = Date()
            #expect(throws: FileSupport.LockError.busy) { try body() }
            return Date().timeIntervalSince(started)
        }
        try FileSupport.withLock(paths.snapshotLock, timeout: 1) {
            let payload = try StatusLinePayload.decode(Data("{}".utf8))
            #expect(waiting { try store.record(payload) } < 1.5)
            // An answer that was paid for is worth waiting for a little longer.
            #expect(waiting { try store.record([:]) } >= 1.9)
        }
    }

    @Test func aStatusLineThatNamesAPipeDoesNotHangDisconnecting() async throws {
        let pipe = root.appendingPathComponent("pipe")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        #expect(!FileSupport.isRegularFile(pipe.path))
        #expect(!FileSupport.isRegularFile("/dev/null"))
        #expect(!FileSupport.isRegularFile(root.path))
        #expect(FileSupport.isRegularFile(helper.path))

        try write("{}")
        try integration.enable(helper: helper)
        try write("{\"statusLine\":{\"type\":\"command\",\"command\":\"jq . $HOME/pipe\"}}")
        // Should it hang again, opening the pipe for writing lets it go on, so
        // that this test fails instead of never ending.
        let rescue = Task.detached {
            try await Task.sleep(for: .seconds(5))
            let descriptor = open(pipe.path, O_WRONLY | O_NONBLOCK)
            if descriptor >= 0 { close(descriptor) }
        }
        let started = Date()
        #expect(try integration.disable() == .leftUserChange)
        #expect(Date().timeIntervalSince(started) < 4)
        rescue.cancel()
    }

    @Test func cleansUpAfterKilledProcesses() throws {
        try FileSupport.makePrivateDirectory(paths.support)
        let old = paths.support.appendingPathComponent(FileSupport.temporaryPrefix + "old")
        let new = paths.support.appendingPathComponent(FileSupport.temporaryPrefix + "new")
        for file in [old, new] { try Data().write(to: file) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: old.path)
        try integration.installHelper(from: helper)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: new.path))
    }

    @Test func missingHelperChangesNothing() throws {
        try write("{}")
        #expect(throws: (any Error).self) { try integration.enable(helper: root.appendingPathComponent("nope")) }
        #expect(try settings() == "{}")
    }
}
