import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct ProcessResult: Equatable, Sendable {
    public var exitCode: Int32
    public var output: Data
}

public enum ProcessError: Error, Equatable {
    case timedOut, couldNotStart
    /// It ran, but ended without a usable answer.
    case failed(exitCode: Int32)
}

/// Runs another program and collects what it prints.
///
/// Each program gets a process group of its own. `claude` can be a script that
/// starts the real thing, and stopping only the script would leave the rest
/// running. Foundation's `Process` has no way to do this.
public enum ProcessRunner {
    /// Groups that are still running, so that quitting can stop them too.
    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var groups: Set<pid_t> = []
        func insert(_ group: pid_t) { lock.withLock { _ = groups.insert(group) } }
        func remove(_ group: pid_t) { lock.withLock { _ = groups.remove(group) } }
        func all() -> Set<pid_t> { lock.withLock { groups } }
    }

    private static let running = Running()

    /// For when Toko itself is about to end.
    public static func stopAll() {
        for group in running.all() { kill(-group, SIGTERM) }
    }

    static func run(
        _ executable: URL, _ arguments: [String], environment: [String: String],
        directory: URL? = nil, timeout: TimeInterval
    ) async throws -> ProcessResult {
        // Output goes to a file, not a pipe: a full pipe would block the
        // program, and a browser it opened could keep the pipe open after it
        // ends. The file has no name any more, so nothing is ever left behind.
        let output = try FileSupport.namelessFile()
        defer { close(output) }

        let group = try spawn(executable, arguments, environment: environment, directory: directory, output: output)
        running.insert(group)
        defer { running.remove(group) }

        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let exitCode = finished(group) {
                return ProcessResult(exitCode: exitCode, output: contents(of: output))
            }
            if Task.isCancelled || Date() > deadline {
                await stop(group)
                try Task.checkCancellation()
                throw ProcessError.timedOut
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    // MARK: Pieces

    private static func contents(of descriptor: Int32) -> Data {
        lseek(descriptor, 0, SEEK_SET)
        return (try? FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).readToEnd()) ?? Data()
    }

    private static func spawn(
        _ executable: URL, _ arguments: [String], environment: [String: String], directory: URL?, output: Int32
    ) throws -> pid_t {
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        #else
        var actions = posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }

        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        if let directory { posix_spawn_file_actions_addchdir_np(&actions, directory.path) }

        // Toko ignores SIGTERM in favor of a proper quit. The program must
        // not inherit that, or it couldn't be stopped. The threads that Swift
        // runs tasks on block most signals, and that would be inherited too.
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGTERM)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var blocked = sigset_t()
        sigemptyset(&blocked)
        posix_spawnattr_setsigmask(&attributes, &blocked)

        var flags = Int32(POSIX_SPAWN_SETPGROUP) | Int32(POSIX_SPAWN_SETSIGDEF) | Int32(POSIX_SPAWN_SETSIGMASK)
        #if canImport(Darwin)
        flags |= Int32(POSIX_SPAWN_CLOEXEC_DEFAULT) // pass on nothing but the three above
        #endif
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(flags))

        let words = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let variables = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for pointer in words + variables { free(pointer) } }

        var process: pid_t = 0
        guard posix_spawn(&process, executable.path, &actions, &attributes, words, variables) == 0, process > 1 else {
            throw ProcessError.couldNotStart
        }
        return process
    }

    /// The exit code once the program has ended. Like a shell, 128 and up mean
    /// that a signal ended it.
    private static func finished(_ process: pid_t) -> Int32? {
        var status: Int32 = 0
        let result = waitpid(process, &status, WNOHANG)
        if result == 0 { return nil }
        guard result == process else { return errno == EINTR ? nil : -1 }
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    private static func stop(_ group: pid_t) async {
        kill(-group, SIGTERM)
        // A detached task, because the current one may already be cancelled
        // and its sleeps would return at once.
        await Task.detached {
            var hasEnded = false
            for _ in 0..<20 {
                hasEnded = hasEnded || finished(group) != nil
                // Signal 0 only asks whether anyone in the group is left.
                if hasEnded, kill(-group, 0) != 0 { return }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            kill(-group, SIGKILL)
            while !hasEnded {
                hasEnded = finished(group) != nil
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }.value
    }
}
