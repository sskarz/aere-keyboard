import XCTest

// MARK: - Where the live keyboard is, read from the keyboard itself

/// The three keyboard configurations the UI tests run on (see "UI tests on the iPhone Duo" in CLAUDE.md).
enum KeyboardTestConfiguration: String {
    /// Any iPhone without a hinge (iPhone 17 Pro in the gate).
    case iPhone
    /// iPhone Duo, closed: the cover display, one keyboard inset 7pt from the screen edges.
    case duoClosed
    /// iPhone Duo, unfolded: the inner display, a full or split keyboard inset ~75pt from the screen edges (landscape).
    case duoUnfolded

    static var current: KeyboardTestConfiguration {
        guard let hinge = XCUIDevice.shared.hinge else { return .iPhone }
        return hinge.angle > .pi / 2 ? .duoUnfolded : .duoClosed
    }

    /// Visible keyboard top (the system platter) -> top of the first key row, in points. Apple's keyboard: 52 closed,
    /// 50 unfolded; regular iPhones: 47 below 420pt wide (Aere trims the bar there, see
    /// docs/native-keyboard-measurements.md), 52 on the large ones. A taller gap is the "forehead", a shorter one a
    /// squashed suggestion bar.
    func expectedPlatterToFirstRow(screenWidth: CGFloat) -> CGFloat {
        switch self {
        case .duoClosed: return 52
        case .duoUnfolded: return 50
        case .iPhone: return screenWidth < 420 ? 47 : 52
        }
    }

    /// How much of the platter the system draws above the extension view: 12pt on the Duo (less after a
    /// re-presentation, which Aere makes up for with a taller bar), none on other iPhones.
    var maxPlatterStripAboveView: CGFloat { self == .iPhone ? 1.5 : 12.5 }
}

/// `TEST_RUNNER_DUO_POSTURE=open|closed` runs the whole UI suite with an iPhone Duo unfolded or closed: every test's
/// setUp moves the hinge there if it isn't (a test that folds puts it back, and a failed one is put right here).
enum DuoPosture {
    static var requested: String? { ProcessInfo.processInfo.environment["DUO_POSTURE"] }

    static func applyRequested() {
        // Every test starts with the device upright: a test that failed or was killed while turned (its teardown
        // never ran) would otherwise leave every later test in landscape.
        if XCUIDevice.shared.orientation != .portrait {
            XCUIDevice.shared.orientation = .portrait
            Thread.sleep(forTimeInterval: 1.5)
        }
        guard let posture = requested, let hinge = XCUIDevice.shared.hinge else { return }
        let angle: CGFloat = posture == "open" ? .pi : 0
        guard abs(hinge.angle - angle) > 0.1 else { return }
        hinge.angle = angle
        Thread.sleep(forTimeInterval: 2.5)
    }
}

/// Frames of the live keyboard, from one accessibility snapshot of the host app. The keyboard extension exposes
/// every key (`keyboard.key.<name>`, duplicates as `.2`) with its hit frame (the key face and its share of each gap;
/// edge keys reach the view edges) and the bar's buttons (`keyboard.suggestion.N`, `keyboard.dictation`, ...).
/// Nothing here is calibrated per device: positions come from the keyboard's own layout.
struct KeyboardFrames {
    /// The extension view (suggestion bar + key grid), in screen points.
    let view: CGRect
    /// Every element whose identifier starts with "keyboard." or "emoji.".
    let elements: [String: CGRect]

    func key(_ name: String) -> CGRect? { elements["keyboard.key.\(name)"] }
    var keyNames: [String] {
        elements.keys.filter { $0.hasPrefix("keyboard.key.") }.map { String($0.dropFirst("keyboard.key.".count)) }
    }
    /// Top of the key grid (row 1's hit frames start there).
    var gridTop: CGFloat? { key("q")?.minY ?? key("1")?.minY }
    /// Suggestion bar height: view top -> grid top.
    var barHeight: CGFloat? { gridTop.map { $0 - view.minY } }

    static let letters = Array("qwertyuiopasdfghjklzxcvbnm").map(String.init)

    /// Reads the keyboard out of `app`. Nil when our keyboard isn't up (blank, dismissed or another keyboard).
    static func read(_ app: XCUIApplication) -> KeyboardFrames? {
        guard let root = try? app.snapshot() else { return nil }
        var elements: [String: CGRect] = [:]
        var qPath: [XCUIElementSnapshot] = []
        func walk(_ node: XCUIElementSnapshot, path: [XCUIElementSnapshot]) {
            let id = node.identifier
            if id.hasPrefix("keyboard.") || id.hasPrefix("emoji.") {
                elements[id] = node.frame
                if id == "keyboard.key.q" || (qPath.isEmpty && (id == "emoji.keyboard" || id == "keyboard.panel")) { qPath = path }
            }
            for child in node.children { walk(child, path: path + [node]) }
        }
        walk(root, path: [])
        guard !qPath.isEmpty else { return nil }
        // A snapshot gives the keyboard extension's elements in the extension's own coordinates (unlike a resolved
        // element, whose frame is on screen): shift everything by where one key really is.
        // The letters, else the emoji keyboard, else a bar-tools panel (the ••• menu, clipboard...) in place of the keys.
        let anchorID = elements["keyboard.key.q"] != nil ? "keyboard.key.q"
            : (elements["emoji.keyboard"] != nil ? "emoji.keyboard" : "keyboard.panel")
        let anchor = app.descendants(matching: .any)[anchorID]
        guard let local = elements[anchorID], anchor.exists else { return nil }
        let onScreen = anchor.frame
        let dx = onScreen.minX - local.minX, dy = onScreen.minY - local.minY
        if abs(onScreen.width - local.width) > 1 { return nil } // changed between the two reads
        elements = elements.mapValues { $0.offsetBy(dx: dx, dy: dy) }
        let pathFrames = qPath.map { $0.frame.offsetBy(dx: dx, dy: dy) }
        // The extension view: the highest ancestor of the keys that is exactly as wide as the key rows (the window
        // and the host's platter containers are wider).
        let keys = elements.filter { $0.key.hasPrefix("keyboard.key.") }.map(\.value)
        let span: CGRect
        if let first = keys.first {
            span = keys.dropFirst().reduce(first) { $0.union($1) }
        } else {
            span = elements["emoji.keyboard"] ?? elements["keyboard.panel"] ?? .zero
        }
        let view = pathFrames.first { abs($0.minX - span.minX) < 1 && abs($0.width - span.width) < 1 } ?? span
        return KeyboardFrames(view: view, elements: elements)
    }
}

