import Foundation
import AppKit
import CoreGraphics
import Combine

enum BrightnessControlMode: String {
    case native = "Hardware"
    case ddc = "DDC/CI"
    case software = "Software"
}

struct DisplayItem: Identifiable {
    let id: CGDirectDisplayID
    var name: String
    var isBuiltIn: Bool
    var controlMode: BrightnessControlMode
    /// 0.0...1.0
    var brightness: Float
}

@MainActor
final class DisplayManager: ObservableObject {
    @Published var displays: [DisplayItem] = []
    @Published var masterBrightness: Float = 1.0
    @Published var extraDimEnabled: Bool = false {
        didSet { applyAllSoftwareShades() }
    }
    @Published var extraDimStrength: Float = 0.45 {
        didSet { applyAllSoftwareShades() }
    }
    @Published var isBrightnessLocked: Bool = false
    @Published var isRefreshing: Bool = false

    private var lockedBrightness: [CGDirectDisplayID: Float] = [:]
    private var lockWatchdogTask: Task<Void, Never>?
    private var screenObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?

    init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDisplays(rediscoverHardware: true)
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // Give external monitors a brief moment after wake before probing DDC
                try? await Task.sleep(nanoseconds: 900_000_000)
                self?.refreshDisplays(rediscoverHardware: true)
            }
        }

        refreshDisplays(rediscoverHardware: true)
    }

    deinit {
        lockWatchdogTask?.cancel()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    func refreshDisplays(rediscoverHardware: Bool) {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            isRefreshing = true
            defer { isRefreshing = false }

            var count: UInt32 = 0
            CGGetOnlineDisplayList(0, nil, &count)
            guard count > 0 else {
                displays = []
                ShadeOverlayManager.shared.syncScreens(activeDisplayIDs: [])
                return
            }

            var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(count))
            CGGetOnlineDisplayList(count, &displayIDs, &count)

            let existingByID = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, $0) })

            var externalNeedingDDC: [CGDirectDisplayID] = []
            var pendingItems: [DisplayItem] = []

            for id in displayIDs {
                // Skip mirrored secondary displays if they mirror another display
                if CGDisplayIsInMirrorSet(id) != 0 && CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay {
                    continue
                }

                let isBuiltIn = CGDisplayIsBuiltin(id) != 0
                let name = screenName(for: id, isBuiltIn: isBuiltIn)

                if DisplayServicesBridge.shared.canControl(displayID: id) {
                    let level = DisplayServicesBridge.shared.getBrightness(displayID: id)
                        ?? existingByID[id]?.brightness
                        ?? 0.75
                    pendingItems.append(DisplayItem(
                        id: id,
                        name: name,
                        isBuiltIn: isBuiltIn,
                        controlMode: .native,
                        brightness: level
                    ))
                } else {
                    externalNeedingDDC.append(id)
                    let prev = existingByID[id]
                    pendingItems.append(DisplayItem(
                        id: id,
                        name: name,
                        isBuiltIn: isBuiltIn,
                        controlMode: prev?.controlMode ?? .software,
                        brightness: prev?.brightness ?? 1.0
                    ))
                }
            }

            // Sort: external monitors first (or main display first), then built-in
            pendingItems.sort { lhs, rhs in
                if lhs.isBuiltIn != rhs.isBuiltIn {
                    return !lhs.isBuiltIn
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

            // Immediately show current list so UI never appears empty while DDC responds
            if displays.isEmpty {
                displays = pendingItems
                updateMasterAverage()
            }

            // Probe or refresh DDC/CI for external displays
            if !externalNeedingDDC.isEmpty {
                if rediscoverHardware {
                    let readings = await DDCController.shared.discoverAndRead(externalDisplayIDs: externalNeedingDDC)
                    guard !Task.isCancelled else { return }
                    for idx in pendingItems.indices where externalNeedingDDC.contains(pendingItems[idx].id) {
                        let id = pendingItems[idx].id
                        if let reading = readings[id] {
                            pendingItems[idx].controlMode = .ddc
                            pendingItems[idx].brightness = reading.normalized
                        } else {
                            pendingItems[idx].controlMode = .software
                            pendingItems[idx].brightness = existingByID[id]?.brightness ?? 1.0
                        }
                    }
                } else {
                    for idx in pendingItems.indices where externalNeedingDDC.contains(pendingItems[idx].id) {
                        let id = pendingItems[idx].id
                        if pendingItems[idx].controlMode == .ddc,
                           let reading = await DDCController.shared.readBrightness(displayID: id) {
                            guard !Task.isCancelled else { return }
                            pendingItems[idx].brightness = reading.normalized
                        }
                    }
                }
            }

            guard !Task.isCancelled else { return }

            if isBrightnessLocked {
                for idx in pendingItems.indices {
                    let id = pendingItems[idx].id
                    if let target = lockedBrightness[id] {
                        pendingItems[idx].brightness = target
                    } else {
                        lockedBrightness[id] = pendingItems[idx].brightness
                    }
                }
            }

            displays = pendingItems
            updateMasterAverage()

            let activeIDs = Set(displays.map(\.id))
            ShadeOverlayManager.shared.syncScreens(activeDisplayIDs: activeIDs)
            if isBrightnessLocked {
                for item in displays {
                    applyBrightness(for: item)
                }
            } else {
                applyAllSoftwareShades()
            }
        }
    }

    /// Sets brightness for ALL connected displays simultaneously.
    func setAllDisplaysBrightness(_ value: Float) {
        guard !isBrightnessLocked else { return }
        let clamped = min(max(value, 0), 1)
        masterBrightness = clamped

        for idx in displays.indices {
            displays[idx].brightness = clamped
            applyBrightness(for: displays[idx])
        }
    }

    /// Sets brightness for a single display.
    func setBrightness(for displayID: CGDirectDisplayID, to value: Float) {
        guard !isBrightnessLocked else { return }
        let clamped = min(max(value, 0), 1)
        guard let idx = displays.firstIndex(where: { $0.id == displayID }) else { return }
        displays[idx].brightness = clamped
        applyBrightness(for: displays[idx])
        updateMasterAverage()
    }

    func toggleBrightnessLock() {
        setBrightnessLocked(!isBrightnessLocked)
    }

    func setBrightnessLocked(_ locked: Bool) {
        guard isBrightnessLocked != locked else { return }
        isBrightnessLocked = locked

        if locked {
            lockedBrightness = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, $0.brightness) })
            startLockWatchdog()
        } else {
            stopLockWatchdog()
            lockedBrightness.removeAll()
        }
    }

    func toggleExtraDim() {
        extraDimEnabled.toggle()
    }

    func cleanupOverlays() {
        stopLockWatchdog()
        ShadeOverlayManager.shared.removeAll()
    }

    // MARK: - Lock Enforcement

    private func startLockWatchdog() {
        lockWatchdogTask?.cancel()
        lockWatchdogTask = Task { @MainActor [weak self] in
            var tick: UInt64 = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, let self, self.isBrightnessLocked else { return }

                tick &+= 1
                let shouldCheckDDC = (tick % 14 == 0)

                for item in self.displays {
                    guard let target = self.lockedBrightness[item.id] else { continue }

                    switch item.controlMode {
                    case .native:
                        if let current = DisplayServicesBridge.shared.getBrightness(displayID: item.id),
                           abs(current - target) > 0.005 {
                            DisplayServicesBridge.shared.setBrightness(displayID: item.id, value: target)
                        }
                    case .ddc:
                        if shouldCheckDDC,
                           let reading = await DDCController.shared.readBrightness(displayID: item.id),
                           !Task.isCancelled,
                           self.isBrightnessLocked,
                           let latestTarget = self.lockedBrightness[item.id],
                           abs(reading.normalized - latestTarget) > 0.02 {
                            DDCController.shared.setBrightness(displayID: item.id, normalizedValue: latestTarget)
                        }
                    case .software:
                        self.applySoftwareShade(for: item)
                    }
                }
            }
        }
    }

    private func stopLockWatchdog() {
        lockWatchdogTask?.cancel()
        lockWatchdogTask = nil
    }

    // MARK: - Helpers

    private func applyBrightness(for item: DisplayItem) {
        switch item.controlMode {
        case .native:
            DisplayServicesBridge.shared.setBrightness(displayID: item.id, value: item.brightness)
            applySoftwareShade(for: item)
        case .ddc:
            DDCController.shared.setBrightness(displayID: item.id, normalizedValue: item.brightness)
            applySoftwareShade(for: item)
        case .software:
            applySoftwareShade(for: item)
        }
    }

    private func applyAllSoftwareShades() {
        for item in displays {
            applySoftwareShade(for: item)
        }
    }

    private func applySoftwareShade(for item: DisplayItem) {
        let baseDim: Float = (item.controlMode == .software) ? (1.0 - item.brightness) : 0.0
        let extraDim: Float = extraDimEnabled ? extraDimStrength : 0.0
        // Combine dimming multiplicatively: remaining light = (1 - baseDim) * (1 - extraDim)
        let combinedDim = 1.0 - (1.0 - baseDim) * (1.0 - extraDim)
        ShadeOverlayManager.shared.setDimming(displayID: item.id, amount: combinedDim)
    }

    private func updateMasterAverage() {
        guard !displays.isEmpty else {
            masterBrightness = 1.0
            return
        }
        let sum = displays.reduce(Float(0)) { $0 + $1.brightness }
        masterBrightness = sum / Float(displays.count)
    }

    private func screenName(for displayID: CGDirectDisplayID, isBuiltIn: Bool) -> String {
        if let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == displayID
        }) {
            let localized = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !localized.isEmpty {
                return localized
            }
        }
        return isBuiltIn ? "Built-in Display" : "External Display"
    }
}
