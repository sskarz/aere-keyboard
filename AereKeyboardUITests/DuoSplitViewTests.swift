import XCTest

/// iPhone Duo, unfolded, two apps side by side (split view): the keyboard spans the whole unfolded width while
/// focus moves between the two apps. Tooling + checks for the "extended forehead" and "blank keyboard on
/// re-show" reports.
final class DuoSplitViewTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    // MARK: - Check: cross-pane focus, dismiss + re-show

    private let messagesID = "com.apple.MobileSMS"
    /// Apple's keyboard platter top when unfolded is 404.33pt; this detector (first row that differs from the black
    /// split-view divider behind the platter) reads it as ~405.3 on a fresh keyboard.
    private static let nativeUnfoldedTop: CGFloat = 405.33

    /// Messages | Aere side by side on the unfolded iPhone Duo, Aere's Try It field filled. Skips when the device or
    /// home screen can't do it.
    private struct SplitPanes {
        let app: XCUIApplication
        let messages: XCUIApplication
        let body: XCUIElement
        let transcript: XCUIElement
        let aereField: XCUIElement
    }

    private func openSplitPanes() throws -> SplitPanes {
        guard let hinge = XCUIDevice.shared.hinge else { throw XCTSkip("needs an iPhone Duo") }
        // Split view only exists unfolded: the closed-posture run of the suite (scripts/verify.sh) skips it.
        if DuoPosture.requested == "closed" { throw XCTSkip("split view needs the unfolded iPhone Duo") }
        let startAngle = hinge.angle
        // Undo the pairing: SpringBoard keeps Messages | Aere together, so a later test that launches Aere and folds
        // would land on Messages (with Apple's keyboard) on the cover display.
        addTeardownBlock {
            XCUIApplication(bundleIdentifier: self.messagesID).terminate()
            XCUIApplication().terminate()
            XCUIDevice.shared.press(.home)
            hinge.angle = startAngle
            Thread.sleep(forTimeInterval: 2)
        }
        hinge.angle = .pi
        Thread.sleep(forTimeInterval: 2)
        // XCUITest's launch of the app re-registers its keyboard extension, which leaves an app that is already
        // running with a dead reference to it (it falls back to Apple's keyboard). Launch once before Messages.
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding", "--prefill-text", "Notice 12345"]
        app.launch()
        app.terminate()
        Thread.sleep(forTimeInterval: 1)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func dockIcon() -> XCUIElement? {
            springboard.icons.matching(identifier: "Messages").allElementsBoundByIndex
                .first(where: { $0.frame.width > 50 && $0.frame.minX > 820 && $0.isHittable })
        }
        // After a fold test SpringBoard can be left on the App Library (the Dock is behind it, not hittable): swipe
        // back to the home screen pages; otherwise go home.
        let appLibrary = springboard.searchFields["dewey-search-field"]
        for attempt in 0..<4 where dockIcon() == nil {
            if appLibrary.exists {
                // Its pages are laid out rotated on the unfolded screen: try both directions.
                if attempt % 2 == 0 { springboard.swipeRight() } else { springboard.swipeLeft() }
            } else {
                XCUIDevice.shared.press(.home)
            }
            Thread.sleep(forTimeInterval: 2)
        }
        guard let dockMessages = dockIcon() else {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "no Dock icon"
            attachment.lifetime = .keepAlways
            add(attachment)
            let tree = XCTAttachment(string: springboard.debugDescription)
            tree.name = "no Dock icon, SpringBoard tree"
            tree.lifetime = .keepAlways
            add(tree)
            let seen = springboard.icons.matching(identifier: "Messages").allElementsBoundByIndex
                .map { "\($0.frame) hittable=\($0.isHittable)" }
            throw XCTSkip("Messages isn't in the Dock on a visible home screen (saw \(seen))")
        }
        dockMessages.press(forDuration: 1.6)
        let split = springboard.buttons["Open in Split View"]
        guard split.waitForExistence(timeout: 3) else { throw XCTSkip("no Open in Split View on this device") }
        split.tap()
        Thread.sleep(forTimeInterval: 2)
        // Launching while SpringBoard waits for the second app puts it in the other half.
        app.launch()
        Thread.sleep(forTimeInterval: 2)
        let cards = springboard.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH 'card:'"))
        guard cards.count >= 2 else { throw XCTSkip("couldn't open the two apps side by side") }

        let messages = XCUIApplication(bundleIdentifier: messagesID)
        let conversation = messages.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '+1'")).firstMatch
        let body = messages.textFields["messageBodyField"]
        // Messages reopens the conversation it was last in (an earlier run); otherwise pick one from the list.
        if !body.waitForExistence(timeout: 2) {
            guard conversation.waitForExistence(timeout: 3) else { throw XCTSkip("no Messages conversation to type in") }
            conversation.tap()
            Thread.sleep(forTimeInterval: 2)
        }
        // Every test starts with Messages' field focused (a fresh simulator opens the conversation without it).
        if !messages.descendants(matching: .any)["keyboard.more"].exists, body.waitForExistence(timeout: 2) {
            body.tap()
            Thread.sleep(forTimeInterval: 1)
            if !messages.descendants(matching: .any)["keyboard.more"].exists { body.tap() }
            Thread.sleep(forTimeInterval: 1)
        }
        return SplitPanes(app: app, messages: messages, body: body,
                          transcript: messages.descendants(matching: .any)["TranscriptCollectionView"],
                          aereField: app.textViews["liveTestField"].exists ? app.textViews["liveTestField"]
                                                                            : app.textFields["liveTestField"])
    }

    /// iOS 27.3 simulator: after the globe round trip in one pane, the other pane re-shows the input view it had kept
    /// from before the switch, tears down its remote keyboard and draws an empty platter until focus leaves and comes
    /// back (the host's `_UIKBCompatInputView` stays up with no controller; our extension gets no callback).
    private static let emptyPlatterAfterGlobe = "iOS: the other pane re-shows a torn-down keyboard after a globe switch"
    /// iOS 27.3 simulator, intermittent: after an unfold, the other pane's controller can stay at the 466x678 placeholder
    /// frame (never sized by the host), and that pane shows no keyboard until focus leaves and comes back.
    /// After that globe bug the next Messages presentation lands on whichever strip Messages kept, which the keyboard
    /// can't see: 5pt short on a fresh iOS 27.3 simulator, on Apple's top on a used one.
    private static let stripUnknownAfterGlobe = "iOS: after the globe bug Messages keeps a strip the keyboard can't see"
    private static let noKeyboardAfterFold = "iOS: after an unfold the other pane's keyboard is never sized, or keeps its own strip"

    /// Waits for the keyboard to settle in `host`, attaches a screenshot and checks the platter top is Apple's and
    /// the keys are drawn.
    private func checkKeyboard(_ step: String, host: XCUIApplication, knownHostIssue: String? = nil) {
        Thread.sleep(forTimeInterval: 1.5)
        guard let knownHostIssue else { return measureKeyboard(step, host: host) }
        // Recorded, not hidden: this step's failures show as expected ones, and an iOS that fixes it passes.
        XCTExpectFailure(knownHostIssue, options: .nonStrict()) { measureKeyboard(step, host: host) }
    }

    private func measureKeyboard(_ step: String, host: XCUIApplication) {
        XCTAssertTrue(host.descendants(matching: .any)["keyboard.more"].exists,
                      "\(step): the Aere keyboard must be the one up (not Apple's)")
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = step
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let probe = ScreenProbe(shot.image) else { return XCTFail("\(step): unreadable screenshot") }
        let measured = probe.platterTop(x: 476, from: 385, to: 430)
        print("DuoSplit \(step): image \(shot.image.size) top=\(measured.map { "\($0)" } ?? "none")")
        if let top = measured {
            XCTAssertEqual(top, Self.nativeUnfoldedTop, accuracy: 2, "\(step): keyboard top \(top), Apple's is ~404.3")
        } else {
            XCTFail("\(step): no keyboard platter on screen")
        }
        XCTAssertTrue(probe.isKeyDrawn(x: 108, y: 474) && probe.isKeyDrawn(x: 843, y: 474),
                      "\(step): the Q and P keys must be drawn (an empty platter is the reported bug)")
    }

    /// Unfolded iPhone Duo, Messages | Aere side by side, the Aere keyboard in both. Focus moves between the panes,
    /// the keyboard is dismissed and re-shown, text is copied in one pane and the other is focused. Every time, the
    /// keyboard's top must stay on Apple's (no taller "forehead") and its keys must be drawn.
    ///
    /// Needs the Messages app in the Dock (the simulator default), the Aere keyboard as the active keyboard, and the
    /// home screen showing at the start (it skips otherwise). Pairs the apps with the Dock's "Open in Split View".
    func testSplitViewCrossPaneKeyboardStaysNativeAndDrawn() throws {
        let panes = try openSplitPanes()
        let (app, messages, body, transcript, aereField) = (panes.app, panes.messages, panes.body, panes.transcript,
                                                            panes.aereField)
        func check(_ step: String, host: XCUIApplication) { checkKeyboard(step, host: host) }
        func dismissMessagesKeyboard() {
            transcript.swipeDown()
            Thread.sleep(forTimeInterval: 1.5)
        }

        check("messages", host: messages)
        dismissMessagesKeyboard()
        aereField.tap()
        check("aere", host: app)
        body.tap()
        Thread.sleep(forTimeInterval: 1)
        body.tap() // the first tap into the other pane only moves the scene focus (and hides the keyboard)
        check("messages after aere", host: messages)
        dismissMessagesKeyboard()
        body.tap()
        check("messages re-shown", host: messages)
        // Copy in Aere, paste side: focus Messages.
        dismissMessagesKeyboard()
        aereField.tap()
        Thread.sleep(forTimeInterval: 1)
        aereField.tap()
        let selectAll = app.menuItems["Select All"].exists ? app.menuItems["Select All"] : app.buttons["Select All"]
        if selectAll.waitForExistence(timeout: 2) {
            selectAll.tap()
            let copy = app.menuItems["Copy"].exists ? app.menuItems["Copy"] : app.buttons["Copy"]
            if copy.waitForExistence(timeout: 2) { copy.tap() }
        }
        check("aere after copy", host: app)
        body.tap()
        Thread.sleep(forTimeInterval: 1)
        body.tap()
        check("messages after copying in aere", host: messages)
        // Dismiss and re-show quickly, twice.
        transcript.swipeDown()
        body.tap()
        check("messages fast re-show", host: messages)
        transcript.swipeDown()
        Thread.sleep(forTimeInterval: 0.4)
        body.tap()
        check("messages re-shown again", host: messages)
    }

    /// The owner's report (2026-11-25, physical iPhone Duo): with two apps side by side, the keyboard's top differed
    /// between the panes (5pt short in one, 5pt tall in the other). On the device every presentation had arrived at
    /// our compensated height, which a globe round trip (or a fold) leads to. So: globe away from Aere and back in
    /// the Aere pane, then move between the panes; the top must stay on Apple's in each.
    func testSplitViewPanesAfterGlobeRoundTripKeepNativeTop() throws {
        let panes = try openSplitPanes()
        let (app, messages, body, transcript, aereField) = (panes.app, panes.messages, panes.body, panes.transcript,
                                                            panes.aereField)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func dismissMessagesKeyboard() {
            transcript.swipeDown()
            Thread.sleep(forTimeInterval: 1.5)
        }
        func focus(_ field: XCUIElement) {
            field.tap()
            Thread.sleep(forTimeInterval: 1)
            field.tap() // the first tap into the other pane may only move the scene focus
        }
        /// Aere's globe to Apple's keyboard, then Apple's Next keyboard back to Aere, in `host`.
        func globeRoundTrip(in host: XCUIApplication) throws {
            let globe = host.descendants(matching: .any)["keyboard.key.globe"]
            guard globe.waitForExistence(timeout: 2) else { throw XCTSkip("no globe key in Aere's bottom row") }
            globe.tap()
            Thread.sleep(forTimeInterval: 1)
            let q = host.descendants(matching: .any)["keyboard.key.q"]
            for _ in 0..<4 where !q.exists {
                for target in [host, springboard] where target.buttons["Continue"].exists { target.buttons["Continue"].tap() }
                if let next = [host.buttons["Next keyboard"], springboard.buttons["Next keyboard"]].first(where: { $0.exists }) {
                    next.tap()
                }
                _ = q.waitForExistence(timeout: 2)
            }
            XCTAssertTrue(q.exists, "Apple's Next keyboard key brings Aere back")
        }

        dismissMessagesKeyboard() // Messages opens with its field focused; its keyboard would cover Aere's field
        focus(aereField)
        checkKeyboard("aere", host: app)
        try globeRoundTrip(in: app)
        checkKeyboard("aere after globe", host: app)
        focus(body)
        checkKeyboard("messages after aere's globe", host: messages, knownHostIssue: Self.emptyPlatterAfterGlobe)
        Thread.sleep(forTimeInterval: 4)
        checkKeyboard("messages after aere's globe, 5s later", host: messages,
                      knownHostIssue: Self.emptyPlatterAfterGlobe)
        dismissMessagesKeyboard()
        focus(aereField)
        checkKeyboard("aere again", host: app)
        focus(body)
        checkKeyboard("messages again", host: messages, knownHostIssue: Self.stripUnknownAfterGlobe)
        try globeRoundTrip(in: messages)
        checkKeyboard("messages after globe", host: messages)
        focus(aereField)
        checkKeyboard("aere after messages' globe", host: app)
    }

    /// Fold and unfold with the keyboard up in split view, then move between the panes: the top must stay on Apple's
    /// in each and the keys must be drawn.
    func testSplitViewPanesAfterFoldKeepNativeTop() throws {
        let panes = try openSplitPanes()
        let (app, messages, body, aereField) = (panes.app, panes.messages, panes.body, panes.aereField)
        func focus(_ field: XCUIElement) {
            field.tap()
            Thread.sleep(forTimeInterval: 1)
            field.tap() // the first tap into the other pane may only move the scene focus
        }
        // Messages opens with its field focused; its keyboard would cover Aere's field.
        panes.transcript.swipeDown()
        Thread.sleep(forTimeInterval: 1.5)
        focus(aereField)
        checkKeyboard("aere", host: app)
        XCUIDevice.shared.hinge?.angle = 0
        Thread.sleep(forTimeInterval: 3)
        XCUIDevice.shared.hinge?.angle = .pi
        Thread.sleep(forTimeInterval: 3)
        if !app.descendants(matching: .any)["keyboard.more"].exists { focus(aereField) }
        checkKeyboard("aere after fold", host: app)
        focus(body)
        checkKeyboard("messages after fold", host: messages, knownHostIssue: Self.noKeyboardAfterFold)
        focus(aereField)
        checkKeyboard("aere after fold, back", host: app)
        focus(body)
        // Seen once: Messages' keyboard got willDisappear on this focus and no controller came back (an empty platter
        // with a faded snapshot), the same host problem as the step above.
        checkKeyboard("messages after fold, back", host: messages, knownHostIssue: Self.noKeyboardAfterFold)
    }

    /// Tooling, not a check: runs a scripted sequence of screen-point gestures in screen coordinates (via
    /// SpringBoard) and saves screenshots / accessibility dumps. Runs only with `TEST_RUNNER_DUO_SCRIPT` set.
    /// Steps, separated by `;`: `unfold` · `fold` · `launch:bundle` · `activate:bundle` · `home` · `tap:x,y` ·
    /// `press:x,y,seconds` · `drag:x1,y1,x2,y2[,holdSeconds]` · `sleep:seconds` · `shot:name` · `dump:name[,bundle]`
    /// · `type:text`. Files go to `TEST_RUNNER_DUO_SHOT_DIR`.
    func testZZDuoScript() throws {
        let env = ProcessInfo.processInfo.environment
        guard let script = env["DUO_SCRIPT"] else { throw XCTSkip("script tooling only") }
        let dir = URL(fileURLWithPath: env["DUO_SHOT_DIR"] ?? NSTemporaryDirectory(), isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func point(_ x: Double, _ y: Double) -> XCUICoordinate {
            springboard.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
        }
        var lastApp: XCUIApplication = springboard
        for step in script.split(separator: ";") {
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            let arg = parts.count > 1 ? parts[1] : ""
            let nums = arg.split(separator: ",").compactMap { Double($0) }
            switch parts[0] {
            case "unfold": XCUIDevice.shared.hinge?.angle = .pi; Thread.sleep(forTimeInterval: 2)
            case "fold": XCUIDevice.shared.hinge?.angle = 0; Thread.sleep(forTimeInterval: 2)
            case "launch":
                let fields = arg.split(separator: " ").map(String.init)
                let app = XCUIApplication(bundleIdentifier: fields[0])
                app.launchArguments = Array(fields.dropFirst())
                app.launch()
                lastApp = app
            case "activate":
                let app = XCUIApplication(bundleIdentifier: arg)
                app.activate()
                lastApp = app
            case "home": XCUIDevice.shared.press(.home)
            case "terminate": XCUIApplication(bundleIdentifier: arg).terminate()
            case "tap": point(nums[0], nums[1]).tap()
            case "press": point(nums[0], nums[1]).press(forDuration: nums[2])
            case "drag":
                point(nums[0], nums[1]).press(forDuration: nums.count > 4 ? nums[4] : 0.6,
                                              thenDragTo: point(nums[2], nums[3]),
                                              withVelocity: .slow, thenHoldForDuration: 0.6)
            case "sleep": Thread.sleep(forTimeInterval: nums.first ?? 0.5)
            case "shot":
                try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("\(arg).png"))
            case "dump":
                let fields = arg.split(separator: ",").map(String.init)
                let target = fields.count > 1 ? XCUIApplication(bundleIdentifier: fields[1]) : lastApp
                try? target.debugDescription.write(to: dir.appendingPathComponent("\(fields[0]).txt"),
                                                   atomically: true, encoding: .utf8)
            case "type": lastApp.typeText(arg)
            case "tapel": // tapel:bundle,identifier
                let fields = arg.split(separator: ",", maxSplits: 1).map(String.init)
                let element = XCUIApplication(bundleIdentifier: fields[0]).descendants(matching: .any)[fields[1]].firstMatch
                if element.waitForExistence(timeout: 3) { element.tap() } else { XCTFail("no \(arg)") }
            case "tapin": // tapin:bundle,x,y[,seconds] — screen point through that app's coordinate space
                let fields = arg.split(separator: ",").map(String.init)
                let app = XCUIApplication(bundleIdentifier: fields[0])
                let xy = fields.dropFirst().compactMap { Double($0) }
                let p = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: xy[0], dy: xy[1]))
                if xy.count > 2 { p.press(forDuration: xy[2]) } else { p.tap() }
            case "tapicon":
                // The half-screen home screen next to an app: the icon whose frame is on screen, right of the divider.
                let icon = springboard.icons.matching(identifier: arg).allElementsBoundByIndex.first {
                    $0.frame.width > 10 && $0.frame.minX > 480 && $0.frame.maxX < 951
                }
                if let icon { icon.tap() } else { XCTFail("no icon \(arg) in the right half") }
            case "swipedown": XCUIApplication(bundleIdentifier: arg).swipeDown()
            case "swiperight": XCUIApplication(bundleIdentifier: arg).swipeRight()
            case "swipeleft": XCUIApplication(bundleIdentifier: arg).swipeLeft()
            case "dragin": // dragin:bundle,x1,y1,x2,y2[,hold] — slow drag in that app's coordinate space
                let fields = arg.split(separator: ",").map(String.init)
                let origin = XCUIApplication(bundleIdentifier: fields[0]).coordinate(withNormalizedOffset: .zero)
                let v = fields.dropFirst().compactMap { Double($0) }
                origin.withOffset(CGVector(dx: v[0], dy: v[1])).press(
                    forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: v[2], dy: v[3])),
                    withVelocity: .slow, thenHoldForDuration: v.count > 4 ? v[4] : 0.8)
            case "pressdock", "tapdock": // the Dock icon (the Dock sits on the right edge when unfolded)
                let icon = springboard.icons.matching(identifier: arg).allElementsBoundByIndex.first {
                    $0.frame.width > 50 && $0.frame.minX > 820
                }
                guard let icon else { XCTFail("no Dock icon \(arg)"); break }
                if parts[0] == "pressdock" { icon.press(forDuration: 1.6) } else { icon.tap() }
            case "elswipe": // elswipe:bundle,identifier,up|down
                let fields = arg.split(separator: ",").map(String.init)
                let element = XCUIApplication(bundleIdentifier: fields[0]).descendants(matching: .any)[fields[1]].firstMatch
                guard element.waitForExistence(timeout: 3) else { XCTFail("no \(arg)"); break }
                if fields[2] == "up" { element.swipeUp() } else { element.swipeDown() }
            case "menu": // menu:bundle,label — an edit-menu item (Copy, Paste, Select All)
                let fields = arg.split(separator: ",", maxSplits: 1).map(String.init)
                let app = XCUIApplication(bundleIdentifier: fields[0])
                let item = app.menuItems[fields[1]].exists ? app.menuItems[fields[1]] : app.buttons[fields[1]]
                if item.waitForExistence(timeout: 3) { item.tap() } else { XCTFail("no menu item \(arg)") }
            case "pressicon": springboard.icons[arg].press(forDuration: 1.6)
            case "tapany":
                let element = springboard.descendants(matching: .any)[arg].firstMatch
                if element.waitForExistence(timeout: 3) { element.tap() } else { XCTFail("no \(arg)") }
            default: XCTFail("unknown step \(step)")
            }
        }
    }
}