/// The screen as RGBA pixels in screen points, upright whatever the display's raw orientation (the unfolded Duo's
/// screenshots come rotated).
struct ScreenPixels {
    let image: UIImage
    let scale: CGFloat
    private let width: Int, height: Int
    private let data: [UInt8]

    init(_ screenshot: XCUIScreenshot = XCUIScreen.main.screenshot()) {
        let raw = screenshot.image
        let format = UIGraphicsImageRendererFormat()
        format.scale = raw.scale
        format.preferredRange = .standard
        let upright = UIGraphicsImageRenderer(size: raw.size, format: format).image { _ in raw.draw(at: .zero) }
        image = upright
        scale = upright.scale
        let cg = upright.cgImage!
        let w = cg.width, h = cg.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        width = w
        height = h
        data = bytes
    }

    /// (r, g, b) at a screen point.
    func rgb(_ x: CGFloat, _ y: CGFloat) -> (Int, Int, Int) {
        let px = min(max(Int(x * scale), 0), width - 1), py = min(max(Int(y * scale), 0), height - 1)
        let i = (py * width + px) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    static func distance(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
        max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2))
    }

    /// Scans up (`step` < 0) or down from `y` at `x` and returns where the colour first changes by more than
    /// `tolerance` from the colour at the start (two pixels in a row), in points.
    func edge(x: CGFloat, from y: CGFloat, step: CGFloat, limit: CGFloat, tolerance: Int = 9) -> CGFloat? {
        let reference = rgb(x, y)
        let pixel = 1 / scale
        var run = 0
        var cursor = y
        while abs(cursor - y) < limit {
            cursor += step < 0 ? -pixel : pixel
            if Self.distance(rgb(x, cursor), reference) > tolerance {
                run += 1
                // The edge is the first changed pixel's boundary: its top when scanning up, its top when scanning down.
                if run == 2 { return step < 0 ? cursor + 2 * pixel : cursor - pixel }
            } else {
                run = 0
            }
        }
        return nil
    }

    /// Scans up from `y` at `x` for a sustained edge (the platter's top edge), skipping thin lines or glass-refracted
    /// bands that dip away from the start colour and return to it within `sustained` points. A single-pixel crossing
    /// (such as the platter's outer shadow fade) does not reset a sustained transition.
    func platterTopEdge(x: CGFloat, from y: CGFloat, limit: CGFloat,
                        tolerance: Int = 9, sustained: CGFloat = 3) -> CGFloat? {
        let reference = rgb(x, y)
        let pixel = 1 / scale
        let needed = max(2, Int((sustained * scale).rounded()))
        let resetNeeded = 2
        var diffRun = 0, sameRun = 0
        var edge: CGFloat?
        var cursor = y
        while y - cursor < limit {
            cursor -= pixel
            if Self.distance(rgb(x, cursor), reference) > tolerance {
                if edge == nil { edge = cursor + pixel }
                sameRun = 0
                diffRun += 1
                if diffRun >= needed { return edge }
            } else {
                sameRun += 1
                if sameRun >= resetNeeded {
                    diffRun = 0
                    edge = nil
                }
            }
        }
        return nil
    }
}

/// What the keyboard looks like on screen: the visible platter top, the first key row's top, whether each key is
/// drawn. Measured from pixels, so it sees what the person sees (an extra strip of platter, a blank grid).
struct KeyboardGeometry: CustomStringConvertible {
    let frames: KeyboardFrames
    /// Visible keyboard (system platter) top, in screen points.
    let platterTop: CGFloat?
    /// Top of the first letter row's key faces (pixels), in screen points.
    let firstRowTop: CGFloat?
    /// Keys whose face isn't drawn (same colour as the platter around it).
    let undrawnKeys: [String]
    let pixels: ScreenPixels
    /// The edges found above the keys (screen points) and how many columns found each: the platter's top is the commonest.
    var platterEdges = ""

    var platterToFirstRow: CGFloat? {
        guard let platterTop, let firstRowTop else { return nil }
        return firstRowTop - platterTop
    }
    var stripAboveView: CGFloat? { platterTop.map { frames.view.minY - $0 } }

    var description: String {
        func f(_ v: CGFloat?) -> String { v.map { String(format: "%.2f", $0) } ?? "nil" }
        return "view \(frames.view.integral) platterTop \(f(platterTop)) stripAboveView \(f(stripAboveView)) " +
            "bar \(f(frames.barHeight)) firstRowTop \(f(firstRowTop)) platter->row1 \(f(platterToFirstRow)) " +
            "undrawn \(undrawnKeys) edges \(platterEdges)"
    }

    /// A point on the key face, clear of the glyph, for a key whose face is about as wide as its hit frame.
    static func faceSample(_ hit: CGRect) -> CGPoint { CGPoint(x: hit.midX + hit.width * 0.28, y: hit.midY) }

