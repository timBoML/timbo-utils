import Cocoa
import CoreAudio
import SwiftUI

// MARK: - CoreAudio Model & Manager

struct AudioDeviceInfo: Identifiable, Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let transportType: UInt32
    let hasInput: Bool
    let sampleRate: Double

    var isBluetooth: Bool {
        transportType == kAudioDeviceTransportTypeBluetooth ||
        transportType == kAudioDeviceTransportTypeBluetoothLE
    }

    var isBuiltIn: Bool {
        transportType == kAudioDeviceTransportTypeBuiltIn
    }

    var symbolName: String {
        if isBluetooth { return "headphones" }
        if isBuiltIn { return "laptopcomputer" }
        let lower = name.lowercased()
        if lower.contains("iphone") { return "iphone" }
        if lower.contains("ipad") { return "ipad" }
        return "mic"
    }

    var formattedSampleRate: String {
        guard sampleRate > 0 else { return "" }
        let khz = sampleRate / 1000.0
        if khz.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(khz)) kHz"
        }
        return String(format: "%.1f kHz", khz)
    }
}

final class AudioManager: ObservableObject {
    static let systemObjectID = AudioObjectID(kAudioObjectSystemObject)

    @Published var blockBluetoothMic: Bool {
        didSet {
            UserDefaults.standard.set(blockBluetoothMic, forKey: blockKey)
            onStateChange?()
        }
    }

    @Published var preferredFallbackUID: String? {
        didSet {
            UserDefaults.standard.set(preferredFallbackUID, forKey: fallbackUIDKey)
        }
    }

    @Published var inputDevices: [AudioDeviceInfo] = []
    @Published var currentInput: AudioDeviceInfo?
    @Published var launchAtLogin: Bool = false

    var onStateChange: (() -> Void)?

    private let blockKey = "blockBluetoothMic"
    private let fallbackUIDKey = "fallbackInputUID"
    private let launchAgentLabel = "com.local.BluetoothMicGuard"

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    init() {
        if UserDefaults.standard.object(forKey: blockKey) == nil {
            self.blockBluetoothMic = true
        } else {
            self.blockBluetoothMic = UserDefaults.standard.bool(forKey: blockKey)
        }
        self.preferredFallbackUID = UserDefaults.standard.string(forKey: fallbackUIDKey)
        self.launchAtLogin = FileManager.default.fileExists(atPath: launchAgentURL.path)

        refreshState()
        enforceIfNeeded()
        addListeners()
    }

    var bluetoothInputs: [AudioDeviceInfo] {
        inputDevices.filter { $0.isBluetooth }
    }

    var nonBluetoothInputs: [AudioDeviceInfo] {
        inputDevices.filter { !$0.isBluetooth }
    }

    var activeFallbackDevice: AudioDeviceInfo? {
        let nonBT = nonBluetoothInputs
        if let uid = preferredFallbackUID, let match = nonBT.first(where: { $0.uid == uid }) {
            return match
        }
        if let builtIn = nonBT.first(where: { $0.isBuiltIn }) {
            return builtIn
        }
        return nonBT.first
    }

    func refreshState() {
        inputDevices = fetchAllInputDevices()
        currentInput = deviceInfo(for: defaultInputDeviceID())
        launchAtLogin = FileManager.default.fileExists(atPath: launchAgentURL.path)
        onStateChange?()
    }

    func setHiFiMode() {
        blockBluetoothMic = true
        if let fallback = activeFallbackDevice {
            setDefaultInputDevice(fallback.id)
        }
        refreshState()
    }

    func setCallMode() {
        blockBluetoothMic = false
        if let bt = bluetoothInputs.first {
            setDefaultInputDevice(bt.id)
        }
        refreshState()
    }

    func selectFallback(_ device: AudioDeviceInfo) {
        preferredFallbackUID = device.uid
        if blockBluetoothMic {
            setDefaultInputDevice(device.id)
        }
        refreshState()
    }

