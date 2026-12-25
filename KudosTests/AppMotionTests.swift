@testable import Kudos
import SwiftUI
import Testing

@MainActor
struct AppMotionTests {
    @Test func growIsOneSpringAndFadesUnderReduceMotion() {
        #expect(AppMotion.grow.resolved(reduceMotion: false) == .spring(response: 0.44, dampingFraction: 0.88))
        #expect(AppMotion.grow.resolved(reduceMotion: true) == .easeOut(duration: 0.15))
    }

    @Test func pillGlideIsImmediateUnderReduceMotion() {
        #expect(AppMotion.pillGlide.resolved(reduceMotion: false) == .snappy(duration: 0.25))
        #expect(AppMotion.pillGlide.resolved(reduceMotion: true) == nil)
    }

    @Test func motionRunsItsBodyOnceEitherWay() {
        for motion in [AppMotion.grow, .pillGlide] {
            for reduce in [true, false] {
                var runs = 0
                withMotion(motion, reduceMotion: reduce) { runs += 1 }
                #expect(runs == 1)
            }
        }
    }

    #if os(iOS)
    @Test func readerFanUsesTheSharedSpring() {
        #expect(ReaderPhoneFanMenu.morph == AppMotion.grow.full)
    }
    #endif
}
