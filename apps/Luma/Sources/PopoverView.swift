import SwiftUI
import AppKit
import ServiceManagement

/// Sleek macOS Control-Center-style capsule slider with embedded icon.
struct CapsuleBrightnessSlider: View {
    @Binding var value: Float
    let iconName: String
    let accentColor: Color
    var iconColor: Color = Color.black.opacity(0.65)
    var isDisabled: Bool = false

    private let trackHeight: CGFloat = 26

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let clamped = CGFloat(min(max(value, 0), 1))
            let minFillWidth = trackHeight
            let fillWidth = minFillWidth + (width - minFillWidth) * clamped

            ZStack(alignment: .leading) {
                // Track background
                Capsule()
                    .fill(Color.primary.opacity(0.11))
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                    )

                // Filled pill
                Capsule()
                    .fill(accentColor)
                    .frame(width: fillWidth)
                    .shadow(color: Color.black.opacity(0.12), radius: 2, x: 0, y: 1)

                // Subtle thumb indicator at the right edge of the fill
                Circle()
                    .fill(Color.white)
                    .frame(width: trackHeight - 6, height: trackHeight - 6)
                    .shadow(color: Color.black.opacity(0.18), radius: 2, x: 0, y: 1)
                    .offset(x: fillWidth - (trackHeight - 3))

                // Icon inside left end of track
                Image(systemName: iconName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(iconColor)
                    .frame(width: trackHeight, height: trackHeight)
            }
            .opacity(isDisabled ? 0.58 : 1.0)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard !isDisabled else { return }
                        let usable = max(width - minFillWidth, 1)
                        let raw = Float((gesture.location.x - minFillWidth / 2) / usable)
                        let next = min(max(raw, 0), 1)
                        if abs(next - value) > 0.002 || next == 0 || next == 1 {
                            value = next
                        }
                    }
            )
        }
        .frame(height: trackHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityValue("\(Int((value * 100).rounded()))%")
    }
}

