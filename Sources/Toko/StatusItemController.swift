import AppKit
import Combine
import SwiftUI

/// The menu bar item and the panel below it. AppKit rather than SwiftUI's
/// `MenuBarExtra`, which has no dependable way to show text on hover.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate, NSWindowDelegate {
    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var window: NSWindow?
    private var changes: AnyCancellable?
    private var shownPercentage = -1
    private var shownCritical = false
    private let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    private var outsideClicks: Any?
    private var closedByClickAt = Date.distantPast

    init(model: AppModel) {
        self.model = model
        super.init()

        let content = NSHostingController(rootView: PanelView(model: model))
        content.sizingOptions = .preferredContentSize
        popover.contentViewController = content
        popover.behavior = .transient
        popover.delegate = self

        if let button = item.button {
            button.imagePosition = .imageLeading
            button.font = font
            button.target = self
            button.action = #selector(itemPressed)
        }
        #if compiler(>=6.4)
        if #available(macOS 27, *) { item.expandedInterfaceDelegate = self }
        #endif
        update()
        // The model announces a change just before making it, so read it a
        // moment later.
        changes = model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
    }

    private func update() {
        guard let button = item.button else { return }
        let content = model.menuBar
        let percentage = Int(content.fraction * 100)
        let isCritical = content.isCritical
        let title = " " + content.title
        let changesColor = isCritical != shownCritical
        if percentage != shownPercentage || changesColor {
            button.image = MenuBarIcon.image(fraction: content.fraction, isCritical: isCritical)
            shownPercentage = percentage
            shownCritical = isCritical
        }
        if button.title != title || changesColor {
            if isCritical {
                button.attributedTitle = NSAttributedString(
                    string: title, attributes: [.font: font, .foregroundColor: NSColor.systemRed]
                )
            } else {
                // Without a color of its own, it follows the menu bar's.
                button.attributedTitle = NSAttributedString(string: title, attributes: [.font: font])
                button.title = title
            }
        }
        if button.toolTip != content.toolTip {
            button.toolTip = content.toolTip
            button.setAccessibilityLabel(content.toolTip)
        }
    }

    func windowWillClose(_ notification: Notification) { model.panelClosed() }

    /// The panel as an ordinary window. macOS hides menu bar items that don't
    /// fit, such as behind the camera, and gives no dependable sign of it, so
    /// opening the app again always leads here.
    func showWindow() {
        popover.close()
        if window == nil {
            let content = NSHostingController(rootView: PanelView(model: model))
            content.sizingOptions = .preferredContentSize
            let new = NSWindow(contentViewController: content)
            new.styleMask = [.titled, .closable]
            new.title = "Toko"
            new.isReleasedWhenClosed = false
            new.delegate = self
            new.center()
            window = new
        }
        model.panelOpened()
        NSApplication.shared.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Opening and closing the popover

    private func openPopover() {
        guard !popover.isShown, let button = item.button else { return }
        // The click that has just closed the popover can arrive here as well,
        // if it was on the menu bar item. It then means "close".
        guard Date().timeIntervalSince(closedByClickAt) > 0.3 else {
            endSession()
            return
        }
        model.panelOpened()
        if !hasSession {
            // Deprecated, but `activate()` alone leaves an app without a Dock
            // icon in the background.
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()

        // A popover closes by itself only while its app is the active one,
        // which can't be relied on. This hears clicks in every other app,
        // and on macOS 27 also those on the menu bar item itself.
        outsideClicks = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.closedByClickAt = Date()
                self?.popover.close()
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        endSession()
        if window?.isVisible != true { model.panelClosed() }
    }

    @objc private func itemPressed() {
        if #available(macOS 27, *), usesSessions {
            // Clicks start a session instead. This is for VoiceOver's press,
            // and only ever opens, in case macOS sends both.
            openPopover()
        } else if popover.isShown {
            popover.performClose(nil)
        } else {
            openPopover()
        }
    }

    /// Since macOS 27 the system handles clicks on menu bar items, and only
    /// gives the keyboard focus to an app that opens its panel in a session.
    /// The compiler version stands for the SDK that has this.
    private var usesSessions: Bool {
        #if compiler(>=6.4)
        return true
        #else
        return false
        #endif
    }

    private var hasSession: Bool {
        #if compiler(>=6.4)
        if #available(macOS 27, *) { return item.expandedInterfaceSession != nil }
        #endif
        return false
    }

    private func endSession() {
        #if compiler(>=6.4)
        if #available(macOS 27, *) { item.expandedInterfaceSession?.cancel() }
        #endif
    }
}

#if compiler(>=6.4)
@available(macOS 27, *)
extension StatusItemController: @preconcurrency NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        openPopover()
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        // Should the panel's own menu end the session, the panel stays.
        if !MenuButton.isMenuOpen { popover.close() }
    }
}
#endif
