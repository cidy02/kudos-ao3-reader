import SwiftUI

/// How the reader opens, on every platform: the skeleton gives way to the page and its position
/// controls in one fade, on the app's skeleton handoff clock. Reduce Motion keeps a shorter fade,
/// because a fade has no movement.
enum ReaderOpeningFade {
    static func duration(reduceMotion: Bool) -> TimeInterval {
        SkeletonHandoffTiming.fadeDuration(reduceMotion: reduceMotion)
    }

    static func animation(reduceMotion: Bool) -> Animation {
        .easeOut(duration: duration(reduceMotion: reduceMotion))
    }

    /// The cover is there at once and only its removal fades, so the page never shows through early.
    static var cover: AnyTransition {
        .asymmetric(insertion: .identity, removal: .opacity)
    }
}
