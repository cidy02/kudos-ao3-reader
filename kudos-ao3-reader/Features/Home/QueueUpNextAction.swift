import Foundation

/// Start versus Resume for a queue's up-next work. Home's queue card and the
/// queue page's Up next card both call this. `readingProgress` is not the
/// signal: it guesses 1/N from the chapter count for a work never opened.
/// A last-opened date survives clearing positions and cannot be used to resume.
/// `SavedWork.hasReadingPosition` is the same rule `startedReadingProgress` uses,
/// so "Start" never stands beside a progress ring.
enum QueueUpNextAction {
    static func continues(_ work: SavedWork?) -> Bool {
        work?.hasReadingPosition ?? false
    }

    static func title(for work: SavedWork?) -> String {
        continues(work) ? "Resume" : "Start"
    }
}