    func toggleLaunchAtLogin() {
        let fm = FileManager.default
        if fm.fileExists(atPath: launchAgentURL.path) {
            try? fm.removeItem(at: launchAgentURL)
        } else {
            let execPath = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments[0]
            let plist: [String: Any] = [
                "Label": launchAgentLabel,
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            try? fm.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: launchAgentURL)
            }
        }
        launchAtLogin = fm.fileExists(atPath: launchAgentURL.path)
    }

    func enforceIfNeeded() {
        guard blockBluetoothMic else { return }
        guard let current = deviceInfo(for: defaultInputDeviceID()), current.isBluetooth else { return }
        guard let fallback = activeFallbackDevice, fallback.id != current.id else { return }
        setDefaultInputDevice(fallback.id)
    }

    // MARK: - CoreAudio Low-Level

    private func addListeners() {
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyDevices
        ]
        for selector in selectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(Self.systemObjectID, &address, DispatchQueue.main) { [weak self] _, _ in
                guard let self = self else { return }
                self.refreshState()
                self.enforceIfNeeded()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    self.refreshState()
                }
            }
        }
    }

    private func fetchAllInputDevices() -> [AudioDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(Self.systemObjectID, &address, 0, nil, &dataSize) == noErr else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(Self.systemObjectID, &address, 0, nil, &dataSize, &deviceIDs) == noErr else {
            return []
        }

        return deviceIDs.compactMap { deviceInfo(for: $0) }.filter { $0.hasInput }
    }

    private func deviceInfo(for deviceID: AudioDeviceID) -> AudioDeviceInfo? {
        guard deviceID != kAudioObjectUnknown else { return nil }
        guard let name = stringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName),
              let uid = stringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID) else {
            return nil
        }

        let transport = uint32Property(deviceID: deviceID, selector: kAudioDevicePropertyTransportType) ?? 0
        let inputChannels = channelCount(deviceID: deviceID, scope: kAudioDevicePropertyScopeInput)
        let sampleRate = doubleProperty(deviceID: deviceID, selector: kAudioDevicePropertyNominalSampleRate) ?? 0

        return AudioDeviceInfo(
            id: deviceID,
            uid: uid,
            name: name,
            transportType: transport,
            hasInput: inputChannels > 0,
            sampleRate: sampleRate
        )
    }

    private func defaultInputDeviceID() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(Self.systemObjectID, &address, 0, nil, &dataSize, &deviceID) == noErr else {
            return kAudioObjectUnknown
        }
        return deviceID
    }

    @discardableResult
    private func setDefaultInputDevice(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != kAudioObjectUnknown else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutableID = deviceID
        let dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectSetPropertyData(Self.systemObjectID, &address, 0, nil, dataSize, &mutableID) == noErr
    }

    private func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &value) == noErr,
              let cfStr = value?.takeUnretainedValue() else {
            return nil
        }
        return cfStr as String
    }

    private func uint32Property(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &value) == noErr else {
            return nil
        }
        return value
    }

    private func doubleProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Double = 0
        var dataSize = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &value) == noErr else {
            return nil
        }
        return value
    }

    private func channelCount(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return 0
        }

        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(dataSize), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPtr) == noErr else {
            return 0
        }

        let bufferList = UnsafeMutableAudioBufferListPointer(rawPtr.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

// MARK: - SwiftUI Popover (Luma / Control Center Style)

struct PopoverView: View {
    @ObservedObject var audio: AudioManager
    let onQuit: () -> Void

    private var accentColor: Color {
        audio.blockBluetoothMic ? .teal : .orange
    }

    var body: some View {
        VStack(spacing: 12) {
            headerSection
            modeSwitcherCard
            bluetoothStatusCard
            fallbackSection
            Divider().opacity(0.35)
            footerSection
        }
        .padding(14)
        .frame(width: 296)
        .background(.ultraThinMaterial)
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(accentColor.opacity(0.18))
                    .frame(width: 32, height: 32)
                Image(systemName: audio.blockBluetoothMic ? "headphones" : "mic.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accentColor)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("MicGuard")
                    .font(.system(size: 13.5, weight: .semibold))
                Text(audio.currentInput?.name ?? "No input device")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Text(audio.blockBluetoothMic ? "HI-FI" : "CALL")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.6)
                .foregroundStyle(accentColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    Capsule()
                        .fill(accentColor.opacity(0.16))
                )
        }
    }

    private var modeSwitcherCard: some View {
        HStack(spacing: 6) {
            ModePillButton(
                title: "Hi-Fi Mode",
                subtitle: "Block BT mic",
                icon: "headphones",
                isActive: audio.blockBluetoothMic,
                activeColor: .teal
            ) {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    audio.setHiFiMode()
                }
            }

            ModePillButton(
                title: "Call Mode",
                subtitle: "Use BT mic",
                icon: "mic.fill",
                isActive: !audio.blockBluetoothMic,
                activeColor: .orange
            ) {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    audio.setCallMode()
                }
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    private var bluetoothStatusCard: some View {
        HStack(spacing: 10) {
            let btDevice = audio.bluetoothInputs.first
            Circle()
                .fill(btDevice != nil ? (audio.blockBluetoothMic ? Color.teal : Color.orange) : Color.secondary.opacity(0.4))
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 1) {
                Text(btDevice?.name ?? "No Bluetooth headset")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(btDevice != nil ? .primary : .secondary)
                    .lineLimit(1)
                Text(bluetoothSubtitle(for: btDevice))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let bt = btDevice, !bt.formattedSampleRate.isEmpty {
                Text(audio.blockBluetoothMic ? "A2DP" : bt.formattedSampleRate)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(0.06))
                    )
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
        )
    }

    private func bluetoothSubtitle(for device: AudioDeviceInfo?) -> String {
        guard device != nil else { return "Connect headphones to manage" }
        if audio.blockBluetoothMic {
            return "Mic blocked · Stereo audio locked"
        }
        return "Hands-free mic active"
    }

    private var fallbackSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("FALLBACK MICROPHONE")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            VStack(spacing: 3) {
                if audio.nonBluetoothInputs.isEmpty {
                    Text("No non-Bluetooth mics found")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                } else {
                    ForEach(audio.nonBluetoothInputs) { device in
                        FallbackDeviceRow(
                            device: device,
                            isSelected: device.uid == audio.activeFallbackDevice?.uid,
                            isActiveInput: device.uid == audio.currentInput?.uid
                        ) {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                audio.selectFallback(device)
                            }
                        }
                    }
                }
            }
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
            )
        }
    }

    private var footerSection: some View {
        HStack {
            Button {
                audio.toggleLaunchAtLogin()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: audio.launchAtLogin ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 12))
                        .foregroundStyle(audio.launchAtLogin ? Color.accentColor : .secondary)
                    Text("Launch at Login")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Button(action: onQuit) {
                HStack(spacing: 4) {
                    Image(systemName: "power")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("Quit")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(0.06))
                )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 2)
    }
}

