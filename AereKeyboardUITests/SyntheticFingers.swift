import XCTest

/// Plays exact finger paths: several fingers, overlapping, each with its own points and times.
///
/// `XCUICoordinate` can only do one finger at a time, and it lifts before the next one lands. Two-thumb typing overlaps:
/// the second thumb is down before the first is up. This goes through the event synthesizer XCUITest itself uses (looked
/// up at run time, test code only). `init` returns nil where that isn't available, and callers skip.
@MainActor
final class SyntheticFingers {
    /// One finger: where it is at each moment (seconds from the start of the gesture), and when it lifts.
    struct Finger {
        var samples: [(point: CGPoint, time: TimeInterval)]
        var liftTime: TimeInterval

        /// Lands at `point` at `start`, drifts by `drift` while it is down and lifts after `hold` seconds.
        static func tap(_ point: CGPoint, start: TimeInterval, hold: TimeInterval, drift: CGVector = .zero) -> Finger {
            let steps = drift == .zero ? 0 : max(1, Int(hold / 0.012))
            var samples = [(point, start)]
            for step in 0..<steps {
                let f = CGFloat(step + 1) / CGFloat(steps + 1)
                samples.append((CGPoint(x: point.x + drift.dx * f, y: point.y + drift.dy * f), start + hold * TimeInterval(f)))
            }
            return Finger(samples: samples, liftTime: start + hold)
        }

        /// Runs through `points` in `duration` seconds.
        static func path(_ points: [CGPoint], start: TimeInterval, duration: TimeInterval) -> Finger {
            var samples: [(CGPoint, TimeInterval)] = []
            let perLeg = max(2, Int(duration / 0.012) / max(1, points.count - 1))
            let total = perLeg * (points.count - 1)
            for leg in 0..<(points.count - 1) {
                for step in 0..<perLeg {
                    let f = CGFloat(step) / CGFloat(perLeg)
                    let p = CGPoint(x: points[leg].x + (points[leg + 1].x - points[leg].x) * f,
                                    y: points[leg].y + (points[leg + 1].y - points[leg].y) * f)
                    samples.append((p, start + duration * TimeInterval(leg * perLeg + step) / TimeInterval(total)))
                }
            }
            return Finger(samples: samples, liftTime: start + duration)
        }
    }

    /// `UIInterfaceOrientation` raw value the points are given in. The unfolded Duo's differs from its device
    /// orientation, so `LiveKeyboard.calibrate` finds it by tapping.
    var interfaceOrientation = 1
    /// The display the fingers touch. An iPhone Duo has two; left unset, the events go to the outer one, which is off
    /// while the Duo is unfolded. Set it from the app's window with `useDisplay(of:)`.
    private(set) var displayID: Int64?

    func useDisplay(of element: XCUIElement) {
        guard element.responds(to: NSSelectorFromString("displayID")) else { return }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Int64
        let getter = NSSelectorFromString("displayID")
        displayID = implementation(element, getter, as: Getter.self)(element, getter)
    }

    private let synthesizer: NSObject
    private let recordClass: NSObject.Type
    private let pathClass: NSObject.Type

    init?() {
        guard let record = NSClassFromString("XCSynthesizedEventRecord") as? NSObject.Type,
              let path = NSClassFromString("XCPointerEventPath") as? NSObject.Type else { return nil }
        let getter = NSSelectorFromString("eventSynthesizer")
        guard XCUIDevice.shared.responds(to: getter),
              let synth = XCUIDevice.shared.perform(getter)?.takeUnretainedValue() as? NSObject,
              synth.responds(to: NSSelectorFromString("synthesizeEvent:completion:")),
              record.instancesRespond(to: NSSelectorFromString("initWithName:interfaceOrientation:")),
              record.instancesRespond(to: NSSelectorFromString("addPointerEventPath:")),
              path.instancesRespond(to: NSSelectorFromString("initForTouchAtPoint:offset:")),
              path.instancesRespond(to: NSSelectorFromString("moveToPoint:atOffset:")),
              path.instancesRespond(to: NSSelectorFromString("liftUpAtOffset:")) else { return nil }
        synthesizer = synth
        recordClass = record
        pathClass = path
    }

    private func allocate(_ type: NSObject.Type) -> NSObject {
        (type as AnyObject).perform(NSSelectorFromString("alloc")).takeUnretainedValue() as! NSObject
    }

    private func implementation<T>(_ object: NSObject, _ selector: Selector, as type: T.Type) -> T {
        unsafeBitCast(object.method(for: selector), to: type)
    }

    private func makeRecord(_ fingers: [Finger]) -> NSObject {
        typealias InitRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> Unmanaged<AnyObject>
        typealias InitPath = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Unmanaged<AnyObject>
        typealias Move = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
        typealias Lift = @convention(c) (AnyObject, Selector, Double) -> Void
        typealias InitOnDisplay = @convention(c) (AnyObject, Selector, NSString, Int64, Int) -> Unmanaged<AnyObject>
        let initRecord = NSSelectorFromString("initWithName:interfaceOrientation:")
        let initOnDisplay = NSSelectorFromString("initWithName:displayID:interfaceOrientation:")
        let blankRecord = allocate(recordClass)
        let made: Unmanaged<AnyObject>
        if let displayID, blankRecord.responds(to: initOnDisplay) {
            made = implementation(blankRecord, initOnDisplay, as: InitOnDisplay.self)(blankRecord, initOnDisplay, "fingers",
                                                                                      displayID, interfaceOrientation)
        } else {
            made = implementation(blankRecord, initRecord, as: InitRecord.self)(blankRecord, initRecord, "fingers",
                                                                                interfaceOrientation)
        }
        let record = made.takeUnretainedValue() as! NSObject
        for finger in fingers {
            guard let first = finger.samples.first else { continue }
            let initPath = NSSelectorFromString("initForTouchAtPoint:offset:")
            let blank = allocate(pathClass)
            let path = implementation(blank, initPath, as: InitPath.self)(blank, initPath, first.point, first.time)
                .takeUnretainedValue() as! NSObject
            let move = NSSelectorFromString("moveToPoint:atOffset:"), lift = NSSelectorFromString("liftUpAtOffset:")
            for sample in finger.samples.dropFirst() {
                implementation(path, move, as: Move.self)(path, move, sample.point, sample.time)
            }
            implementation(path, lift, as: Lift.self)(path, lift, finger.liftTime)
            _ = record.perform(NSSelectorFromString("addPointerEventPath:"), with: path)
        }
        return record
    }

    /// Starts the gesture and returns at once, so a test can fold, rotate or leave the app while a finger is down.
    func start(_ fingers: [Finger]) -> XCTestExpectation {
        typealias Completion = @convention(block) (Bool, NSError?) -> Void
        typealias Synthesize = @convention(c) (AnyObject, Selector, AnyObject, Completion) -> Bool
        let done = XCTestExpectation(description: "gesture played")
        let selector = NSSelectorFromString("synthesizeEvent:completion:")
        let completion: Completion = { _, error in
            if let error { NSLog("SyntheticFingers: %@", error) }
            done.fulfill()
        }
        _ = implementation(synthesizer, selector, as: Synthesize.self)(synthesizer, selector, makeRecord(fingers), completion)
        return done
    }

    /// Plays the gesture to its end.
    func play(_ fingers: [Finger]) {
        let length = fingers.map(\.liftTime).max() ?? 0
        _ = XCTWaiter.wait(for: [start(fingers)], timeout: length + 10)
    }
}
