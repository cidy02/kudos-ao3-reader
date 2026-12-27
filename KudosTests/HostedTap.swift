#if os(iOS)
import UIKit

/// A finger tap at a point of a hosted window, so a test can show which control gets it.
///
/// SwiftUI's own gestures ignore a bare `UITouch` (the kind `SweepWindow` sends to an alert
/// button). They need a digitizer event behind it, as a real finger has. Returns what was
/// missing when this system cannot build one.
@MainActor
enum HostedTap {
    static func send(at point: CGPoint, in window: UIWindow) -> String {
        guard let view = window.hitTest(point, with: nil) else { return "nothing at \(point)" }
        let touchesEvent = Selector(("_touchesEvent"))
        guard UIApplication.shared.responds(to: touchesEvent),
              let event = UIApplication.shared.perform(touchesEvent)?.takeUnretainedValue() as? UIEvent
        else { return "no touches event" }
        clear(event)

        let touch = UITouch()
        for (name, object) in [("setWindow:", window), ("setView:", view)] {
            guard touch.responds(to: Selector((name))) else { return "missing \(name)" }
            _ = touch.perform(Selector((name)), with: object)
        }
        // Gone from newer systems, which find the view themselves.
        if touch.responds(to: Selector(("setGestureView:"))) {
            _ = touch.perform(Selector(("setGestureView:")), with: view)
        }
        typealias SetInt = @convention(c) (AnyObject, Selector, Int) -> Void
        typealias SetTime = @convention(c) (AnyObject, Selector, Double) -> Void
        typealias SetLocation = @convention(c) (AnyObject, Selector, CGPoint, Bool) -> Void
        typealias AddTouch = @convention(c) (AnyObject, Selector, AnyObject, Bool) -> Void
        let location = Selector(("_setLocationInWindow:resetPrevious:"))
        let add = Selector(("_addTouch:forDelayedDelivery:"))
        guard let setPhase = method("setPhase:", of: touch, as: SetInt.self),
              let setTapCount = method("setTapCount:", of: touch, as: SetInt.self),
              let setTime = method("setTimestamp:", of: touch, as: SetTime.self),
              let setLocation = method("_setLocationInWindow:resetPrevious:", of: touch, as: SetLocation.self),
              let addTouch = method("_addTouch:forDelayedDelivery:", of: event, as: AddTouch.self)
        else { return "missing a touch setter" }

        setTapCount(touch, Selector(("setTapCount:")), 1)
        setLocation(touch, location, point, true)
        for phase in [UITouch.Phase.began, .ended] {
            setPhase(touch, Selector(("setPhase:")), phase.rawValue)
            setTime(touch, Selector(("setTimestamp:")), ProcessInfo.processInfo.systemUptime)
            guard let digitizer = digitizerEvent(at: point, touching: phase == .began) else {
                return "no digitizer event"
            }
            for (target, name) in [(touch as NSObject, "_setHidEvent:"), (event as NSObject, "_setHIDEvent:")] {
                guard target.responds(to: Selector((name))) else { return "missing \(name)" }
                _ = target.perform(Selector((name)), with: digitizer)
            }
            addTouch(event, add, touch, false)
            UIApplication.shared.sendEvent(event)
            // Gesture recognizers answer on the run loop, not inside sendEvent.
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        clear(event)
        return "sent \(point)"
    }

    private static func clear(_ event: UIEvent) {
        let clear = Selector(("_clearTouches"))
        if event.responds(to: clear) { _ = event.perform(clear) }
    }

    private static func method<Function>(_ name: String, of object: NSObject, as type: Function.Type) -> Function? {
        class_getInstanceMethod(object_getClass(object), Selector((name)))
            .map { unsafeBitCast(method_getImplementation($0), to: type) }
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
        guard let hand = createHand(
            kCFAllocatorDefault, time, handKind, 0, 0, touchMask, 0, 0, 0, 0, 0, 0, false, true, 0
        ), let finger = createFinger(
            kCFAllocatorDefault, time, 1, 2, rangeAndTouchMask,
            point.x, point.y, 0, 0, 0, 5, 5, 1, 1, 1, touching, touching, 0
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