struct ModePillButton: View {
    let title: String
    let subtitle: String
    let icon: String
    let isActive: Bool
    let activeColor: Color
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isActive ? .white : .primary.opacity(0.75))

                VStack(spacing: 1) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isActive ? .white : .primary)
                    Text(subtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(isActive ? .white.opacity(0.85) : .secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isActive
                            ? AnyShapeStyle(activeColor.gradient)
                            : AnyShapeStyle(Color.primary.opacity(isHovering ? 0.06 : 0.0))
                    )
            )
            .shadow(color: isActive ? activeColor.opacity(0.28) : .clear, radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

struct FallbackDeviceRow: View {
    let device: AudioDeviceInfo
    let isSelected: Bool
    let isActiveInput: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: device.symbolName)
                    .font(.system(size: 12))
                    .foregroundStyle(isSelected ? Color.teal : .secondary)
                    .frame(width: 18)

                Text(device.name)
                    .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                    .lineLimit(1)

                Spacer()

                if !device.formattedSampleRate.isEmpty {
                    Text(device.formattedSampleRate)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? Color.teal : .secondary.opacity(0.35))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.teal.opacity(0.12)
                            : (isHovering ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

// MARK: - AppDelegate & Popover Controller

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let audio = AudioManager()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var eventMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        let rootView = PopoverView(audio: audio) {
            NSApp.terminate(nil)
        }
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = .preferredContentSize

        popover.contentViewController = hostingController
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        audio.onStateChange = { [weak self] in
            self?.updateStatusIcon()
        }

        updateStatusIcon()
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let symbolName = audio.blockBluetoothMic ? "headphones" : "mic.fill"
        let desc = audio.blockBluetoothMic
            ? "Hi-Fi Mode (Bluetooth mic blocked)"
            : "Call Mode (Bluetooth mic allowed)"

        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: desc) {
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let configured = image.withSymbolConfiguration(config) ?? image
            configured.isTemplate = true
            button.image = configured
            button.title = ""
        } else {
            button.title = audio.blockBluetoothMic ? "Hi-Fi" : "BT Mic"
        }
        button.toolTip = desc
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }

        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            // Quick right-click toggle between Hi-Fi and Call Mode
            if audio.blockBluetoothMic {
                audio.setCallMode()
            } else {
                audio.setHiFiMode()
            }
            return
        }

        if popover.isShown {
            closePopover()
        } else {
            audio.refreshState()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            startEventMonitor()
        }
    }

    private func closePopover() {
        popover.performClose(nil)
        stopEventMonitor()
    }

    func popoverDidClose(_ notification: Notification) {
        stopEventMonitor()
    }

    private func startEventMonitor() {
        stopEventMonitor()
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            if self?.popover.isShown == true {
                self?.closePopover()
            }
        }
    }

    private func stopEventMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
