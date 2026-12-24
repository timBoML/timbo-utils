import AppKit
import CoreGraphics

/// Manages click-through black overlay windows for software dimming (used as a fallback
/// for monitors without DDC/CI support and for Extra Dim / night dimming below 0% hardware).
@MainActor
final class ShadeOverlayManager {
    static let shared = ShadeOverlayManager()

    private var windows: [CGDirectDisplayID: NSWindow] = [:]
    private var opacities: [CGDirectDisplayID: CGFloat] = [:]

    /// Cap maximum shade opacity so the user can never accidentally black out the screen completely.
    private let maxSafeOpacity: CGFloat = 0.82

    private init() {}

    /// Sets the software dimming amount (0.0 = completely clear, 1.0 = maximum safe dimming) for a display.
    func setDimming(displayID: CGDirectDisplayID, amount: Float) {
        let clamped = CGFloat(min(max(amount, 0), 1)) * maxSafeOpacity
        opacities[displayID] = clamped

        if clamped <= 0.002 {
            if let window = windows[displayID] {
                window.alphaValue = 0
                window.orderOut(nil)
            }
            return
        }

        guard let screen = screen(for: displayID) else { return }
        let window = ensureWindow(for: displayID, screen: screen)
        window.setFrame(screen.frame, display: false)
        window.alphaValue = clamped
        if !window.isVisible {
            window.orderFrontRegardless()
        }
    }

    /// Re-syncs overlay window frames and cleans up overlays for disconnected displays.
    func syncScreens(activeDisplayIDs: Set<CGDirectDisplayID>) {
        for displayID in Array(windows.keys) where !activeDisplayIDs.contains(displayID) {
            windows[displayID]?.orderOut(nil)
            windows.removeValue(forKey: displayID)
            opacities.removeValue(forKey: displayID)
        }

        for (displayID, opacity) in opacities where activeDisplayIDs.contains(displayID) {
            guard opacity > 0.002, let screen = screen(for: displayID) else {
                windows[displayID]?.orderOut(nil)
                continue
            }
            let window = ensureWindow(for: displayID, screen: screen)
            window.setFrame(screen.frame, display: false)
            window.alphaValue = opacity
            if !window.isVisible {
                window.orderFrontRegardless()
            }
        }
    }

    func removeAll() {
        for window in windows.values {
            window.orderOut(nil)
        }
        windows.removeAll()
        opacities.removeAll()
    }

    private func ensureWindow(for displayID: CGDirectDisplayID, screen: NSScreen) -> NSWindow {
        if let existing = windows[displayID] {
            return existing
        }

        let window = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        window.backgroundColor = .black
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.sharingType = .none
        // Sit above apps, Dock, and menu bar, but below popovers so the user can always see the brightness slider.
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.alphaValue = 0

        windows[displayID] = window
        return window
    }

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == displayID
        }
    }
}
