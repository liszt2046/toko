import AppKit
import TokoCore

@main
@MainActor
enum TokoApp {
    private static let delegate = AppDelegate()

    static func main() {
        // For scripts/uninstall.sh: only the app itself can remove its login item.
        if CommandLine.arguments.contains("--remove-login-item") {
            try? LoginItemService.turnOff()
            return
        }
        let app = NSApplication.shared
        app.delegate = delegate // held weakly, so the constant above keeps it
        // Menu bar only. Info.plist says the same; this covers `swift run`.
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: StatusItemController?
    private var terminationSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Another copy, such as one in dist, would mean two robots.
        for other in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        where other != NSRunningApplication.current { other.terminate() }

        statusItem = StatusItemController(model: AppModel())
        NSApplication.shared.mainMenu = menuForShortcuts()

        // The install and uninstall scripts end Toko with a signal. Quit
        // properly then too, so that nothing it started keeps running.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { NSApplication.shared.terminate(nil) } }
        source.resume()
        terminationSignal = source
    }

    /// Opened again from Finder or Spotlight while it is already running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        statusItem?.showWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { ProcessRunner.stopAll() }

    /// Never seen, as there is no menu bar of our own, but it makes ⌘Q and ⌘W
    /// work while the panel is open, without opening the panel's menu first.
    private func menuForShortcuts() -> NSMenu {
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Toko", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let item = NSMenuItem()
        item.submenu = appMenu
        let menu = NSMenu()
        menu.addItem(item)
        return menu
    }
}
