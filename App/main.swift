// Floppy Emu Sync · Copyright (c) 2026 Kevin Altree · SPDX-License-Identifier: MIT
import AppKit
import Combine
import SwiftUI

/// Menu bar item and its menu. The icon animates while a sync or import runs,
/// and the status line at the top of the menu shows the current step and
/// progress. Menu items are refreshed whenever the controller changes
/// (including while the menu is open).
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let controller = Controller()
    private var subscriptions = Set<AnyCancellable>()
    private var animator: IconAnimator!

    private let menu = NSMenu()
    private var statusHost: NSHostingView<StatusView>!
    private let cardItem = NSMenuItem()
    private let libraryItem = NSMenuItem()
    private var syncItem: NSMenuItem!
    private var retryItem: NSMenuItem!
    private var ejectItem: NSMenuItem!
    private var chooseItem: NSMenuItem!
    private var revealItem: NSMenuItem!
    private var touchIDItem: NSMenuItem!
    private var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        buildMenu()
        animator = IconAnimator(button: statusItem.button)
        statusItem.menu = menu

        // objectWillChange fires before the new values are set; read them on the next turn.
        controller.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &subscriptions)

        controller.start()
        refresh()
    }

    // MARK: - Menu

    private func buildMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        statusHost = NSHostingView(rootView: StatusView(c: controller))
        let statusRow = NSMenuItem()
        statusRow.view = statusHost
        menu.addItem(statusRow)
        menu.addItem(.separator())

        cardItem.isEnabled = false
        cardItem.image = symbol("sdcard")
        libraryItem.isEnabled = false
        libraryItem.image = symbol("books.vertical")
        menu.addItem(cardItem)
        menu.addItem(libraryItem)
        menu.addItem(.separator())

        syncItem = add("Sync Card Now", #selector(sync), key: "s")
        retryItem = add("Retry Sync", #selector(retry), key: "r")
        retryItem.image = symbol("arrow.clockwise")
        ejectItem = add("Eject \(volumeName)", #selector(eject), key: "e")
        ejectItem.image = symbol("eject")
        menu.addItem(.separator())
        chooseItem = add("Choose Disk Library…", #selector(chooseLibrary), key: "o")
        revealItem = add("Show Disk Library in Finder", #selector(revealLibrary))
        menu.addItem(.separator())
        touchIDItem = add("Set Up Touch ID…", #selector(touchID))
        loginItem = add("Launch at Login", #selector(toggleLogin))
        menu.addItem(.separator())
        add("About Floppy Emu Sync", #selector(about))
        add("Show Log", #selector(showLog), key: "l")
        menu.addItem(.separator())
        add("Quit Floppy Emu Sync", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp)
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target ?? self
        menu.addItem(item)
        return item
    }

    private func symbol(_ name: String) -> NSImage? {
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        img?.isTemplate = true
        return img
    }

    func menuNeedsUpdate(_ menu: NSMenu) { refresh() }

    /// Brings every item, and the menu bar icon, in line with the controller.
    private func refresh() {
        let c = controller

        statusHost.frame.size = statusHost.fittingSize

        if c.cardMounted {
            cardItem.title = "\(volumeName)" + (c.cardDetail.map { " — \($0)" } ?? "")
        } else {
            cardItem.title = "No card inserted"
        }
        if let p = c.libraryPath {
            libraryItem.title = abbreviate((p as NSString).abbreviatingWithTildeInPath) + (c.libraryUsable ? "" : " (empty)")
            libraryItem.toolTip = p
        } else {
            libraryItem.title = "No Disk Library set"
            libraryItem.toolTip = nil
        }

        syncItem.title = c.libraryUsable ? "Sync Card Now" : "Import Card…"
        syncItem.isEnabled = c.canStart
        ejectItem.isEnabled = c.canStart
        retryItem.isHidden = !c.canRetry
        retryItem.isEnabled = c.canRetry && c.canStart
        chooseItem.isEnabled = !c.busy
        revealItem.isEnabled = c.libraryPath != nil

        switch c.touchID {
        case .ready:        touchIDItem.title = "Remove Touch ID Setup…"
        case .needsUpdate:  touchIDItem.title = "Update Touch ID Setup…"
        case .notInstalled: touchIDItem.title = "Set Up Touch ID…"
        case .checking:     touchIDItem.title = "Touch ID…"
        }
        touchIDItem.isEnabled = !c.busy && c.touchID != .checking
        loginItem.state = c.launchAtLogin ? .on : .off

        // Menu bar: animated while busy, a warning sign after a failure.
        guard let button = statusItem.button else { return }
        if c.busy {
            animator.start()
        } else {
            animator.stop()
            button.image = c.phase == .failure ? IconAnimator.still(failed: true) : IconAnimator.still()
        }
    }

    private func abbreviate(_ path: String) -> String {
        path.count <= 44 ? path : "…" + path.suffix(43)
    }

    // MARK: - Actions

    @objc private func sync() { controller.begin() }
    @objc private func eject() { controller.eject() }

    @objc private func retry() { controller.retry() }
    @objc private func chooseLibrary() { controller.chooseLibrary() }
    @objc private func revealLibrary() { controller.revealLibrary() }
    @objc private func about() { controller.showAbout() }
    @objc private func showLog() { controller.showLog() }
    @objc private func toggleLogin() { controller.setLaunchAtLogin(!controller.launchAtLogin) }

    @objc private func touchID() {
        controller.touchID == .ready ? controller.disableTouchID() : controller.enableTouchID()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
app.run()
