#if os(iOS)
import UIKit

/// A finger tap at a point of a hosted window, so a test can show which control gets it.
///
/// The finger's down and up go in as digitizer events, where the system's own come in, and
/// UIKit does the hit testing. SwiftUI's gestures ignore a `UITouch` put together by hand
/// (the kind `SweepWindow` sends to an alert button). Returns what was missing when this
/// system cannot send one.
@MainActor
enum HostedTap {
    static func send(at point: CGPoint, in window: UIWindow) async throws -> String {
        typealias ContextID = @convention(c) (AnyObject, Selector) -> UInt32
        typealias SetInfo = @convention(c) (AnyObject, UInt32, Bool, Bool, CFString?, Double, Float) -> Void
        let contextID = Selector(("_contextId"))
        let enqueue = Selector(("_enqueueHIDEvent:"))
        guard let readContext = class_getInstanceMethod(object_getClass(window), contextID) else {
            return "missing _contextId"
        }
        guard UIApplication.shared.responds(to: enqueue) else { return "missing _enqueueHIDEvent:" }
        guard let setInfo = symbol("BKSHIDEventSetDigitizerInfo", as: SetInfo.self) else {
            return "missing BKSHIDEventSetDigitizerInfo"
        }
        let context = unsafeBitCast(method_getImplementation(readContext), to: ContextID.self)(window, contextID)
        for touching in [true, false] {
            guard let event = digitizerEvent(at: point, touching: touching) else { return "no digitizer event" }
            setInfo(event, context, false, false, nil, 0, 0)
            _ = UIApplication.shared.perform(enqueue, with: event)
            try await Task.sleep(for: .milliseconds(80))
        }
        // Longer than a double tap: each one is a first tap.
        try await Task.sleep(for: .milliseconds(500))
        return "sent \(point)"
    }

    /// A hand event holding one finger, from IOKit's functions, which have no public header.
    private static func digitizerEvent(at point: CGPoint, touching: Bool) -> AnyObject? {
        typealias CreateHand = @convention(c) (
            CFAllocator?, UInt64, UInt32, UInt32, UInt32, UInt32, UInt32,
            Double, Double, Double, Double, Double, Bool, Bool, UInt32
        ) -> UnsafeMutableRawPointer?
        typealias CreateFinger = @convention(c) (
            CFAllocator?, UInt64, UInt32, UInt32, UInt32,
            Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Bool, Bool, UInt32
        ) -> UnsafeMutableRawPointer?
        typealias SetInteger = @convention(c) (UnsafeMutableRawPointer, UInt32, Int) -> Void
        typealias Append = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32) -> Void
        guard let createHand = symbol("IOHIDEventCreateDigitizerEvent", as: CreateHand.self),
              let createFinger = symbol("IOHIDEventCreateDigitizerFingerEventWithQuality", as: CreateFinger.self),
              let setInteger = symbol("IOHIDEventSetIntegerValue", as: SetInteger.self),
              let append = symbol("IOHIDEventAppendEvent", as: Append.self)
        else { return nil }
        let time = mach_absolute_time()
        let handKind: UInt32 = 3
        let touchMask: UInt32 = 2
        let rangeAndTouchMask: UInt32 = 3
        let isDisplayIntegrated: UInt32 = 0xB0019
        // Nearly a point, so a wide finger cannot stand in for a tall control.
        let radius = 0.1
        guard let hand = createHand(
            kCFAllocatorDefault, time, handKind, 0, 0, touchMask, 0, 0, 0, 0, 0, 0, false, touching, 0
        ), let finger = createFinger(
            kCFAllocatorDefault, time, 1, 2, rangeAndTouchMask,
            point.x, point.y, 0, 0, 0, radius, radius, 1, 1, 1, touching, touching, 0
        ) else { return nil }
        setInteger(hand, isDisplayIntegrated, 1)
        setInteger(finger, isDisplayIntegrated, 1)
        append(hand, finger, 0)
        Unmanaged<AnyObject>.fromOpaque(finger).release()
        return Unmanaged<AnyObject>.fromOpaque(hand).takeRetainedValue()
    }

    private static func symbol<Function>(_ name: String, as type: Function.Type) -> Function? {
        let everyImage = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        return dlsym(everyImage, name).map { unsafeBitCast($0, to: type) }
    }
}
#endif