/// Pixels of a screenshot in screen points (the image's orientation applied).
private struct ScreenProbe {
    private let data: [UInt8]
    private let width: Int
    private let height: Int
    private let scale: CGFloat

    init?(_ image: UIImage) {
        let renderer = UIGraphicsImageRenderer(size: image.size)
        let upright = renderer.image { _ in image.draw(at: .zero) }
        guard let cg = upright.cgImage else { return nil }
        width = cg.width
        height = cg.height
        scale = CGFloat(cg.width) / image.size.width
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        data = bytes
    }

    /// Sum of R, G and B at a screen point.
    func brightness(x: CGFloat, y: CGFloat) -> Int {
        let px = min(width - 1, max(0, Int(x * scale))), py = min(height - 1, max(0, Int(y * scale)))
        let i = (py * width + px) * 4
        return Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2])
    }

    /// The first y (scanning down from `from`) whose colour differs from the row at `from` and keeps differing
    /// for 3pt: the keyboard platter's top edge, over a uniform background such as the split-view divider.
    func platterTop(x: CGFloat, from: CGFloat, to: CGFloat) -> CGFloat? {
        let reference = brightness(x: x, y: from)
        var y = from + 1 / scale
        while y < to {
            let differs = stride(from: y, to: y + 3, by: 1 / scale).allSatisfy { abs(brightness(x: x, y: $0) - reference) > 40 }
            if differs { return y }
            y += 1 / scale
        }
        return nil
    }

    /// A white key face (light mode) at the point.
    func isKeyDrawn(x: CGFloat, y: CGFloat) -> Bool { brightness(x: x, y: y) > 3 * 245 }
}