    static func measure(_ frames: KeyboardFrames, pixels: ScreenPixels = ScreenPixels()) -> KeyboardGeometry {
        // 1. First row: scan up from inside the key face to its top. Not down from the gap above it: what lies behind the keyboard
        //    shines through there (a card's edge on Aere's Home measured as a row 1.7pt too high).
        var firstRowTop: CGFloat?
        if let q = frames.key("q") {
            firstRowTop = pixels.edge(x: faceSample(q).x, from: q.midY, step: -1, limit: q.height)
        }
        // 2. Platter top: scan up from just inside the view's top edge (above the suggestion bar, where a card's
        //    horizontal line on Home can shine through the translucent platter and look like the edge) every few points
        //    across the view, corroborating each start pixel against the platter color sampled below row 1 so a
        //    background pixel above a broken/short platter can't be mistaken for the platter. Take the most common
        //    answer (half-point bins), then the highest edge on screen (smallest Y) in that bin.
        var platterTop: CGFloat?
        var edges = ""
        if let row = firstRowTop {
            let startY = min(row - 1.5, frames.view.minY + 2)
            let platterColor: (Int, Int, Int)? = frames.key("q").flatMap { q in
                let deepY = q.maxY - 2
                var rs: [Int] = [], gs: [Int] = [], bs: [Int] = []
                var sx = frames.view.minX + 8
                while sx < frames.view.maxX - 8 {
                    let c = pixels.rgb(sx, deepY)
                    rs.append(c.0); gs.append(c.1); bs.append(c.2)
                    sx += 12
                }
                guard !rs.isEmpty else { return nil }
                return (rs.sorted()[rs.count / 2], gs.sorted()[gs.count / 2], bs.sorted()[bs.count / 2])
            }
            var tops: [CGFloat] = []
            var x = frames.view.minX + 2
            while x < frames.view.maxX - 2 {
                let onPlatter = platterColor.map { ScreenPixels.distance(pixels.rgb(x, startY), $0) <= 28 } ?? true
                if onPlatter, let edge = pixels.platterTopEdge(x: x, from: startY, limit: 120) { tops.append(edge) }
                x += 3
            }
            let bins = Dictionary(grouping: tops) { ($0 * 2).rounded() }
            if let best = bins.max(by: { $0.value.count < $1.value.count || ($0.value.count == $1.value.count && $0.key > $1.key) }) {
                platterTop = best.value.min()
                edges = bins.sorted { $0.value.count > $1.value.count }.prefix(4)
                    .map { String(format: "%.1fx%d", $0.key / 2, $0.value.count) }.joined(separator: " ")
            }
        }
        // 3. Every key is drawn: along the middle of its hit frame, a good part (the face) differs from the platter
        //    in the gap below it (above it for the bottom row). Not at the hit frame's top edge: unfolded that is the
        //    key's own face, since nearly the whole gap belongs to the key above. A blank keyboard has the accessibility elements but only platter pixels.
        var undrawn: [String] = []
        // Not the view's bottom: on a regular iPhone its frame reaches below the keys.
        let keysBottom = frames.keyNames.compactMap { frames.key($0)?.maxY }.max() ?? frames.view.maxY
        for name in frames.keyNames {
            guard let hit = frames.key(name) else { continue }
            let isBottomRow = hit.maxY > keysBottom - 12
            let platter = pixels.rgb(hit.midX, isBottomRow ? hit.minY - 2 : hit.maxY - 2)
            var differing = 0, samples = 0
            var x = hit.minX + 1
            while x < hit.maxX - 1 {
                samples += 1
                if ScreenPixels.distance(pixels.rgb(x, hit.midY), platter) > 12 { differing += 1 }
                x += 1
            }
            if Double(differing) < 0.3 * Double(max(samples, 1)) { undrawn.append(name) }
        }
        return KeyboardGeometry(frames: frames, platterTop: platterTop, firstRowTop: firstRowTop,
                                undrawnKeys: undrawn.sorted(), pixels: pixels, platterEdges: edges)
    }
}

/// Drives the live keyboard in the Aere app's Try It field.
struct LiveKeyboard {
    let app: XCUIApplication
    let test: XCTestCase

    var field: XCUIElement {
        app.textViews["liveTestField"].exists ? app.textViews["liveTestField"] : app.textFields["liveTestField"]
    }
    var value: String { (field.value as? String) ?? "" }
    var configuration: KeyboardTestConfiguration { .current }

    func element(_ identifier: String) -> XCUIElement { app.descendants(matching: .any)[identifier] }
    func key(_ name: String) -> XCUIElement { element("keyboard.key.\(name)") }

    /// Launches the app with the Try It field focused and waits for the Aere keyboard.
    @discardableResult
    static func launch(_ test: XCTestCase, prefill: String = "Go", extraArguments: [String] = [],
                       file: StaticString = #filePath, line: UInt = #line) -> LiveKeyboard {
        let app = XCUIApplication()
        app.launchArguments = ["--focus-test-field", "--skip-onboarding", "--prefill-text", prefill] + extraArguments
        app.launch()
        let keyboard = LiveKeyboard(app: app, test: test)
        XCTAssertTrue(keyboard.field.waitForExistence(timeout: 6), "Live Test Field must appear", file: file, line: line)
        keyboard.requireAere(file: file, line: line)
        keyboard.requireExpectedLayout(file: file, line: line)
        return keyboard
    }

