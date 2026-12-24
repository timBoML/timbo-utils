import Foundation
import CoreGraphics

/// Dynamic wrapper around Apple's private DisplayServices.framework
/// for native hardware brightness control on built-in and Apple external displays.
final class DisplayServicesBridge: @unchecked Sendable {
    static let shared = DisplayServicesBridge()

    private typealias CanChangeFn = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private let handle: UnsafeMutableRawPointer?
    private let canChangeFn: CanChangeFn?
    private let getBrightnessFn: GetBrightnessFn?
    private let setBrightnessFn: SetBrightnessFn?

    private init() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        let h = dlopen(path, RTLD_NOW)
        self.handle = h
        self.canChangeFn = h.flatMap { dlsym($0, "DisplayServicesCanChangeBrightness") }
            .map { unsafeBitCast($0, to: CanChangeFn.self) }
        self.getBrightnessFn = h.flatMap { dlsym($0, "DisplayServicesGetBrightness") }
            .map { unsafeBitCast($0, to: GetBrightnessFn.self) }
        self.setBrightnessFn = h.flatMap { dlsym($0, "DisplayServicesSetBrightness") }
            .map { unsafeBitCast($0, to: SetBrightnessFn.self) }
    }

    func canControl(displayID: CGDirectDisplayID) -> Bool {
        guard let canChangeFn else { return false }
        if canChangeFn(displayID) {
            return true
        }
        // Some Apple displays return false from CanChangeBrightness even when Get succeeds.
        return getBrightness(displayID: displayID) != nil
    }

    func getBrightness(displayID: CGDirectDisplayID) -> Float? {
        guard let getBrightnessFn else { return nil }
        var value: Float = 0
        let status = getBrightnessFn(displayID, &value)
        guard status == 0, value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }

    @discardableResult
    func setBrightness(displayID: CGDirectDisplayID, value: Float) -> Bool {
        guard let setBrightnessFn else { return false }
        let clamped = min(max(value, 0), 1)
        return setBrightnessFn(displayID, clamped) == 0
    }
}
