import AppKit
import SwiftUI

/// The ⋯ button. macOS spends the first click in a window without the keyboard
/// focus on giving it that focus, so a plain button or SwiftUI's `Menu` could
/// take two clicks to open. This one sees the click before the window does.
struct MenuButton: NSViewRepresentable {
    @MainActor private(set) static var isMenuOpen = false

    let label: String
    /// Called when the menu opens, so it always shows the current state.
    let menu: () -> NSMenu

    final class Button: NSButton {
        var makeMenu: () -> NSMenu = { NSMenu() }
        private var clicks: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let clicks { NSEvent.removeMonitor(clicks) }
            clicks = nil
            guard window != nil else { return }
            clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated { self?.opensMenu(for: event) == true } ? nil : event
            }
        }

        private func opensMenu(for event: NSEvent) -> Bool {
            guard isEnabled, let window, event.window === window,
                  bounds.contains(convert(event.locationInWindow, from: nil))
            else { return false }
            window.makeKey()
            // Once this event is done with, as the menu waits for the next ones.
            perform(#selector(openMenu), with: nil, afterDelay: 0)
            return true
        }

        /// Also the button's action, for the keyboard and VoiceOver.
        @objc func openMenu() {
            guard !MenuButton.isMenuOpen else { return }
            MenuButton.isMenuOpen = true
            highlight(true)
            // A button's coordinates grow downwards: this is just below it.
            makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 4), in: self)
            highlight(false)
            MenuButton.isMenuOpen = false
        }
    }

    func makeNSView(context: Context) -> Button {
        let button = Button()
        button.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.bezelStyle = .push
        button.controlSize = .small
        button.target = button
        button.action = #selector(Button.openMenu)
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    func updateNSView(_ button: Button, context: Context) {
        button.makeMenu = menu
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(_ title: String, key: String = "", isOn: Bool = false, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: key)
        target = self
        state = isOn ? .on : .off
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    /// Menus act on the main thread, but `NSMenuItem` isn't declared that way.
    @objc private func runAction() { MainActor.assumeIsolated { run() } }
}
