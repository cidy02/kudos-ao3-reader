#if KUDOS_SPEED && os(iOS)
import Darwin
import Foundation
import os
import QuartzCore
import UIKit

/// Times the main thread from its own run loop. A stretch from "the loop woke up" to "the loop went
/// back to sleep" is time in which the app cannot answer a touch, whatever kept it: a query, a layout
/// pass, a file read or a lock. Functions are never timed on their own here.
///
/// Speed builds only (KUDOS_SPEED). See Scripts/speed/README.md.
nonisolated final class SpeedMonitor: @unchecked Sendable {
    static let shared = SpeedMonitor()

    /// One unbroken stretch of main-thread work, in milliseconds since boot.
    struct Busy: Sendable {
        var start: Double
        var end: Double
        var length: Double { end - start }
    }

    private struct State {
        var busy: [Busy] = []
        var busySince: Double?
        var mainThread: thread_act_t = 0
        var processStart: Double = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000 }

    /// Must be the first thing the app does, on the main thread.
    func start() {
        let processStart = Self.processStartTime()
        let port = mach_thread_self()
        state.withLock {
            $0.mainThread = port
            $0.processStart = processStart
            // Everything before the first sleep belongs to the launch.
            $0.busySince = processStart
        }
        let wake = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.entry.rawValue, true, CFIndex.min
        ) { [state] _, _ in
            let time = SpeedMonitor.now()
            state.withLock { if $0.busySince == nil { $0.busySince = time } }
        }
        // Last in line, so Core Animation's commit counts as work.
        let sleep = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max
        ) { [state] _, _ in
            let time = SpeedMonitor.now()
            state.withLock {
                guard let since = $0.busySince else { return }
                $0.busySince = nil
                // Under a tenth of a millisecond is the loop turning over.
                if time - since > 0.1 { $0.busy.append(Busy(start: since, end: time)) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), wake, .commonModes)
        CFRunLoopAddObserver(CFRunLoopGetMain(), sleep, .commonModes)
    }

    var processStart: Double { state.withLock { $0.processStart } }

    /// Work overlapping the window, clipped to it. A stretch still running counts up to `end`.
    func busy(from start: Double, to end: Double) -> [Busy] {
        state.withLock { state in
            var spans = state.busy.filter { $0.end > start && $0.start < end }
            if let since = state.busySince, since < end { spans.append(Busy(start: since, end: end)) }
            return spans.map { Busy(start: max($0.start, start), end: min($0.end, end)) }
        }
    }

    /// Waits until, for `quiet` ms, no stretch of `stall` ms or more has run and the whole process has used less
    /// than a quarter of one core, at least `window` ms after `start`. The second half matters: a step whose work
    /// moved to the background isn't over until that work has landed on screen. Polls away from the main thread,
    /// so waiting adds no main-thread work. Returns the time it stopped at, and false if `cap` ran out first.
    @concurrent
    func settled(
        since start: Double, window: Double, stall: Double = 50, quiet: Double = 700, cap: Double = 90_000
    ) async -> (end: Double, quiet: Bool) {
        var used: [(time: Double, cpu: Double)] = []
        while true {
            try? await Task.sleep(for: .milliseconds(20))
            let time = Self.now()
            used.append((time, Self.processCPU()))
            while used.count > 2, time - used[1].time >= quiet { used.removeFirst() }
            let isBusyElsewhere = time - start < 20_000
                && (time - used[0].time < quiet || used[used.count - 1].cpu - used[0].cpu > quiet / 4)
            let lastStall = state.withLock { state -> Double in
                if let since = state.busySince, time - since >= stall { return time }
                return state.busy.last { $0.end > start && $0.length >= stall }?.end ?? start
            }
            if time - start >= window, time - lastStall >= quiet, !isBusyElsewhere { return (time, true) }
            if time - start >= cap { return (time, false) }
        }
    }

    // MARK: Counters

    /// CPU time the main thread has used, in ms. Unlike wall time it doesn't grow when another program
    /// takes the processor, so it is the steadier number on a shared computer.
    func mainThreadCPU() -> Double {
        let port = state.withLock { $0.mainThread }
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds + info.system_time.seconds) * 1_000
            + Double(info.user_time.microseconds + info.system_time.microseconds) / 1_000
    }

    /// CPU time of every thread, in ms, so work moved to the background still shows.
    static func processCPU() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1_000
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000
    }

    /// The figure iOS judges an app's memory by, in MB, and its highest value so far.
    static func memory() -> (now: Double, peak: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (
            Double(info.phys_footprint) / 1_048_576,
            Double(max(info.ledger_phys_footprint_peak, 0)) / 1_048_576
        )
    }

    private static func processStartTime() -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0 else { return now() }
        let started = info.kp_proc.p_starttime
        var wall = timeval()
        gettimeofday(&wall, nil)
        let elapsed = Double(wall.tv_sec - started.tv_sec) * 1_000
            + Double(wall.tv_usec - started.tv_usec) / 1_000
        return now() - max(0, elapsed)
    }
}

/// Calls back once per screen refresh. Runs only while a step needs it.
@MainActor
final class SpeedFrameClock: NSObject {
    private var link: CADisplayLink?
    private var onFrame: ((CADisplayLink) -> Void)?

    func start(_ onFrame: @escaping (CADisplayLink) -> Void) {
        self.onFrame = onFrame
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        onFrame = nil
    }

    @objc private func tick(_ link: CADisplayLink) { onFrame?(link) }

    /// Returns at the refresh after the current one, when what was just changed has been committed.
    static func nextFrame() async {
        let clock = SpeedFrameClock()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var frames = 0
            clock.start { _ in
                frames += 1
                guard frames == 2 else { return }
                clock.stop()
                continuation.resume()
            }
        }
    }
}
#endif
