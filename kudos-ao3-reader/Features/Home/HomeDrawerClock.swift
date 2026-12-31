import QuartzCore
import SwiftUI

/// Calls back before every new frame until it is stopped.
///
/// The sidebar keeps its own time instead of asking `withAnimation` for a spring. SwiftUI adds a new
/// value to a spring that is under way and does not end it, so a page caught half way would leave the
/// finger, and one that had to be back at once would still travel. Here the page is always exactly where
/// `progress` says, and nothing goes on after `stop()`.
protocol HomeDrawerClock: AnyObject {
    /// Replaces what ran before. `frame` gets the seconds since the first frame.
    func run(_ frame: @escaping (TimeInterval) -> Void)
    func stop()
}

#if os(iOS)
/// The screen's own beat.
final class HomeDrawerDisplayClock: NSObject, HomeDrawerClock {
    private var link: CADisplayLink?
    private var frame: ((TimeInterval) -> Void)?
    private var start: CFTimeInterval?

    func run(_ frame: @escaping (TimeInterval) -> Void) {
        stop()
        self.frame = frame
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Also lets go of `self`: a running link holds on to its target.
    func stop() {
        link?.invalidate()
        link = nil
        frame = nil
        start = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        let start = start ?? link.timestamp
        self.start = start
        frame?(link.targetTimestamp - start)
    }
}
#endif