    /// The live tests only mean something when OUR keyboard is the one on screen.
    func requireAere(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element("tryIt.keyboardActive").waitForExistence(timeout: 6),
                      "The Aere keyboard is not the active keyboard on this simulator (run scripts/prepare-sim.sh <udid>)",
                      file: file, line: line)
        XCTAssertTrue(waitForKeys(), "The Aere keyboard's keys must come up", file: file, line: line)
    }

    /// `TEST_RUNNER_DUO_LAYOUT=full|split` (scripts/verify.sh): the layout the unfolded run is meant to have. A setting left
    /// by an earlier run would otherwise test the other one without a word.
    private func requireExpectedLayout(file: StaticString, line: UInt) {
        guard let expected = ProcessInfo.processInfo.environment["DUO_LAYOUT"], configuration == .duoUnfolded else { return }
        XCTAssertEqual(isSplit().map { $0 ? "split" : "full" }, expected, "the unfolded keyboard's layout at launch", file: file, line: line)
    }

    /// Waits until the letter keys are in the accessibility tree and stable (the keyboard finished presenting).
    @discardableResult
    func waitForKeys(timeout: TimeInterval = 6) -> Bool {
        guard key("q").waitForExistence(timeout: timeout) else { return false }
        var last = KeyboardFrames.read(app)?.view
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.35)
            let now = KeyboardFrames.read(app)?.view
            if let now, now == last { return true }
            last = now
        }
        return last != nil
    }

    func frames(file: StaticString = #filePath, line: UInt = #line) -> KeyboardFrames? {
        let frames = KeyboardFrames.read(app)
        XCTAssertNotNil(frames, "The Aere keyboard must be up", file: file, line: line)
        return frames
    }

    /// A screen point (the window's frame is in the display's current orientation, like the element frames).
    func coordinate(_ point: CGPoint) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y))
    }

    func tap(_ point: CGPoint, wait: TimeInterval = 0.25) {
        coordinate(point).tap()
        Thread.sleep(forTimeInterval: wait)
    }

    /// Taps the centre of a key's face (`name` as in `keyboard.key.<name>`).
    func tapKey(_ name: String, wait: TimeInterval = 0.25, file: StaticString = #filePath, line: UInt = #line) {
        let element = key(name)
        XCTAssertTrue(element.waitForExistence(timeout: 3), "key \(name) must exist", file: file, line: line)
        guard element.exists else { return }
        tap(CGPoint(x: element.frame.midX, y: element.frame.midY), wait: wait)
    }

    /// Types letters and spaces key by key (frames read once, so this is quick).
    func type(_ text: String, wait: TimeInterval = 0.15, file: StaticString = #filePath, line: UInt = #line) {
        guard let frames = frames(file: file, line: line) else { return }
        for ch in text {
            let name = ch == " " ? "space" : String(ch).lowercased()
            guard let hit = frames.key(name) else {
                XCTFail("no key for \(ch)", file: file, line: line)
                continue
            }
            tap(CGPoint(x: hit.midX, y: hit.midY), wait: wait)
        }
    }

    /// Apple's keyboard is up in place of Aere's (a closed one can stay in the tree, below the screen).
    var isApplesUp: Bool {
        guard !key("q").exists else { return false }
        let apples = app.keyboards.firstMatch
        guard apples.exists else { return false }
        return apples.frame.height > 100 && apples.frame.minY < app.windows.firstMatch.frame.maxY - 100
    }

    /// Closes the keyboard, Aere's or the one iOS showed instead, the way a person does on Aere's Home
    /// (`scrollDismissesKeyboard(.interactively)`): drag the page down from near its top through the keyboard to the
    /// bottom, along the page's left margin: a drag over the focused field's text can select it, one from a button can tap it, and one near the closed Duo's right edge
    /// (its status bar) opens Control Center.
    func dismiss(file: StaticString = #filePath, line: UInt = #line) {
        let page = app.scrollViews.containing(.any, identifier: "liveTestField").firstMatch
        let target = page.exists ? page : app
        for attempt in 0..<4 where key("q").exists || isApplesUp {
            if attempt == 1 {
                target.swipeDown() // what the closed-Duo test always did; on some rounds the margin drag isn't enough
            } else {
                let start = target.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: attempt == 0 ? 0.12 : 0.3))
                start.press(forDuration: 0.05, thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.99)),
                            withVelocity: .fast, thenHoldForDuration: 0)
            }
            _ = key("q").waitForNonExistence(timeout: 2)
        }
        // Apple's too: left open, it stays for the next tap on the field, and one switch counts as many.
        let isUp = key("q").exists || isApplesUp
        if isUp { screenshot("keyboard-did-not-close") }
        XCTAssertFalse(isUp, "The keyboard must close", file: file, line: line)
    }

    /// Opens the keyboard again from the field.
    func reshow(file: StaticString = #filePath, line: UInt = #line) {
        let page = app.scrollViews.containing(.any, identifier: "liveTestField").firstMatch
        let window = app.windows.firstMatch.frame
        func navBarBottom() -> CGFloat {
            let x = field.exists ? field.frame.midX : window.midX
            let bar = app.navigationBars.allElementsBoundByIndex.first {
                $0.frame.width > 0 && $0.frame.height > 0 && $0.frame.minX <= x && x <= $0.frame.maxX
            }
            return max(window.minY, bar?.frame.maxY ?? window.minY)
        }
        func isObstructedAtTop(_ f: CGRect, top: CGFloat) -> Bool {
            f.midY <= top + 6 || f.maxY <= top + 12
        }
        func isObstructedAtBottom(_ f: CGRect) -> Bool {
            f.midY >= window.maxY - 6 || f.minY >= window.maxY - 12
        }
        func isTapPointClear() -> Bool {
            guard field.exists, field.isHittable else { return false }
            let f = field.frame
            let top = navBarBottom()
            return !isObstructedAtTop(f, top: top) && !isObstructedAtBottom(f)
        }
        for attempt in 0..<6 where !isTapPointClear() {
            let target = page.exists ? page : app
            let targetFrame = target.frame
            let top = navBarBottom()
            // In landscape Home the field can sit under the navigation bar while XCUITest still reports it
            // hittable, or further down on a short display. Use the same top-obstruction check for clearance and
            // scroll direction so a shallow field cannot oscillate between up and down drags.
            let scrollDown = field.exists ? isObstructedAtTop(field.frame, top: top) : attempt < 3
            guard scrollDown else {
                target.swipeUp(velocity: .slow)
                continue
            }
            // Drag inside the field's left margin (past any landscape safe-area inset such as the closed Duo's ~75pt
            // side bezel, where a 4% window-edge drag is ignored) while staying clear of the text itself.
            let leftMarginX = field.exists
                ? min(targetFrame.maxX - 12, max(targetFrame.minX + 12, field.frame.minX - 10))
                : targetFrame.minX + max(12, targetFrame.width * 0.04)
            let dragX = leftMarginX - window.minX
            let startY = min(targetFrame.maxY - 60, max(top + 16, targetFrame.minY + targetFrame.height * 0.25))
            let endY = min(window.maxY - 24, targetFrame.maxY - 24)
            if endY > startY + 20 {
                let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                origin.withOffset(CGVector(dx: dragX, dy: startY - window.minY))
                    .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: dragX, dy: endY - window.minY)),
                           withVelocity: .fast, thenHoldForDuration: 0)
            } else {
                let normX = min(0.95, max(0.04, (leftMarginX - targetFrame.minX) / max(1, targetFrame.width)))
                target.coordinate(withNormalizedOffset: CGVector(dx: normX, dy: 0.25))
                    .press(forDuration: 0.05, thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: normX, dy: 0.75)),
                           withVelocity: .fast, thenHoldForDuration: 0)
            }
        }
        guard field.exists else {
            screenshot("missing-field-before-reshow")
            XCTFail("Try It field missing before re-focusing (window \(window))", file: file, line: line)
            return
        }
        let before = value
        let f = field.frame
        let top = navBarBottom()
        let exposedTop = max(f.minY, top + 6)
        let exposedBottom = min(f.maxY, window.maxY - 6)
        // At the end of the text: a tap on a word can select it, and the next key would replace the selection.
        // On a short landscape screen where the field still sits partly under the navigation bar (or clips the
        // window edge), tap inside the exposed portion instead of the covered middle.
        var dy: CGFloat = 0.5
        if f.height > 0, exposedBottom > exposedTop + 4, isObstructedAtTop(f, top: top) || isObstructedAtBottom(f) {
            let tapY = (exposedTop + exposedBottom) / 2
            dy = min(0.92, max(0.08, (tapY - f.minY) / f.height))
        }
        let tapY = f.minY + dy * f.height
        guard f.height > 0, exposedBottom > exposedTop + 4, tapY >= exposedTop, tapY <= exposedBottom else {
            screenshot("unusable-field-before-reshow")
            XCTFail("No usable tap point in field \(f) (dy \(dy), tapY \(tapY), exposed \(exposedTop)...\(exposedBottom), navBarBottom \(top), window \(window))",
                   file: file, line: line)
            return
        }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: dy)).tap()
        if !waitForKeys() {
            screenshot("no-keyboard-after-reshow")
            XCTFail("The keyboard must come back", file: file, line: line)
        }
        XCTAssertEqual(value, before, "Re-focusing the field must not change its text", file: file, line: line)
    }

    /// Aere's Home moves the Try It field between the sidebar (wide) and the single column (narrow), so a fold, an
    /// unfold or a rotation that changes the width class ends the field's focus and closes the keyboard (a host
    /// app behaviour, not the keyboard's). Notes it and opens the keyboard again from the field.
    func reshowIfClosedByTheApp(_ context: String) {
        if waitForKeys(timeout: 3) {
            // Launched in landscape, Home opens the keyboard, scrolls to the field and closes it again within half a second.
            Thread.sleep(forTimeInterval: 1.2)
            if key("q").exists { return }
        }
        test.add(XCTAttachment(string: "\(context): the host's layout change closed the keyboard; re-focusing the field"))
        screenshot("\(context.replacingOccurrences(of: " ", with: "-"))-closed-by-host")
        reshow()
    }

    /// Measures the keyboard on screen and checks it is fully drawn with native platter geometry.
    @discardableResult
    func assertFullyDrawn(_ context: String, screenshot name: String? = nil,
                          file: StaticString = #filePath, line: UInt = #line) -> KeyboardGeometry? {
        guard let frames = frames(file: file, line: line) else { return nil }
        let geometry = KeyboardGeometry.measure(frames)
        if let name { attach(geometry.pixels.image, name: name) }
        let config = configuration
        let screenWidth = app.windows.firstMatch.frame.width
        // Every letter key is there, inside the view.
        for letter in KeyboardFrames.letters {
            guard let hit = frames.key(letter) else {
                XCTFail("\(context): key \(letter) missing (\(config))", file: file, line: line)
                continue
            }
            XCTAssertTrue(frames.view.insetBy(dx: -0.5, dy: -0.5).contains(hit),
                          "\(context): key \(letter) \(hit) outside the keyboard view \(frames.view)", file: file, line: line)
        }
        XCTAssertEqual(geometry.undrawnKeys, [], "\(context): keys not drawn. \(geometry)", file: file, line: line)
        // The visible keyboard: platter top -> first row as native, i.e. no extra "forehead" and no short bar.
        let expected = config.expectedPlatterToFirstRow(screenWidth: screenWidth)
        if let gap = geometry.platterToFirstRow {
            XCTAssertEqual(gap, expected, accuracy: 1.5,
                           "\(context): platter top -> first key row must be \(expected)pt (\(config)). \(geometry)",
                           file: file, line: line)
        } else {
            XCTFail("\(context): could not measure the platter. \(geometry)", file: file, line: line)
        }
        if let strip = geometry.stripAboveView {
            XCTAssertLessThanOrEqual(strip, config.maxPlatterStripAboveView,
                                     "\(context): platter strip above the keyboard view. \(geometry)", file: file, line: line)
            // The measured platter top is good to about a point (the platter's top edge is a soft gradient).
            XCTAssertGreaterThanOrEqual(strip, -1.5, "\(context): the view starts above the platter. \(geometry)",
                                        file: file, line: line)
        }
        test.add(XCTAttachment(string: "\(context) [\(config)]: \(geometry)"))
        return geometry
    }

    func attach(_ image: UIImage, name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = "\(configuration.rawValue)-\(name)"
        attachment.lifetime = .keepAlways
        test.add(attachment)
        // TEST_RUNNER_AERE_KEYBOARD_SHOTS=<folder>: also write it there (for reviews). Not AERE_SCREENSHOT_DIR: that
        // one opts in to the Parakeet walkthrough, which downloads the 464 MB model.
        if let dir = ProcessInfo.processInfo.environment["AERE_KEYBOARD_SHOTS"], let png = image.pngData() {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(attachment.name ?? name).png"))
        }
    }

    func screenshot(_ name: String) { attach(ScreenPixels().image, name: name) }

    /// Where a bar element is on screen. Read through `KeyboardFrames` (shifted by where a key really is): a
    /// resolved SwiftUI element's frame can come back in the extension's own coordinates, which on the inset
    /// landscape keyboard (x ≈ 75) lands the tap beside it.
    private func barElement(_ identifier: String) -> CGRect? {
        let deadline = Date().addingTimeInterval(3)
        repeat {
            if let frame = KeyboardFrames.read(app)?.elements[identifier] { return frame }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < deadline
        return nil
    }

    /// ••• -> "split" or "full" (unfolded only), for the way the display is turned. The choice is stored.
    func chooseLayout(_ chip: String, _ context: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let more = barElement("keyboard.more") else {
            return XCTFail("\(context): the ••• button", file: file, line: line)
        }
        tap(CGPoint(x: more.midX, y: more.midY), wait: 0.8)
        guard let button = barElement("keyboard.more.\(chip)") else {
            return XCTFail("\(context): the \(chip) chip", file: file, line: line)
        }
        tap(CGPoint(x: button.midX, y: button.midY), wait: 1.0)
        _ = waitForKeys()
    }

    /// Whether the keys are in two halves now; nil without a keyboard. Each half has a space bar in every language, but a
    /// second G only in some.
    func isSplit() -> Bool? {
        guard waitForKeys(), let frames = frames() else { return nil }
        return frames.key("space.2") != nil
    }

    /// Split keys for this test, whatever the setting is; the setting it found comes back at the end. Call it unfolded.
    func useSplitLayout(_ context: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let wasSplit = isSplit() else { return XCTFail("\(context): no keyboard to split", file: file, line: line) }
        guard !wasSplit else { return }
        chooseLayout("split", context)
        XCTAssertEqual(isSplit(), true, "\(context): split after ••• Split")
        test.addTeardownBlock {
            guard KeyboardTestConfiguration.current == .duoUnfolded else {
                return XCTFail("\(context): split stays stored: the Duo was closed before it could be put back")
            }
            if !key("q").exists { reshow() }
            chooseLayout("full", "teardown")
        }
    }
}

