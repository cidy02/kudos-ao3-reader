import UIKit
import XCTest

/// Walks a list of screens (CAPTURES, a file on the Mac) and saves a picture of each into OUT.
/// It proves nothing: a step that can't be taken is noted, and the next one goes on.
final class CaptureTests: XCTestCase {
    private struct Capture: Decodable { let name: String; let args: [String]; let steps: [String]? }
    private var out = URL(fileURLWithPath: "/tmp")
    private let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")

    override func setUp() {
        continueAfterFailure = true
        Self.dontWaitForStillness
    }

    /// The test host waits until nothing moves before every step, up to a minute where something always does.
    /// These pictures wait for a fixed time of their own instead.
    private static let dontWaitForStillness: Void = {
        guard let process = NSClassFromString("XCUIApplicationProcess") else { return }
        if let method = class_getInstanceMethod(process, NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:")) {
            let nothing: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
            method_setImplementation(method, imp_implementationWithBlock(nothing))
        }
        let both = NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:isPreEvent:")
        if let method = class_getInstanceMethod(process, both) {
            let nothing: @convention(block) (AnyObject, Bool, Bool) -> Void = { _, _, _ in }
            method_setImplementation(method, imp_implementationWithBlock(nothing))
        }
    }()

    func testCaptures() throws {
        let environment = ProcessInfo.processInfo.environment
        let list = try XCTUnwrap(environment["CAPTURES"])
        out = URL(fileURLWithPath: try XCTUnwrap(environment["OUT"]))
        let captures = try JSONDecoder().decode([Capture].self, from: Data(contentsOf: URL(fileURLWithPath: list)))
        let start = Date()
        for capture in captures {
            let began = Date()
            autoreleasepool { run(capture) }
            note("took \(capture.name) \(Int(Date().timeIntervalSince(began))) s, \(Int(Date().timeIntervalSince(start))) s in all")
        }
    }

