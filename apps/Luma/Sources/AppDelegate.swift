import AppKit
import SwiftUI
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var displayManager: DisplayManager!
    private var nightShiftController: NightShiftController!
    private var outsideClickMonitor: Any?
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        displayManager = DisplayManager()
        nightShiftController = NightShiftController()

        let hostingController = NSHostingController(
            rootView: PopoverView(
                manager: displayManager,
                nightShift: nightShiftController,
                onQuit: { [weak self] in
                    self?.displayManager.cleanupOverlays()
                    NSApp.terminate(nil)
                }
            )
        )
        hostingController.sizingOptions = [.preferredContentSize]

        popover = NSPopover()
        popover.contentViewController = hostingController
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            updateStatusIcon(extraDim: false)
            button.toolTip = "Luma — Adjust display brightness"
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        displayManager.$extraDimEnabled
            .combineLatest(displayManager.$isBrightnessLocked)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isExtraDim, isLocked in
                self?.updateStatusIcon(extraDim: isExtraDim, locked: isLocked)
            }
            .store(in: &cancellables)
    }

    private func updateStatusIcon(extraDim: Bool, locked: Bool = false) {
        guard let button = statusItem?.button else { return }
        let symbolName = extraDim ? "moon.stars.fill" : "sun.max.fill"
        let image = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: "Luma Brightness"
        )
        image?.isTemplate = true
        button.image = image
        button.toolTip = locked
            ? "Luma — Brightness locked"
            : "Luma — Adjust display brightness"
    }

    func applicationWillTerminate(_ notification: Notification) {
        displayManager?.cleanupOverlays()
        removeOutsideClickMonitor()
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showContextMenu(for: sender)
            return
        }
        togglePopover(sender)
    }

    private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            closePopover()
        } else {
            openPopover(relativeTo: sender)
        }
    }

    private func openPopover(relativeTo button: NSStatusBarButton) {
        displayManager.refreshDisplays(rediscoverHardware: false)
        nightShiftController.refresh()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        installOutsideClickMonitor()
    }

    private func closePopover() {
        popover.performClose(nil)
        removeOutsideClickMonitor()
    }

    func popoverDidClose(_ notification: Notification) {
        removeOutsideClickMonitor()
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                if self?.popover.isShown == true {
                    self?.closePopover()
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func showContextMenu(for button: NSStatusBarButton) {
        if popover.isShown {
            closePopover()
        }
        let menu = NSMenu()
        let refreshItem = NSMenuItem(
            title: "Refresh Displays",
            action: #selector(menuRefreshClicked),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        menu.addItem(refreshItem)

        let lockItem = NSMenuItem(
            title: displayManager.isBrightnessLocked ? "Unlock Brightness" : "Lock Brightness",
            action: #selector(menuToggleLockClicked),
            keyEquivalent: "l"
        )
        lockItem.target = self
        menu.addItem(lockItem)

        let extraDimItem = NSMenuItem(
            title: displayManager.extraDimEnabled ? "Turn Off Extra Dim" : "Turn On Extra Dim",
            action: #selector(menuToggleExtraDimClicked),
            keyEquivalent: "d"
        )
        extraDimItem.target = self
        menu.addItem(extraDimItem)

        if nightShiftController.isSupported {
            nightShiftController.refresh()
            let nightShiftItem = NSMenuItem(
                title: nightShiftController.isEnabled ? "Turn Off Night Shift" : "Turn On Night Shift",
                action: #selector(menuToggleNightShiftClicked),
                keyEquivalent: "n"
            )
            nightShiftItem.target = self
            menu.addItem(nightShiftItem)
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit Luma",
            action: #selector(menuQuitClicked),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuRefreshClicked() {
        displayManager.refreshDisplays(rediscoverHardware: true)
    }

    @objc private func menuToggleLockClicked() {
        displayManager.toggleBrightnessLock()
    }

    @objc private func menuToggleExtraDimClicked() {
        displayManager.toggleExtraDim()
    }

    @objc private func menuToggleNightShiftClicked() {
        nightShiftController.toggle()
    }

    @objc private func menuQuitClicked() {
        displayManager.cleanupOverlays()
        NSApp.terminate(nil)
    }
}
