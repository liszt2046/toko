import Foundation

/// Connects Toko to Claude Code's status line, and disconnects it again.
public struct StatusLineIntegration: Sendable {
    /// Remembered so that disconnecting can put things back.
    struct Record: Codable, Equatable {
        var settingsPath: String
        /// The previous `statusLine` value, exactly as it was written.
        var originalValue: String?
        var originalCommand: String?
        var settingsExisted: Bool
    }

    /// The `statusLine` from before Toko. `known(nil)` means there was none.
    private enum Original: Equatable {
        case known(String?)
        case unknown
    }

    public enum DisableResult: Equatable, Sendable {
        case notEnabled
        case restored
        /// Toko's entry is gone, but what was there before is not known.
        case removedOriginalUnknown
        /// The status line was changed by someone else afterwards, so it was left alone.
        case leftUserChange
        /// The same, and it runs Toko's helper, which therefore has to stay.
        case stillUsesHelper
    }

    public enum IntegrationError: Error, Equatable {
        case unreadableSettings(String)
        case settingsKeepChanging(String)
        case missingHelper(String)
    }

    let paths: AppPaths
    public init(paths: AppPaths) { self.paths = paths }

    public static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    var command: String { Self.shellQuoted(paths.installedHelper.path) + " statusline" }

    // MARK: State

    /// Whether the settings Claude Code uses now point at Toko.
    public var isEnabled: Bool {
        guard let record = loadRecord(), isCurrent(record) else { return false }
        return Self.command(in: try? editor(at: paths.settingsFile).rawValue("statusLine")) == command
    }

    /// The status line that was there before Toko, which still gets drawn.
    public var originalCommand: String? {
        guard let original = loadRecord()?.originalCommand, original != command else { return nil }
        return original
    }

    /// The settings file that was changed, or that would be.
    public var settingsPath: String { loadRecord()?.settingsPath ?? paths.settingsFile.path }

    // MARK: Changes

    /// Backs up the settings, then points `statusLine` at Toko's helper.
    public func enable(helper: URL, now: Date = Date()) throws {
        try installHelper(from: helper)
        try locked {
            if isEnabled { return }
            // Claude Code moved to another settings folder: leave the old one tidy.
            if let record = loadRecord(), !isCurrent(record) { _ = try disableLocked() }
            try FileManager.default.createDirectory(at: paths.claudeConfig, withIntermediateDirectories: true)

            for _ in 0..<5 where try enableOnce(now: now) { return }
            throw IntegrationError.settingsKeepChanging(paths.settingsFile.path)
        }
    }

    /// Returns false if the settings changed meanwhile; nothing is changed then.
    private func enableOnce(now: Date) throws -> Bool {
        let settings = paths.settingsFile
        let before = try read(settings)
        var editor = try before.map { try parse($0, at: settings) } ?? JSONObjectEditor(Data("{}\n".utf8))

        var original = try editor.rawValue("statusLine")
        if Self.command(in: original) == command {
            // Ours already, but the record was lost. Never chain to ourselves.
            if case .known(let value) = originalFromBackups(of: settings) { original = value } else { original = nil }
        }

        var value = original.flatMap(Self.object) ?? [:]
        value["type"] = "command"
        value["command"] = command
        let encoded = try JSONSerialization.data(
            withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]
        )
        try editor.set("statusLine", raw: String(decoding: encoded, as: UTF8.self))

