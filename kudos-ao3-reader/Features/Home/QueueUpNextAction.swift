import Foundation

/// Start versus Resume for a queue's up-next work. Home's queue card and the
/// queue page's Up next card both call this. `readingProgress` is not the
/// signal: it guesses 1/N from the chapter count for a work never opened.
enum QueueUpNextAction {
    static func continues(_ work: SavedWork?) -> Bool {
        work?.hasStartedReading == true
    }

    static func title(for work: SavedWork?) -> String {
        continues(work) ? "Resume" : "Start"
    }
}
