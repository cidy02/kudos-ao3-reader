import SwiftUI

/// The Resume ring's filled part. Back from a book it runs from where it stood
/// to where it is now; it is simply there at launch, in Low Power Mode and
/// with Reduce Motion.
struct ResumeRingArc: View {
    let fraction: Double
    let lineWidth: CGFloat
    /// False for a download, which redraws itself every frame.
    let isReading: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn: Double?
    @State private var isOnScreen = false

    var body: some View {
        Circle()
            .trim(from: 0, to: isReading ? drawn ?? fraction : fraction)
            .stroke(Color.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .onAppear {
                isOnScreen = true
                catchUp()
            }
            .onDisappear { isOnScreen = false }
            .onChange(of: fraction) {
                if isOnScreen { catchUp() }
            }
    }

    private func catchUp() {
        guard isReading else { return }
        let animates = Self.animates(from: drawn, to: fraction, reduceMotion: reduceMotion,
                                     lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        withAnimation(animates ? .easeInOut(duration: 0.5) : nil) {
            drawn = fraction
        }
    }

    /// Only a ring already drawn once, and only when its value moved.
    nonisolated static func animates(from drawn: Double?, to fraction: Double,
                                     reduceMotion: Bool, lowPower: Bool) -> Bool {
        guard let drawn, !reduceMotion, !lowPower else { return false }
        return drawn != fraction
    }
}
