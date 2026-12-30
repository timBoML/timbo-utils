import Foundation
import ObjectiveC
import Combine

/// Dynamic bridge to Apple's private CoreBrightness.framework (`CBBlueLightClient`)
/// for controlling macOS Night Shift (enable/disable and color warmth strength).
@MainActor
final class NightShiftController: ObservableObject {
    @Published private(set) var isSupported: Bool = false
    @Published private(set) var isEnabled: Bool = false
    @Published private(set) var strength: Float = 0.5

    private let client: NSObject?
    private let getStatusSel = NSSelectorFromString("getBlueLightStatus:")
    private let setEnabledSel = NSSelectorFromString("setEnabled:")
    private let getStrengthSel = NSSelectorFromString("getStrength:")
    private let setStrengthCommitSel = NSSelectorFromString("setStrength:commit:")
    private let setNotificationBlockSel = NSSelectorFromString("setStatusNotificationBlock:")

    private typealias SupportsFn = @convention(c) (AnyClass, Selector) -> ObjCBool
    private typealias GetStatusFn = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> ObjCBool
    private typealias SetEnabledFn = @convention(c) (AnyObject, Selector, ObjCBool) -> ObjCBool
    private typealias GetStrengthFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<Float>) -> ObjCBool
    private typealias SetStrengthFn = @convention(c) (AnyObject, Selector, Float, ObjCBool) -> ObjCBool
    private typealias SetNotificationBlockFn = @convention(c) (AnyObject, Selector, AnyObject?) -> Void

    init() {
        let path = "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
        guard dlopen(path, RTLD_NOW) != nil,
              let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type else {
            self.client = nil
            self.isSupported = false
            return
        }

        let supportsSel = NSSelectorFromString("supportsBlueLightReduction")
        var supported = false
        if cls.responds(to: supportsSel) {
            let imp = cls.method(for: supportsSel)
            let fn = unsafeBitCast(imp, to: SupportsFn.self)
            supported = fn(cls, supportsSel).boolValue
        }

        guard supported else {
            self.client = nil
            self.isSupported = false
            return
        }

        let instance = cls.init()
        self.client = instance
        self.isSupported = true

        refresh()
        registerStatusNotifications()
    }

    deinit {
        if let client, client.responds(to: setNotificationBlockSel) {
            let imp = client.method(for: setNotificationBlockSel)
            let fn = unsafeBitCast(imp, to: SetNotificationBlockFn.self)
            fn(client, setNotificationBlockSel, nil)
        }
    }

    /// Reads the current Night Shift enabled state and warmth strength from macOS.
    func refresh() {
        guard let client, isSupported else { return }

        if client.responds(to: getStatusSel) {
            let imp = client.method(for: getStatusSel)
            let fn = unsafeBitCast(imp, to: GetStatusFn.self)
            // StatusData layout (40 bytes):
            // offset 0: BOOL active
            // offset 1: BOOL enabled
            // offset 2: BOOL sunSchedulePermitted
            // offset 4: int32 mode
            // offset 8..23: Schedule (4 x int32)
            // offset 24..31: uint64 disableFlags
            // offset 32: BOOL available
            var buffer = [UInt8](repeating: 0, count: 64)
            let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return false }
                return fn(client, getStatusSel, base).boolValue
            }
            if ok {
                let enabledNow = buffer[1] != 0
                if isEnabled != enabledNow {
                    isEnabled = enabledNow
                }
            }
        }

        if client.responds(to: getStrengthSel) {
            let imp = client.method(for: getStrengthSel)
            let fn = unsafeBitCast(imp, to: GetStrengthFn.self)
            var value: Float = strength
            if fn(client, getStrengthSel, &value).boolValue, value.isFinite {
                let clamped = min(max(value, 0), 1)
                if abs(strength - clamped) > 0.002 {
                    strength = clamped
                }
            }
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard let client, isSupported, client.responds(to: setEnabledSel) else { return }
        let imp = client.method(for: setEnabledSel)
        let fn = unsafeBitCast(imp, to: SetEnabledFn.self)
        if fn(client, setEnabledSel, ObjCBool(enabled)).boolValue {
            isEnabled = enabled
        } else {
            refresh()
        }
    }

    func toggle() {
        setEnabled(!isEnabled)
    }

    func setStrength(_ value: Float) {
        guard let client, isSupported, client.responds(to: setStrengthCommitSel) else { return }
        let clamped = min(max(value, 0), 1)
        let imp = client.method(for: setStrengthCommitSel)
        let fn = unsafeBitCast(imp, to: SetStrengthFn.self)
        if fn(client, setStrengthCommitSel, clamped, ObjCBool(true)).boolValue {
            strength = clamped
        }
    }

    private func registerStatusNotifications() {
        guard let client, client.responds(to: setNotificationBlockSel) else { return }
        let block: @convention(block) () -> Void = { [weak self] in
            Task { @MainActor in
                self?.refresh()
            }
        }
        let imp = client.method(for: setNotificationBlockSel)
        let fn = unsafeBitCast(imp, to: SetNotificationBlockFn.self)
        fn(client, setNotificationBlockSel, unsafeBitCast(block, to: AnyObject.self))
    }
}