    private func run(_ capture: Capture) {
        let app = XCUIApplication()
        app.launchArguments = capture.args
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 60)
        pause(4)
        for step in capture.steps ?? ["shot"] { take(step, capture.name, app) }
    }

    private func take(_ step: String, _ name: String, _ app: XCUIApplication) {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "shot": shoot(value.isEmpty ? name : "\(name)-\(value)")
        case "wait": pause(Double(value) ?? 2)
        case "scroll":
            for index in 1...(Int(value) ?? 1) {
                point(app, 0.5, 0.76).press(
                    forDuration: 0.03, thenDragTo: point(app, 0.5, 0.18), withVelocity: .default, thenHoldForDuration: 0.4
                )
                pause(1)
                shoot("\(name)-s\(index)")
            }
        case "up": app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast); pause(1)
        case "tap": if let target = find(value, app) { target.tap(); pause(2) } else { missing(name, step, app) }
        case "tapif": if let target = find(value, app, quietly: true) { target.tap(); pause(2) }
        case "hold":
            if let target = find(value, app) { target.press(forDuration: 1.2); pause(2) } else { missing(name, step, app) }
        case "swipeleft", "swiperight":
            guard let target = find(value, app) else { missing(name, step, app); return }
            let left = parts[0] == "swipeleft"
            target.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.85 : 0.15, dy: 0.5)).press(
                forDuration: 0.05,
                thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.35 : 0.65, dy: 0.5)),
                withVelocity: .slow, thenHoldForDuration: 0.2
            )
            pause(1.5)
        case "seek":
            for _ in 0..<14 {
                if let target = find(value, app, quietly: true), target.isHittable { break }
                point(app, 0.5, 0.7).press(
                    forDuration: 0.03, thenDragTo: point(app, 0.5, 0.35), withVelocity: .default, thenHoldForDuration: 0.3
                )
            }
            pause(1)
        case "back": app.buttons["BackButton"].firstMatch.tap(); pause(2)
        case "point":
            let xy = value.split(separator: ",").compactMap { Double($0) }
            point(app, xy[0], xy[1]).tap(); pause(1.5)
        case "drag":
            let v = value.split(separator: ",").compactMap { Double($0) }
            point(app, v[0], v[1]).press(forDuration: 0.05, thenDragTo: point(app, v[2], v[3])); pause(1.5)
        case "slowdrag":
            // from x, y to x, y at a reader's slow speed, held for so long before letting go
            let v = value.split(separator: ",").compactMap { Double($0) }
            point(app, v[0], v[1]).press(
                forDuration: 0.05, thenDragTo: point(app, v[2], v[3]), withVelocity: XCUIGestureVelocity(140),
                thenHoldForDuration: v.count > 4 ? v[4] : 0.1
            )
            pause(1.5)
        case "flick":
            let v = value.split(separator: ",").compactMap { Double($0) }
            point(app, v[0], v[1]).press(
                forDuration: 0.02, thenDragTo: point(app, v[2], v[3]), withVelocity: .fast, thenHoldForDuration: 0
            )
            pause(1.5)
        case "type": app.typeText(value); pause(1)
        case "tree": print("TREE-START \(name)\n\(app.debugDescription)\nTREE-END")
        case "labels": labels(name, app)
        case "settings": inSettings(value, name)
        case "app": app.activate(); pause(2)
        default: note("\(name): no such step \(step)")
        }
    }

    /// Steps in the phone's own Settings, separated by ">": a word to tap, "shot", "tree", or "slide=0.0".
    private func inSettings(_ steps: String, _ name: String) {
        settings.terminate()
        settings.launch()
        pause(2)
        for step in steps.split(separator: ">").map(String.init) {
            if step == "shot" { shoot("\(name)-settings"); continue }
            if step == "tree" { print("TREE-START \(name) settings\n\(settings.debugDescription)\nTREE-END"); continue }
            if step.hasPrefix("slide=") {
                let slider = settings.sliders.firstMatch
                if slider.waitForExistence(timeout: 5) { slider.adjust(toNormalizedSliderPosition: CGFloat(Double(step.dropFirst(6)) ?? 0)) }
                else { note("\(name): no slider in Settings") }
                pause(1); continue
            }
            for _ in 0..<8 {
                if let row = find(step, settings, quietly: true), row.isHittable { break }
                settings.swipeUp(velocity: .slow)
            }
            if let row = find(step, settings, quietly: true) { row.tap(); pause(2) } else { note("\(name): no \(step) in Settings") }
        }
    }

    private func find(_ label: String, _ app: XCUIApplication, quietly: Bool = false) -> XCUIElement? {
        let exact = NSPredicate(format: "label == %@ OR identifier == %@", label, label)
        let begins = NSPredicate(format: "label BEGINSWITH[c] %@", label)
        let kinds: [XCUIElementQuery] = [app.buttons, app.switches, app.cells, app.staticTexts, app.descendants(matching: .any)]
        for attempt in 0..<(quietly ? 1 : 3) {
            for predicate in [exact, begins] {
                for kind in kinds {
                    let matches = kind.matching(predicate)
                    let count = min(matches.count, 4)
                    for index in 0..<count {
                        let element = matches.element(boundBy: index)
                        if element.exists, element.isHittable { return element }
                    }
                }
            }
            if attempt < 2, !quietly { pause(1.5) }
        }
        return nil
    }

    private func missing(_ name: String, _ step: String, _ app: XCUIApplication) {
        note("\(name): can't \(step)")
        labels(name, app)
    }

    /// What can be pressed on this screen, as VoiceOver reads it.
    private func labels(_ name: String, _ app: XCUIApplication) {
        let all = app.buttons.allElementsBoundByIndex.prefix(60).map { $0.label.prefix(60).replacingOccurrences(of: "\n", with: " ") }
        note("\(name) buttons: \(all.joined(separator: " | "))")
    }

    private func shoot(_ name: String) {
        let picture = XCUIScreen.main.screenshot()
        do { try picture.pngRepresentation.write(to: out.appendingPathComponent("\(name).png")) } catch {
            let attachment = XCTAttachment(screenshot: picture)
            attachment.name = "shot-\(name)"; attachment.lifetime = .keepAlways
            add(attachment)
            note("\(name): \(error)")
        }
    }

    private func point(_ app: XCUIApplication, _ x: Double, _ y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }
    private func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
    private func note(_ text: String) { print("NOTE \(text)") }
}