struct PopoverView: View {
    @ObservedObject var manager: DisplayManager
    @ObservedObject var nightShift: NightShiftController
    let onQuit: () -> Void
    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)

    private let presets: [(label: String, value: Float)] = [
        ("20%", 0.20),
        ("50%", 0.50),
        ("75%", 0.75),
        ("100%", 1.00)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar

            if manager.displays.isEmpty {
                emptyState
            } else {
                masterCard

                if manager.displays.count > 1 {
                    VStack(spacing: 8) {
                        ForEach(manager.displays) { item in
                            displayRow(for: item)
                        }
                    }
                }

                if manager.extraDimEnabled {
                    extraDimControl
                }
            }

            if nightShift.isSupported {
                nightShiftControl
            }

            Divider()
                .opacity(0.45)

            footerBar
        }
        .padding(14)
        .frame(width: 316)
    }

    // MARK: - Sections

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: manager.extraDimEnabled ? "moon.stars.fill" : "sun.max.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(manager.extraDimEnabled ? Color.indigo : Color.orange)

            Text("Luma")
                .font(.system(size: 13.5, weight: .semibold))

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    manager.toggleBrightnessLock()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: manager.isBrightnessLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(manager.isBrightnessLocked ? "Locked" : "Lock")
                        .font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(manager.isBrightnessLocked ? Color.orange.opacity(0.24) : Color.primary.opacity(0.07))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            manager.isBrightnessLocked ? Color.orange.opacity(0.55) : Color.clear,
                            lineWidth: 1
                        )
                )
            }
            .buttonStyle(.plain)
            .help("Lock brightness so macOS, auto-brightness, and keyboard keys cannot change it")

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    manager.toggleExtraDim()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: manager.extraDimEnabled ? "moon.fill" : "moon")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("Extra Dim")
                        .font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(manager.extraDimEnabled ? Color.indigo.opacity(0.24) : Color.primary.opacity(0.07))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            manager.extraDimEnabled ? Color.indigo.opacity(0.55) : Color.clear,
                            lineWidth: 1
                        )
                )
            }
            .buttonStyle(.plain)
            .help("Add a gentle software shade to dim screens below 0% hardware brightness")
        }
    }

    private var masterCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if manager.displays.count == 1, let single = manager.displays.first {
                    Label(single.name, systemImage: single.isBuiltIn ? "laptopcomputer" : "display")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(single.controlMode.rawValue)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                } else {
                    Label("All Displays", systemImage: "display.2")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                }

                Spacer()

                if manager.isBrightnessLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.orange)
                }

                Text("\(Int((manager.masterBrightness * 100).rounded()))%")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            CapsuleBrightnessSlider(
                value: Binding(
                    get: { manager.masterBrightness },
                    set: { manager.setAllDisplaysBrightness($0) }
                ),
                iconName: manager.isBrightnessLocked ? "lock.fill" : "sun.max.fill",
                accentColor: Color.white.opacity(0.92),
                isDisabled: manager.isBrightnessLocked
            )

            HStack(spacing: 6) {
                ForEach(presets, id: \.label) { preset in
                    let isSelected = abs(manager.masterBrightness - preset.value) < 0.03
                    Button {
                        manager.setAllDisplaysBrightness(preset.value)
                    } label: {
                        Text(preset.label)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(manager.isBrightnessLocked)
                    .opacity(manager.isBrightnessLocked ? 0.55 : 1.0)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    private func displayRow(for item: DisplayItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: item.isBuiltIn ? "laptopcomputer" : "display")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 15)

                Text(item.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(item.controlMode.rawValue)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(0.07))
                    )

                Spacer()

                Text("\(Int((item.brightness * 100).rounded()))%")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            CapsuleBrightnessSlider(
                value: Binding(
                    get: { item.brightness },
                    set: { manager.setBrightness(for: item.id, to: $0) }
                ),
                iconName: manager.isBrightnessLocked
                    ? "lock.fill"
                    : (item.brightness < 0.35 ? "sun.min.fill" : "sun.max.fill"),
                accentColor: Color.white.opacity(0.86),
                isDisabled: manager.isBrightnessLocked
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }

    private var extraDimControl: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Extra Dim Shade", systemImage: "moon.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.indigo)
                Spacer()
                Text("-\(Int((manager.extraDimStrength * 100).rounded()))%")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            CapsuleBrightnessSlider(
                value: $manager.extraDimStrength,
                iconName: "moon.fill",
                accentColor: Color.indigo.opacity(0.82),
                iconColor: Color.white.opacity(0.92)
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.indigo.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.indigo.opacity(0.22), lineWidth: 0.75)
        )
    }

    private var nightShiftControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sunset.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(nightShift.isEnabled ? Color.orange : Color.secondary)

                Text("Night Shift")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)

                Spacer()

                if nightShift.isEnabled {
                    Text("\(Int((nightShift.strength * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Toggle("", isOn: Binding(
                    get: { nightShift.isEnabled },
                    set: { enabled in
                        withAnimation(.easeInOut(duration: 0.16)) {
                            nightShift.setEnabled(enabled)
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            if nightShift.isEnabled {
                CapsuleBrightnessSlider(
                    value: Binding(
                        get: { nightShift.strength },
                        set: { nightShift.setStrength($0) }
                    ),
                    iconName: "thermometer.sun.fill",
                    accentColor: Color.orange.opacity(0.86),
                    iconColor: Color.white.opacity(0.95)
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(nightShift.isEnabled ? Color.orange.opacity(0.09) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    nightShift.isEnabled ? Color.orange.opacity(0.28) : Color.primary.opacity(0.06),
                    lineWidth: 0.75
                )
        )
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
            Text("No active displays detected")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            Button {
                manager.refreshDisplays(rediscoverHardware: true)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                    Text(manager.isRefreshing ? "Scanning..." : "Refresh")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(manager.isRefreshing)

            Spacer()

            Button {
                toggleLaunchAtLogin()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: launchAtLogin ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(launchAtLogin ? Color.accentColor : Color.secondary)
                    Text("Login")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help("Start Luma automatically when you log in")

            Text("·")
                .foregroundStyle(.quaternary)

            Button {
                onQuit()
            } label: {
                Text("Quit")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q", modifiers: .command)
        }
        .onAppear {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    private func toggleLaunchAtLogin() {
        do {
            if launchAtLogin {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }
}