// MARK: - Tests that run on every configuration, with the unfolded inner display first in mind

/// Live keyboard checks that read key positions from the keyboard itself, so the same test runs on a regular iPhone,
/// the closed iPhone Duo and the unfolded one (split or full keyboard in an inset platter). Run the suite once per
/// configuration: `scripts/verify.sh` does, and `TEST_RUNNER_DUO_POSTURE=open|closed` picks the Duo's posture.
final class DuoUnfoldedKeyboardTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
        DuoPosture.applyRequested()
    }

    /// The keyboard comes up with every key drawn, inside its view, under a native-height platter. Unfolded and split: two
    /// halves (Q–T, A–G, Z–V on the left; Y–P, G–L, V–M on the right) with a centre channel between them.
    func testKeyboardDrawsEveryKeyOnBothHalves() throws {
        let keyboard = LiveKeyboard.launch(self)
        guard keyboard.assertFullyDrawn("fresh", screenshot: "keyboard") != nil,
              keyboard.configuration == .duoUnfolded else { return }
        keyboard.useSplitLayout("both halves")
        guard let frames = keyboard.assertFullyDrawn("split", screenshot: "keyboard-split")?.frames else { return }

        // Split layout: the left half ends and the right half starts either side of the view's centre.
        let mid = frames.view.midX
        for name in ["q", "w", "e", "r", "t", "a", "s", "d", "f", "g", "z", "x", "c", "v", "shift"] {
            XCTAssertLessThan(frames.key(name)?.maxX ?? .infinity, mid, "\(name) is on the left half")
        }
        for name in ["y", "u", "i", "o", "p", "g.2", "h", "j", "k", "l", "v.2", "b", "n", "m", "delete", "return"] {
            XCTAssertGreaterThan(frames.key(name)?.minX ?? -.infinity, mid, "\(name) is on the right half")
        }
        if let t = frames.key("t"), let y = frames.key("y") {
            XCTAssertGreaterThanOrEqual(y.minX - t.maxX, 56, "centre channel between the halves")
        }
        // The view is the system's inset platter (~800pt of the 951pt display), not the full width.
        let screen = keyboard.app.windows.firstMatch.frame
        XCTAssertGreaterThan(frames.view.minX, 40, "unfolded: the keyboard view is inset from the display edge")
        XCTAssertEqual(frames.view.midX, screen.midX, accuracy: 2, "unfolded: the keyboard is centred")
        // Every element of the bar sits inside the keyboard view (so VoiceOver and taps find it where it's drawn).
        for (id, frame) in frames.elements where id.hasPrefix("keyboard.") && !id.hasPrefix("keyboard.key.") {
            XCTAssertTrue(frames.view.insetBy(dx: -1, dy: -1).contains(CGPoint(x: frame.midX, y: frame.midY)),
                          "\(id) at \(frame) must be inside the keyboard view \(frames.view)")
        }
    }

    /// Typing on both halves (and both duplicated keys, G and V, when split) inserts exactly what was tapped.
    func testTypingOnBothHalvesInsertsText() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        if keyboard.configuration == .duoUnfolded { keyboard.useSplitLayout("both halves") }
        // No space: autocorrect only acts on a space, so the text stays exactly as typed.
        let letters = "qwertyuiopasdfghjklzxcvbnm"
        keyboard.type(letters, wait: 0.2)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(keyboard.value, "Go" + letters, "every letter key types its letter")
        if keyboard.configuration == .duoUnfolded {
            keyboard.tapKey("g.2")
            keyboard.tapKey("v.2")
            Thread.sleep(forTimeInterval: 0.4)
            XCTAssertEqual(keyboard.value, "Go" + letters + "gv", "the right half's duplicated G and V type too")
        }
        let before = keyboard.value
        keyboard.tapKey("delete", wait: 0.5)
        XCTAssertEqual(keyboard.value, String(before.dropLast()), "delete removes one character")
        keyboard.screenshot("typed")
    }

    /// Globe to Apple's keyboard and back: Aere comes back fully drawn with the native platter.
    func testGlobeSwitchAndBack() throws {
        let keyboard = LiveKeyboard.launch(self)
        guard keyboard.key("globe").waitForExistence(timeout: 2) else {
            throw XCTSkip("No globe key in Aere's bottom row here (the system draws it in the chin)")
        }
        keyboard.tapKey("globe", wait: 1.0)
        XCTAssertTrue(keyboard.key("q").waitForNonExistence(timeout: 3), "the globe switches away from Aere")
        keyboard.screenshot("apple-keyboard")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<4 where !keyboard.key("q").exists {
            for target in [keyboard.app, springboard] where target.buttons["Continue"].exists { target.buttons["Continue"].tap() }
            if let next = [keyboard.app.buttons["Next keyboard"], springboard.buttons["Next keyboard"]].first(where: { $0.exists }) {
                next.tap()
            }
            _ = keyboard.key("q").waitForExistence(timeout: 2)
        }
        XCTAssertTrue(keyboard.waitForKeys(), "Apple's Next keyboard key brings Aere back")
        keyboard.assertFullyDrawn("after globe and back", screenshot: "globe-back")
        let before = keyboard.value
        keyboard.tapKey("t", wait: 0.5)
        XCTAssertEqual(keyboard.value.count, before.count + 1, "Aere types after coming back")
    }

    /// iPhone Duo: fold and unfold while the keyboard is up. Each posture gets its own layout, fully drawn under a
    /// native platter, and types. Leaves the Duo in the posture it started in. Aere's own Home moves the Try It field
    /// between its sidebar and single column on a posture change, which ends the field's focus; the test then focuses
    /// it again (`reshowIfClosedByTheApp`), so what it checks is the keyboard presented right after the change.
    func testFoldAndUnfoldWithTheKeyboardUp() throws {
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("Only the iPhone Duo folds") }
        let start = hinge.angle
        addTeardownBlock { hinge.angle = start; Thread.sleep(forTimeInterval: 2) }
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        keyboard.assertFullyDrawn("before folding")
        // The split setting is for the unfolded keyboard only: chosen there, it is back after a fold, and never closed.
        if keyboard.configuration == .duoUnfolded { keyboard.useSplitLayout("before folding") }
        for (round, angle) in [(1, start > .pi / 2 ? 0 : .pi), (2, start)].map({ ($0.0, CGFloat($0.1)) }) {
            hinge.angle = angle
            Thread.sleep(forTimeInterval: 2.5)
            keyboard.reshowIfClosedByTheApp("hinge round \(round)")
            let config = keyboard.configuration
            let choseSplitHere = config == .duoUnfolded && start < .pi / 2 && keyboard.isSplit() == false // started closed
            if choseSplitHere { keyboard.chooseLayout("split", "unfolded") }
            guard let geometry = keyboard.assertFullyDrawn("after \(config == .duoUnfolded ? "unfolding" : "folding")",
                                                           screenshot: "hinge-\(round)") else { continue }
            let splitHalves = (geometry.frames.key("g.2") != nil)
            XCTAssertEqual(splitHalves, config == .duoUnfolded, "split layout only when unfolded")
            let before = keyboard.value
            keyboard.tapKey("y", wait: 0.5)
            XCTAssertEqual(keyboard.value.count, before.count + 1, "round \(round): types after the hinge moved")
            // Back to full now: the test ends closed, where the setting can't be reached.
            if choseSplitHere { keyboard.chooseLayout("full", "unfolded, afterwards") }
        }
    }

    /// Rotation on the inner display: the keyboard follows the display into portrait and back, fully drawn.
    func testRotationOnTheUnfoldedDisplay() throws {
        guard KeyboardTestConfiguration.current == .duoUnfolded else { throw XCTSkip("Unfolded iPhone Duo only") }
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        let device = XCUIDevice.shared
        let startOrientation = device.orientation
        addTeardownBlock { device.orientation = startOrientation; Thread.sleep(forTimeInterval: 1.5) }
        let startWidth = keyboard.app.windows.firstMatch.frame.width
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight] where orientation != startOrientation {
            device.orientation = orientation
            Thread.sleep(forTimeInterval: 2)
            let width = keyboard.app.windows.firstMatch.frame.width
            keyboard.reshowIfClosedByTheApp("orientation \(orientation.rawValue)")
            if abs(width - startWidth) < 1 && orientation != .portrait { continue } // the display didn't rotate
            keyboard.screenshot("rotated-\(orientation.rawValue)")
            guard let frames = keyboard.frames() else { continue }
            for letter in KeyboardFrames.letters {
                XCTAssertNotNil(frames.key(letter), "orientation \(orientation.rawValue): key \(letter)")
            }
            let geometry = KeyboardGeometry.measure(frames)
            XCTAssertEqual(geometry.undrawnKeys, [], "orientation \(orientation.rawValue): \(geometry)")
            add(XCTAttachment(string: "orientation \(orientation.rawValue) window \(width): \(geometry)"))
            let before = keyboard.value
            keyboard.tapKey("p", wait: 0.5)
            XCTAssertEqual(keyboard.value.count, before.count + 1, "orientation \(orientation.rawValue): types")
        }
        device.orientation = startOrientation
        Thread.sleep(forTimeInterval: 2)
        keyboard.reshowIfClosedByTheApp("orientation back")
        keyboard.assertFullyDrawn("rotated back", screenshot: "rotated-back")
    }

    /// Split per orientation on the inner display: the ••• menu's Split / Full sets the choice for the way the display
    /// is turned, and turning it switches between the two choices by itself. Sets landscape = Split and
    /// portrait = Full through the menu, rotates back and forth without tapping anything, and checks each orientation
    /// keeps its own layout. Puts back the layouts it found and turns the display to where it was.
    func testSplitFollowsTheOrientationOnTheUnfoldedDisplay() throws {
        guard KeyboardTestConfiguration.current == .duoUnfolded else { throw XCTSkip("Unfolded iPhone Duo only") }
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        let device = XCUIDevice.shared
        let startOrientation = device.orientation

        /// The display's own orientation (the inner display is landscape when the device is held in portrait).
        func displayIsLandscape() -> Bool {
            let frame = keyboard.app.windows.firstMatch.frame
            return frame.width > frame.height
        }
        /// Turns the device until the display is in `landscape` (or not), and waits for the keyboard to come back.
        func turnDisplay(landscape: Bool, _ context: String) -> Bool {
            for orientation in [UIDeviceOrientation.portrait, .landscapeLeft, .landscapeRight, .portraitUpsideDown] {
                if displayIsLandscape() == landscape { break }
                device.orientation = orientation
                Thread.sleep(forTimeInterval: 2)
            }
            keyboard.reshowIfClosedByTheApp(context)
            return displayIsLandscape() == landscape && keyboard.waitForKeys()
        }
        func isSplit() -> Bool? { keyboard.isSplit() }
        /// ••• -> Split or Full.
        func choose(_ chip: String, _ context: String) { keyboard.chooseLayout(chip, context) }
        var found: [Bool: String] = [:] // by landscape: the layout each orientation had
        /// Every letter key is there and drawn (the platter checks of `assertFullyDrawn` are measured for the
        /// landscape inner display only), and a screenshot for the record.
        func assertDrawn(_ context: String, screenshot name: String) {
            keyboard.screenshot(name)
            guard let frames = keyboard.frames() else { return }
            for letter in KeyboardFrames.letters {
                XCTAssertNotNil(frames.key(letter), "\(context): key \(letter)")
            }
            let geometry = KeyboardGeometry.measure(frames)
            XCTAssertEqual(geometry.undrawnKeys, [], "\(context): \(geometry)")
        }
        addTeardownBlock {
            // Back to what each orientation had and the starting orientation, for the tests after this one.
            for (landscape, layout) in found {
                let context = "teardown \(landscape ? "landscape" : "portrait")"
                if turnDisplay(landscape: landscape, context) { choose(layout, context) }
            }
            device.orientation = startOrientation
            Thread.sleep(forTimeInterval: 1.5)
        }

        // Landscape: Split.
        guard turnDisplay(landscape: true, "landscape") else { throw XCTSkip("The inner display didn't turn to landscape") }
        found[true] = isSplit() == true ? "split" : "full"
        choose("split", "landscape")
        XCTAssertEqual(isSplit(), true, "landscape: split after ••• Split")

        // Portrait: Split and back to Full, through the menu. Only portrait changes.
        guard turnDisplay(landscape: false, "portrait") else { throw XCTSkip("The inner display didn't turn to portrait") }
        found[false] = isSplit() == true ? "split" : "full"
        choose("split", "portrait")
        XCTAssertEqual(isSplit(), true, "portrait: split after ••• Split")
        choose("full", "portrait")
        XCTAssertEqual(isSplit(), false, "portrait: one full keyboard after ••• Full")
        if let frames = keyboard.frames(), let t = frames.key("t"), let y = frames.key("y") {
            XCTAssertLessThan(y.minX - t.maxX, 1, "full keyboard: T and Y are neighbours (no centre channel)")
        }
        assertDrawn("portrait full", screenshot: "orientation-portrait-full")

        // Back to landscape: split again with nothing tapped.
        XCTAssertTrue(turnDisplay(landscape: true, "landscape again"))
        XCTAssertEqual(isSplit(), true, "landscape keeps its own choice (split) after the rotation")
        keyboard.assertFullyDrawn("landscape split", screenshot: "orientation-landscape-split")
        let before = keyboard.value
        keyboard.tapKey("g.2", wait: 0.5)
        // Not a count: re-focusing the field after a rotation can leave its word selected, and a key replaces it.
        XCTAssertNotEqual(keyboard.value, before, "landscape: the split keyboard types")

        // And portrait again: full, by itself.
        XCTAssertTrue(turnDisplay(landscape: false, "portrait again"))
        XCTAssertEqual(isSplit(), false, "portrait keeps its own choice (full) after the rotation")
        assertDrawn("portrait full again", screenshot: "orientation-portrait-full-again")
        let typed = keyboard.value
        keyboard.tapKey("g", wait: 0.5)
        XCTAssertNotEqual(keyboard.value, typed, "portrait: the full keyboard types")
    }

    /// The dictation bar (Scribble by default) spans the whole keyboard width: × and the style chip at the left edge,
    /// the language chip and ✓ at the right, the paper note in between. Needs the fake recording session, which the
    /// host turns on in the App Group (scripts/verify.sh does, around this test):
    /// `debug.syntheticDictationStyle = scribble`, `debug.syntheticCaption = <text>`.
    func testDictationBarSpansTheFullWidth() throws {
        let keyboard = LiveKeyboard.launch(self, prefill: "Go")
        let style = keyboard.element("keyboard.dictation.styleChip")
        guard style.waitForExistence(timeout: 4) else {
            throw XCTSkip("Needs the fake dictation session: set debug.syntheticDictationStyle in the App Group (scripts/verify.sh)")
        }
        Thread.sleep(forTimeInterval: 1.5) // let the ink draw
        guard let frames = KeyboardFrames.read(keyboard.app),
              let styleChip = frames.elements["keyboard.dictation.styleChip"],
              let language = frames.elements["keyboard.dictation.languageChip"] else {
            return XCTFail("dictation bar chips")
        }
        let pixels = ScreenPixels()
        keyboard.attach(pixels.image, name: "dictation-bar")
        let view = frames.view
        // × sits before the style chip and ✓ after the language chip: each chip starts within a fifth of the view's
        // width from its edge (closed: ~84pt, unfolded: ~95pt of 800), so nothing is squeezed into the middle.
        let edge = max(100, view.width * 0.2)
        XCTAssertLessThan(styleChip.minX - view.minX, edge, "style chip at the left edge: \(styleChip) in \(view)")
        XCTAssertLessThan(view.maxX - language.maxX, edge, "language chip at the right edge: \(language) in \(view)")
        XCTAssertGreaterThan(language.minX - styleChip.maxX, view.width * 0.4, "the note fills the middle")
        // The note is drawn between the chips: along the bar's middle, most of the span isn't bare platter.
        let y = styleChip.midY
        let platter = pixels.rgb(view.minX + 2, frames.gridTop.map { $0 + 1 } ?? view.maxY - 2)
        var drawn = 0, total = 0
        var x = styleChip.maxX + 8
        while x < language.minX - 8 {
            total += 1
            // Look a few points up and down: the note's paper or its ink.
            if [-6, 0, 6].contains(where: { ScreenPixels.distance(pixels.rgb(x, y + CGFloat($0)), platter) > 10 }) { drawn += 1 }
            x += 4
        }
        XCTAssertGreaterThan(Double(drawn) / Double(max(total, 1)), 0.8,
                             "the Scribble note spans the bar between the chips (\(drawn)/\(total) columns drawn)")
    }
}
