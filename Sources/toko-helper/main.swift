import Foundation
import TokoCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

let paths = AppPaths()
let integration = StatusLineIntegration(paths: paths)

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("toko-helper: \(message)\n".utf8))
    exit(1)
}

/// Replaces this process with the status line the person had before, giving it
/// the same input. Its output, exit code and cancellation then work as if
/// Toko weren't there.
func handOver(to command: String, input: Data) -> Never {
    if let descriptor = try? FileSupport.namelessFile() {
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        try? file.write(contentsOf: input)
        lseek(descriptor, 0, SEEK_SET)
        dup2(descriptor, STDIN_FILENO)
        // Otherwise lost if it already was number 0, as nothing is copied then.
        _ = fcntl(STDIN_FILENO, F_SETFD, 0)
    }
    let words = ["/bin/sh", "-c", command]
    let arguments: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
    execv("/bin/sh", arguments)
    exit(127)
}

/// Set while the earlier status line runs. If that is a script which calls
/// this helper itself, the two would otherwise start each other forever.
let chainMarker = "TOKO_CHAINED"

/// Never fails: a problem in Toko must not break anyone's status line.
func runStatusLine() -> Never {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    let store = SnapshotStore(paths: paths)
    if let payload = try? StatusLinePayload.decode(input) { try? store.record(payload) }
    if getenv(chainMarker) == nil, let original = integration.originalCommand {
        setenv(chainMarker, "1", 1)
        handOver(to: original, input: input)
    }
    print(Presenter(language: .english).statusLine(store.load(), now: Date()))
    exit(0)
}

switch CommandLine.arguments.dropFirst().first {
case "statusline":
    runStatusLine()
case "enable":
    do {
        let own = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        try integration.enable(helper: own)
        print("enabled")
    } catch { fail("could not enable: \(error)") }
case "disable":
    do {
        switch try integration.disable() {
        case .restored: print("restored")
        case .notEnabled: print("not enabled")
        case .leftUserChange: print("status line was changed since; left as is")
        case .removedOriginalUnknown: print("removed; the earlier status line is unknown")
        case .stillUsesHelper:
            print("the current status line runs toko-helper itself")
            exit(3)
        }
    } catch { fail("could not restore the status line: \(error)") }
case "status":
    print(integration.isEnabled ? "enabled" : "not enabled")
case "settings-path":
    print(integration.settingsPath)
default:
    print("usage: toko-helper statusline | enable | disable | status | settings-path")
    exit(64)
}