        // One backup is enough, for as long as it knows the same status line.
        let isBackedUp = originalFromBackups(of: settings) == .known(original)
        // Made from the same bytes that were edited.
        let backup = isBackedUp ? nil : try before.map { try writeBackup($0, of: settings, now: now) }
        // The record goes first: if the next write fails, nothing has changed yet.
        let record = Record(
            settingsPath: settings.path, originalValue: original,
            originalCommand: Self.command(in: original),
            settingsExisted: before != nil
        )
        try FileSupport.atomicWrite(JSONEncoder().encode(record), to: paths.integrationFile)
        let written = try FileSupport.atomicWrite(editor.data, to: settings) { (try? read(settings)) == .some(before) }
        if !written {
            if let backup { try? FileManager.default.removeItem(at: backup) }
            try forgetRecord()
        }
        return written
    }

    /// Restores only the `statusLine` entry. Settings changed since then stay.
    @discardableResult
    public func disable() throws -> DisableResult {
        // Nothing was ever set up, so there is no folder to lock either.
        guard FileManager.default.fileExists(atPath: paths.support.path) || orphanedSettings else { return .notEnabled }
        return try locked { try disableLocked() }
    }

    private func disableLocked() throws -> DisableResult {
        for _ in 0..<5 {
            if let result = try disableOnce() { return result }
        }
        throw IntegrationError.settingsKeepChanging(settingsPath)
    }

    /// Returns nil if the settings changed meanwhile; nothing is changed then.
    private func disableOnce() throws -> DisableResult? {
        let record = loadRecord()
        let settings = record.map { URL(fileURLWithPath: $0.settingsPath) } ?? paths.settingsFile
        guard let before = try read(settings) else {
            try forgetRecord()
            return .notEnabled
        }

        var editor = try parse(before, at: settings)
        let current = Self.command(in: try editor.rawValue("statusLine"))
        guard current == command else {
            if let current, usesHelper(current) { return .stillUsesHelper }
            try forgetRecord()
            return record == nil ? .notEnabled : .leftUserChange
        }

        // Without a readable record, a backup still knows what was there. Spelled
        // out, as "there was none" and "nobody knows" are both a kind of nil.
        let original: Original
        if let record {
            original = .known(record.originalValue)
        } else {
            original = originalFromBackups(of: settings)
        }
        if case .known(let value?) = original {
            try editor.set("statusLine", raw: value)
        } else {
            try editor.remove("statusLine")
        }

        if editor.isEmpty, record?.settingsExisted == false {
            guard try read(settings) == before else { return nil }
            try FileManager.default.removeItem(at: settings)
        } else {
            let written = try FileSupport.atomicWrite(editor.data, to: settings) { (try? read(settings)) == .some(before) }
            guard written else { return nil }
        }
        try forgetRecord()
        return original == .unknown ? .removedOriginalUnknown : .restored
    }

    /// Copies the helper out of the app bundle, so moving the app or updating
    /// it can't break the status line.
    public func installHelper(from source: URL) throws {
        let target = paths.installedHelper
        guard let data = try? Data(contentsOf: source), !data.isEmpty else {
            throw IntegrationError.missingHelper(source.path)
        }
        try FileSupport.makePrivateDirectory(paths.support)
        try FileSupport.makePrivateDirectory(target.deletingLastPathComponent())
        FileSupport.removeLeftovers(in: paths.support)
        FileSupport.removeLeftovers(in: target.deletingLastPathComponent())
        if (try? Data(contentsOf: target)) != data {
            try FileSupport.atomicWrite(data, to: target, defaultMode: 0o755)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
    }

    // MARK: Pieces

    private func locked<T>(_ body: () throws -> T) throws -> T {
        try FileSupport.makePrivateDirectory(paths.support)
        return try FileSupport.withLock(paths.integrationLock, timeout: 5, body)
    }

    private func isCurrent(_ record: Record) -> Bool {
        URL(fileURLWithPath: record.settingsPath).resolvingSymlinksInPath().path
            == paths.settingsFile.resolvingSymlinksInPath().path
    }

    private func loadRecord() -> Record? {
        guard let data = try? Data(contentsOf: paths.integrationFile) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    private func forgetRecord() throws {
        guard FileManager.default.fileExists(atPath: paths.integrationFile.path) else { return }
        try FileManager.default.removeItem(at: paths.integrationFile)
    }

    /// The settings still point at Toko although its folder is gone.
    private var orphanedSettings: Bool {
        Self.command(in: try? editor(at: paths.settingsFile).rawValue("statusLine")) == command
    }

    /// Whether a status line someone wrote themselves runs Toko's helper,
    /// directly or in a script that it names.
    private func usesHelper(_ command: String) -> Bool {
        let name = paths.installedHelper.lastPathComponent
        if command.contains(name) { return true }
        return command.components(separatedBy: CharacterSet(charactersIn: " \t\n\"';|&()<>")).contains { word in
            let path = word.replacingOccurrences(of: "${HOME}", with: paths.home.path)
                .replacingOccurrences(of: "$HOME", with: paths.home.path)
                .replacingOccurrences(of: "~/", with: paths.home.path + "/", options: .anchored)
            guard path.hasPrefix("/"), FileSupport.isRegularFile(path), let file = FileHandle(forReadingAtPath: path) else { return false }
            defer { try? file.close() }
            let start = (try? file.read(upToCount: 1 << 20)) ?? Data()
            return start.range(of: Data(name.utf8)) != nil
        }
    }

    // MARK: Backups

    private static let backupMarker = "settings.json.toko-backup-"

    private func writeBackup(_ data: Data, of settings: URL, now: Date) throws -> URL {
        let base = settings.deletingLastPathComponent()
            .appendingPathComponent(Self.backupMarker + "\(Int(now.timeIntervalSince1970))").path
        for attempt in 0..<100 {
            let url = URL(fileURLWithPath: attempt == 0 ? base : "\(base)-\(attempt)")
            do {
                try FileSupport.create(url, data)
                return url
            } catch let error as POSIXError where error.code == .EEXIST {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// The `statusLine` in the newest backup that isn't Toko's own.
    private func originalFromBackups(of settings: URL) -> Original {
        let folder = settings.deletingLastPathComponent()
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix(Self.backupMarker) }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        for name in names {
            guard let editor = try? editor(at: folder.appendingPathComponent(name)) else { continue }
            let value: String?
            do { value = try editor.rawValue("statusLine") } catch { continue }
            if Self.command(in: value) != command { return .known(value) }
        }
        return .unknown
    }

    // MARK: Reading

    /// Nil if there is no file. A link to a missing file is an error: writing
    /// would replace the link itself.
    private func read(_ url: URL) throws -> Data? {
        let files = FileManager.default
        if !files.fileExists(atPath: url.path) {
            guard (try? files.destinationOfSymbolicLink(atPath: url.path)) == nil else {
                throw IntegrationError.unreadableSettings(url.path)
            }
            return nil
        }
        do { return try Data(contentsOf: url) }
        catch { throw IntegrationError.unreadableSettings(url.path) }
    }

    private func parse(_ data: Data, at url: URL) throws -> JSONObjectEditor {
        do { return try JSONObjectEditor(data) }
        catch { throw IntegrationError.unreadableSettings(url.path) }
    }

    private func editor(at url: URL) throws -> JSONObjectEditor {
        guard let data = try read(url) else { throw IntegrationError.unreadableSettings(url.path) }
        return try parse(data, at: url)
    }

    private static func object(_ raw: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
    }

    private static func command(in raw: String??) -> String? {
        guard let raw = raw ?? nil else { return nil }
        return object(raw)?["command"] as? String
    }
}
