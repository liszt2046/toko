import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum FileSupport {
    public enum LockError: Error, Equatable { case busy }

    /// Half-written files that a killed process may leave behind start like this.
    static let temporaryPrefix = ".toko-tmp-"

    private static var lastError: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    /// Creates a folder only the current user can open.
    public static func makePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    /// Creates a file that must not exist yet. It has its final permissions
    /// from the start, so there is no moment when others can read it.
    static func create(_ url: URL, _ data: Data, mode: Int = 0o600) throws {
        let descriptor = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, mode_t(mode & 0o700))
        guard descriptor >= 0 else { throw lastError }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        do {
            defer { close(descriptor) }
            try file.write(contentsOf: data)
            guard fchmod(descriptor, mode_t(mode)) == 0, fsync(descriptor) == 0 else { throw lastError }
        } catch {
            unlink(url.path)
            throw error
        }
    }

    /// Opens a temporary file that has no name any more, so nothing is ever left
    /// behind. Programs started later don't get it unless it is handed to them.
    public static func namelessFile() throws -> Int32 {
        var template = Array((NSTemporaryDirectory() + "/toko.XXXXXX").utf8CString)
        let descriptor = mkstemp(&template)
        guard descriptor >= 0 else { throw lastError }
        unlink(template)
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        return descriptor
    }

    /// Whether this is an ordinary file, once links are followed. Merely opening
    /// anything else, such as a pipe or a terminal, can wait for ever.
    static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// Writes to a neighbouring temporary file, then renames it into place, so
    /// a reader never sees half a file. An existing file keeps its permissions
    /// and a symbolic link keeps pointing at its target.
    ///
    /// `check` runs just before the rename. If it returns false, nothing
    /// changes and neither does the result: false.
    @discardableResult
    static func atomicWrite(
        _ data: Data, to url: URL, defaultMode: Int = 0o600, ifStill check: () -> Bool = { true }
    ) throws -> Bool {
        let target = url.resolvingSymlinksInPath()
        let attributes = try? FileManager.default.attributesOfItem(atPath: target.path)
        let mode = (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? defaultMode
        let temporary = target.deletingLastPathComponent()
            .appendingPathComponent(temporaryPrefix + UUID().uuidString)

        try create(temporary, data, mode: mode)
        guard check() else {
            unlink(temporary.path)
            return false
        }
        guard rename(temporary.path, target.path) == 0 else {
            let error = lastError
            unlink(temporary.path)
            throw error
        }
        return true
    }

    /// Removes what killed processes left behind in one of Toko's folders.
    static func removeLeftovers(in folder: URL, olderThan age: TimeInterval = 3600) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for file in files where file.lastPathComponent.hasPrefix(temporaryPrefix) {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, Date().timeIntervalSince(modified) > age { unlink(file.path) }
        }
    }

    /// Runs `body` while holding an exclusive lock, so status lines from
    /// several Claude Code sessions don't overwrite each other.
    ///
    /// Gives up after `timeout`: missing one update is better than freezing
    /// every status line because one process is stuck.
    static func withLock<T>(_ url: URL, timeout: TimeInterval, _ body: () throws -> T) throws -> T {
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw lastError }
        defer { close(descriptor) }
        let deadline = Date().addingTimeInterval(timeout)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { throw lastError }
            guard Date() < deadline else { throw LockError.busy }
            usleep(10_000)
        }
        return try body()
    }
}
