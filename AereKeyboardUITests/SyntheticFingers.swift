import XCTest

/// Plays exact finger paths: several fingers, overlapping, each with its own points and times.
///
/// `XCUICoordinate` takes about a second per tap and can't be left running while the test does something else. The iOS 27.3
/// simulator doesn't keep fingers apart that land and lift at different moments (it ends one at the other's place), so
/// play overlapping thumbs in `TouchStormTests`, not here. This goes through the event synthesizer XCUITest itself uses (looked
/// up at run time, test code only). `init` returns nil where that isn't available, and callers skip.
@MainActor
final class SyntheticFingers {
    /// One finger: where it is at each moment (seconds from the start of the gesture), and when it lifts.
    struct Finger {
        /// Points closer in time than about a frame make the simulator deliver the whole gesture at once.
        static let sampleGap: TimeInterval = 0.036

        var samples: [(point: CGPoint, time: TimeInterval)]
        var liftTime: TimeInterval

        /// Lands at `point` at `start`, drifts by `drift` while it is down and lifts after `hold` seconds.
        static func tap(_ point: CGPoint, start: TimeInterval, hold: TimeInterval, drift: CGVector = .zero) -> Finger {
            let steps = drift == .zero ? 0 : max(1, Int(hold / sampleGap) - 1)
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
            let perLeg = max(2, Int(duration / sampleGap) / max(1, points.count - 1))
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

    /// What XCUITest puts in the record of a touch of its own: the display (an iPhone Duo has two, and an event without one
    /// goes to the outer screen, which is off while the Duo is unfolded), the orientation, the app's process and window.
    /// Our gestures only land with the same, so `calibrate` copies them from an ordinary tap.
    private var template: NSObject?
    /// From the app's window to the points the events are given in: XCUITest converts to the display's own coordinates.
    private var toDisplay = CGAffineTransform.identity
    /// What the synthesizer returned for the gesture being played: it has to be kept until the end.
    private var handle: AnyObject?
    /// Set where only ordinary XCUITest touches arrive: plays each finger alone, one after the other.
    var oneAtATime: ((Finger) -> Void)?
    /// What the synthesizer said about the last gesture it refused.
    private(set) var lastError: String?

    var summary: String {
        guard let template else { return "no ordinary tap seen" }
        return ["displayID", "interfaceOrientation", "parentWindowSize", "targetProcessID", "systemAutomationProperties"]
            .map { "\($0) \(template.value(forKey: $0) ?? "nil")" }.joined(separator: ", ") + ", points \(summaryOfPoints)"
    }

    /// Has `ordinaryTap` tap three points (not on one line) and keeps what XCUITest sent for them.
    func calibrate(_ points: [CGPoint], ordinaryTap: (CGPoint) -> Void) {
        let selector = NSSelectorFromString("synthesizeEvent:completion:")
        guard let method = class_getInstanceMethod(type(of: synthesizer), selector) else { return }
        let originalIMP = method_getImplementation(method)
        typealias Original = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> AnyObject?
        let original = unsafeBitCast(originalIMP, to: Original.self)
        let seen = Seen()
        let block: @convention(block) (AnyObject, AnyObject, AnyObject) -> AnyObject? = { this, record, completion in
            seen.records.append(record as! NSObject)
            return original(this, selector, record, completion)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
        points.forEach(ordinaryTap)
        method_setImplementation(method, originalIMP)
        template = seen.records.last
        let sent = seen.records.compactMap { record -> CGPoint? in
            let path = (record.value(forKey: "eventPaths") as? [NSObject])?.first
            let event = (path?.value(forKey: "pointerEvents") as? [NSObject])?.first
            return (event?.value(forKey: "coordinate") as? NSValue)?.cgPointValue
        }
        guard points.count == 3, sent.count == 3 else { return }
        // window * toDisplay = display, for the three points.
        func basis(_ p: [CGPoint]) -> CGAffineTransform {
            CGAffineTransform(a: p[1].x - p[0].x, b: p[1].y - p[0].y, c: p[2].x - p[0].x, d: p[2].y - p[0].y, tx: p[0].x, ty: p[0].y)
        }
        toDisplay = basis(points).inverted().concatenating(basis(sent))
        summaryOfPoints = zip(points, sent).map { "\($0) -> \($1)" }.joined(separator: ", ")
    }

    private var summaryOfPoints = ""
    private final class Seen { var records: [NSObject] = [] }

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
        if let template, blankRecord.responds(to: initOnDisplay) {
            made = implementation(blankRecord, initOnDisplay, as: InitOnDisplay.self)(
                blankRecord, initOnDisplay, "fingers", (template.value(forKey: "displayID") as? NSNumber)?.int64Value ?? 0,
                (template.value(forKey: "interfaceOrientation") as? NSNumber)?.intValue ?? 1)
        } else {
            made = implementation(blankRecord, initRecord, as: InitRecord.self)(blankRecord, initRecord, "fingers", 1)
        }
        let record = made.takeUnretainedValue() as! NSObject
        for key in ["parentWindowSize", "targetProcessID", "systemAutomationProperties"] {
            if let value = template?.value(forKey: key) { record.setValue(value, forKey: key) }
        }
        for finger in fingers {
            guard let first = finger.samples.first else { continue }
            let initPath = NSSelectorFromString("initForTouchAtPoint:offset:")
            let blank = allocate(pathClass)
            let path = implementation(blank, initPath, as: InitPath.self)(blank, initPath, first.point.applying(toDisplay), first.time)
                .takeUnretainedValue() as! NSObject
            let move = NSSelectorFromString("moveToPoint:atOffset:"), lift = NSSelectorFromString("liftUpAtOffset:")
            for sample in finger.samples.dropFirst() {
                implementation(path, move, as: Move.self)(path, move, sample.point.applying(toDisplay), sample.time)
            }
            implementation(path, lift, as: Lift.self)(path, lift, finger.liftTime)
            _ = record.perform(NSSelectorFromString("addPointerEventPath:"), with: path)
        }
        return record
    }

    /// Starts the gesture and returns at once, so a test can fold, rotate or leave the app while a finger is down.
    func start(_ fingers: [Finger]) -> XCTestExpectation {
        typealias Completion = @convention(block) (Bool, NSError?) -> Void
        typealias Synthesize = @convention(c) (AnyObject, Selector, AnyObject, Completion) -> AnyObject?
        let done = XCTestExpectation(description: "gesture played")
        let selector = NSSelectorFromString("synthesizeEvent:completion:")
        let completion: Completion = { [weak self] _, error in
            if let error {
                NSLog("SyntheticFingers: %@", error)
                DispatchQueue.main.async { self?.lastError = error.localizedDescription }
            }
            done.fulfill()
        }
        handle = implementation(synthesizer, selector, as: Synthesize.self)(synthesizer, selector, makeRecord(fingers), completion)
        return done
    }

    /// Plays the gesture to its end.
    func play(_ fingers: [Finger]) {
        if let oneAtATime { return fingers.forEach(oneAtATime) }
        let length = fingers.map(\.liftTime).max() ?? 0
        _ = XCTWaiter.wait(for: [start(fingers)], timeout: length + 10)
    }
}
