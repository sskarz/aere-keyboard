import UIKit
import XCTest

@MainActor
final class EmojiKeyboardTests: XCTestCase {
    private var suiteNames: [String] = []

    override func tearDown() {
        for name in suiteNames {
            UserDefaults().removePersistentDomain(forName: name)
        }
        suiteNames.removeAll()
        super.tearDown()
    }

    private func freshDefaults() -> UserDefaults {
        let name = "EmojiKeyboardTests.\(UUID().uuidString)"
        suiteNames.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func catalog(maxVersion: Int = 170) throws -> EmojiCatalog {
        let url = try XCTUnwrap(EmojiCatalog.bundledResourceURL, "emoji.json must be bundled")
        return try EmojiCatalog(contentsOf: url, maxEmojiVersion: maxVersion)
    }

    // MARK: - Data

    func testBundledDataLoads() throws {
        let catalog = try catalog()
        XCTAssertEqual(catalog.dataMaxEmojiVersion, 170, "Generated for iOS 26.4 / 27 (Emoji 17.0)")
        XCTAssertGreaterThan(catalog.totalCount, 1800)
        XCTAssertLessThan(catalog.totalCount, 2100)
        XCTAssertTrue(catalog.categories.allSatisfy { !$0.items.isEmpty })
        XCTAssertNotNil(EmojiCatalog.shared(), "The running iOS version must load the shared catalog")

        let all = catalog.allItems.map(\.glyph)
        XCTAssertEqual(Set(all).count, all.count, "No duplicate base emoji")
        XCTAssertFalse(all.contains("🏻"), "Bare skin-tone modifiers are hidden")
        XCTAssertFalse(all.contains("🦰"), "Hair components are hidden")
        XCTAssertFalse(all.contains { $0.unicodeScalars.contains { (0x1F3FB...0x1F3FF).contains($0.value) } },
                       "Tone variants live under their base emoji, not in the grid")
    }

    func testCategoryOrderMatchesAppleKeyboard() throws {
        let catalog = try catalog()
        XCTAssertEqual(catalog.categories.map(\.title), [
            "Smileys & People", "Animals & Nature", "Food & Drink", "Activity",
            "Travel & Places", "Objects", "Symbols", "Flags",
        ])
        XCTAssertEqual(catalog.categories.map(\.symbolName).count, 8)
        XCTAssertEqual(catalog.categories[0].items.prefix(3).map(\.glyph), ["😀", "😃", "😄"])
        XCTAssertEqual(catalog.categories[1].items.first?.glyph, "🙈", "Monkeys open Animals & Nature on iOS")
        XCTAssertEqual(catalog.categories[2].items.first?.glyph, "🍇")
        XCTAssertEqual(catalog.categories[3].items.first?.glyph, "⚽")
        XCTAssertEqual(catalog.categories[7].items.first?.glyph, "🏁")

        func category(of glyph: String) -> String? {
            catalog.categories.first { $0.items.contains { $0.glyph == glyph } }?.id
        }
        XCTAssertEqual(category(of: "❤️"), "symbols", "Hearts sit in Symbols on iOS")
        XCTAssertEqual(category(of: "👗"), "smileys", "Clothing sits in Smileys & People on iOS")
        XCTAssertEqual(category(of: "☀️"), "animals", "Weather sits in Animals & Nature on iOS")
        XCTAssertEqual(category(of: "🏄"), "activity", "Sports people sit in Activity on iOS")
        XCTAssertEqual(category(of: "🎸"), "activity", "Instruments sit in Activity on iOS")
        XCTAssertEqual(category(of: "⌚"), "objects")
        XCTAssertEqual(category(of: "🇺🇸"), "flags")
    }

    func testVersionFilteringHidesEmojiNewerThanTheOS() throws {
        // Emoji 18.0 is not on any shipping iOS, so it is never in the bundled data.
        let full = try catalog(maxVersion: 999)
        XCTAssertFalse(full.contains("🫫"), "cracking face (E18.0) must be excluded")
        XCTAssertFalse(full.contains("🛙"), "lighthouse (E18.0) must be excluded")
        XCTAssertLessThanOrEqual(full.allItems.map(\.version).max() ?? 0, 170)

        let ios27 = try catalog(maxVersion: EmojiVersionSupport.maxEmojiVersion(iOSMajor: 27, minor: 0))
        XCTAssertTrue(ios27.contains("🫪"), "distorted face (E17.0) is on iOS 26.4+/27")
        XCTAssertTrue(ios27.contains("🫩"), "face with bags under eyes (E16.0)")

        let ios18 = try catalog(maxVersion: EmojiVersionSupport.maxEmojiVersion(iOSMajor: 18, minor: 0))
        XCTAssertFalse(ios18.contains("🫩"), "E16.0 needs iOS 18.4")
        XCTAssertFalse(ios18.contains("🫪"))
        XCTAssertTrue(ios18.contains("🙂‍↕️"), "E15.1 is on iOS 17.4+")
        XCTAssertLessThan(ios18.totalCount, ios27.totalCount)
        XCTAssertTrue(ios18.allItems.allSatisfy { $0.version <= 151 })

        XCTAssertEqual(EmojiVersionSupport.maxEmojiVersion(iOSMajor: 26, minor: 4), 170)
        XCTAssertEqual(EmojiVersionSupport.maxEmojiVersion(iOSMajor: 26, minor: 0), 160)
        XCTAssertEqual(EmojiVersionSupport.maxEmojiVersion(iOSMajor: 18, minor: 4), 160)
        XCTAssertEqual(EmojiVersionSupport.maxEmojiVersion(iOSMajor: 17, minor: 4), 151)
    }

    func testSkinToneVariantsAndMultiPersonPairs() throws {
        let catalog = try catalog()
        let thumbs = try XCTUnwrap(catalog.baseItem(for: "👍"))
        XCTAssertEqual(thumbs.tones, ["👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"])
        XCTAssertFalse(thumbs.isMultiPerson)
        XCTAssertEqual(catalog.baseItem(for: "👍🏾")?.glyph, "👍", "Tone variants resolve to their base")
        XCTAssertFalse(try XCTUnwrap(catalog.baseItem(for: "😀")).supportsSkinTones)

        let handshake = try XCTUnwrap(catalog.baseItem(for: "🤝"))
        XCTAssertTrue(handshake.isMultiPerson)
        XCTAssertEqual(handshake.pairVariant(1, 2), "🫱🏻\u{200D}🫲🏼")
        XCTAssertEqual(handshake.pairVariant(3, 3), "🤝🏽", "Same-tone pairs use the single-tone sequence")
        let pair = try XCTUnwrap(handshake.tonePair(of: "🫱🏿\u{200D}🫲🏻"))
        XCTAssertEqual(pair.0, 5)
        XCTAssertEqual(pair.1, 1)
        XCTAssertEqual(catalog.baseItem(for: "🫱🏻\u{200D}🫲🏼")?.glyph, "🤝")
        XCTAssertNotNil(catalog.baseItem(for: "💏")?.pairs)
        XCTAssertGreaterThan(catalog.allItems.filter(\.supportsSkinTones).count, 280)
    }

    // MARK: - Search

    func testKeywordSearchHeart() throws {
        let results = try catalog().search("heart")
        XCTAssertGreaterThan(results.count, 15)
        XCTAssertEqual(results.first?.glyph, "❤️", "The plain red heart ranks first")
        XCTAssertTrue(results.prefix(25).contains { $0.glyph == "💔" })
        XCTAssertTrue(results.contains { $0.glyph == "😍" }, "CLDR keyword match (smiling face with heart-eyes)")
        for item in results {
            XCTAssertTrue((item.labelWords + item.keywords).contains { $0.hasPrefix("heart") }, "\(item.label)")
        }
    }

    func testKeywordSearchCat() throws {
        let results = try catalog().search("cat")
        XCTAssertEqual(results.first?.glyph, "🐈", "Exact label 'cat' first")
        XCTAssertTrue(results.prefix(5).contains { $0.glyph == "🐱" })
        XCTAssertTrue(results.contains { $0.glyph == "😺" })
        XCTAssertEqual(try catalog().search("  CAT ").first?.glyph, "🐈", "Case and whitespace insensitive")
    }

    func testKeywordSearchThumbs() throws {
        let catalog = try catalog()
        let results = catalog.search("thumbs")
        XCTAssertEqual(Set(results.prefix(2).map(\.glyph)), ["👍", "👎"])
        XCTAssertEqual(catalog.search("thumbs up").first?.glyph, "👍")
        XCTAssertEqual(catalog.search("thu do").first?.glyph, "👎", "Every word prefix-matches")
        XCTAssertTrue(catalog.search("").isEmpty)
        XCTAssertTrue(catalog.search("qzxv").isEmpty)
    }

    // MARK: - Recents & skin tone persistence

    func testRecentsRankByTimeDecayedFrequency() {
        let defaults = freshDefaults()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = EmojiStore(defaults: defaults, now: { now })

        XCTAssertFalse(store.hasUserRecents)
        XCTAssertEqual(store.recentEmoji, EmojiStore.defaultRecents, "Seeded so the first page is never empty")

        store.recordUse("😀")
        store.recordUse("😀")
        store.recordUse("😀")
        store.recordUse("🍕")
        XCTAssertEqual(store.recentEmoji, ["😀", "🍕"], "More uses rank first")

        // 30 days later a single use beats three stale ones: 3 * 0.9^30 ≈ 0.13 < 1.
        now = now.addingTimeInterval(30 * 86_400)
        store.recordUse("🎉")
        XCTAssertEqual(store.recentEmoji.first, "🎉")
        XCTAssertEqual(store.recentEmoji.last, "🍕")

        // Re-using decays the old score before adding 1.
        store.recordUse("😀")
        let entry = try? XCTUnwrap(store.entries.first { $0.emoji == "😀" })
        XCTAssertEqual(entry?.score ?? 0, 3 * pow(0.9, 30) + 1, accuracy: 1e-6)
        XCTAssertEqual(store.recentEmoji.first, "😀")

        // Persisted across instances (keyboard relaunch).
        let reloaded = EmojiStore(defaults: defaults, now: { now })
        XCTAssertEqual(reloaded.recentEmoji, store.recentEmoji)
    }

    func testRecentsAreCappedAndKeepExactToneSequences() {
        let defaults = freshDefaults()
        var t = Date(timeIntervalSince1970: 1_800_000_000)
        let store = EmojiStore(defaults: defaults, now: { t })
        let glyphs = (0..<40).map { String(UnicodeScalar(0x1F600 + $0)!) }
        for glyph in glyphs {
            store.recordUse(glyph)
            t = t.addingTimeInterval(60)
        }
        XCTAssertEqual(store.recentEmoji.count, EmojiStore.maxRecents)
        XCTAssertEqual(store.recentEmoji.first, glyphs.last, "Ties are broken by recency")
        XCTAssertFalse(store.recentEmoji.contains(glyphs[0]))

        store.recordUse("👍🏽")
        XCTAssertEqual(store.recentEmoji.first, "👍🏽")
    }

    func testSkinTonePreferencePersists() throws {
        let catalog = try catalog()
        let thumbs = try XCTUnwrap(catalog.baseItem(for: "👍"))
        let defaults = freshDefaults()
        let store = EmojiStore(defaults: defaults)
        XCTAssertEqual(store.displayGlyph(for: thumbs), "👍")

        store.setPreferredVariant("👍🏽", forBase: "👍")
        XCTAssertEqual(store.displayGlyph(for: thumbs), "👍🏽")
        XCTAssertEqual(EmojiStore(defaults: defaults).displayGlyph(for: thumbs), "👍🏽", "Remembered across launches")

        store.setPreferredVariant("👍", forBase: "👍")
        XCTAssertNil(store.preferredVariant(forBase: "👍"), "Choosing the default yellow clears the preference")
        XCTAssertEqual(EmojiStore(defaults: defaults).displayGlyph(for: thumbs), "👍")
    }

    // MARK: - Emoji key in the letter grid

    func testEmojiKeyReplacesGlobeWhenNoOtherKeyboards() {
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 466, height: 220))
        grid.showGlobeKey = true
        grid.showEmojiKey = true
        grid.needsInputModeSwitchKey = false
        grid.layoutIfNeeded()
        let kinds = grid.renderedKeyFrames.map(\.kind)
        XCTAssertTrue(kinds.contains(.emoji))
        XCTAssertFalse(kinds.contains(.globe), "iOS shows the emoji face in the globe slot")
    }

    func testEmojiKeyFollowsGlobeWhenSwitchKeyNeeded() throws {
        func spaceWidth(_ grid: NativeKeyboardGridView) -> CGFloat {
            grid.renderedKeyFrames.first { if case .space = $0.kind { return true } else { return false } }?.visualFrame.width ?? 0
        }
        for width: CGFloat in [466, 744] {
            let plain = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: 220))
            plain.showGlobeKey = true
            plain.layoutIfNeeded()

            let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: 220))
            grid.showGlobeKey = true
            grid.showEmojiKey = true
            grid.needsInputModeSwitchKey = true
            grid.layoutIfNeeded()

            let frames = grid.renderedKeyFrames
            let globe = try XCTUnwrap(frames.first { $0.kind == .globe }?.visualFrame)
            let emoji = try XCTUnwrap(frames.first { $0.kind == .emoji }?.visualFrame)
            XCTAssertGreaterThanOrEqual(emoji.minX, globe.maxX, "Emoji key sits right after the globe")
            XCTAssertLessThan(emoji.minX - globe.maxX, 12, "Only the key gutter between globe and emoji")
            XCTAssertEqual(emoji.minY, globe.minY, accuracy: 0.5)
            XCTAssertLessThan(spaceWidth(grid), spaceWidth(plain), "Space shrinks to make room (width \(width))")
            XCTAssertEqual(grid.keyKind(at: CGPoint(x: emoji.midX, y: emoji.midY)), .emoji)
        }
    }

    // MARK: - Emoji keyboard view

    private func makeEmojiView(width: CGFloat = 452, height: CGFloat = 306, defaults: UserDefaults) throws -> (EmojiKeyboardView, UIWindow) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
        let view = EmojiKeyboardView(catalog: try catalog(), store: EmojiStore(defaults: defaults))
        view.frame = window.bounds
        window.addSubview(view)
        window.isHidden = false
        view.layoutIfNeeded()
        view.collectionView.layoutIfNeeded()
        return (view, window)
    }

    func testEmojiViewInsertsAndKeepsSectionsInAppleOrder() throws {
        let defaults = freshDefaults()
        let (view, window) = try makeEmojiView(defaults: defaults)
        defer { window.isHidden = true }
        var inserted: [String] = []
        view.onInsert = { inserted.append($0) }

        let cv = view.collectionView
        XCTAssertEqual(cv.numberOfSections, 9, "Frequently Used + 8 categories")
        XCTAssertEqual(cv.numberOfItems(inSection: 0), EmojiStore.defaultRecents.count)

        // Tap the first Smileys emoji.
        let indexPath = IndexPath(item: 0, section: 1)
        cv.delegate?.collectionView?(cv, didSelectItemAt: indexPath)
        XCTAssertEqual(inserted, ["😀"])
        XCTAssertEqual(view.store.recentEmoji.first, "😀", "Insert updates Frequently Used")
        XCTAssertEqual(cv.numberOfItems(inSection: 0), EmojiStore.defaultRecents.count, "Recents are not reshuffled while visible")
        view.reloadRecents()
        XCTAssertEqual(cv.numberOfItems(inSection: 0), EmojiStore.defaultRecents.count, "Topped up with defaults")
        cv.layoutIfNeeded()
        let firstRecent = cv.cellForItem(at: IndexPath(item: 0, section: 0))
        XCTAssertEqual(firstRecent?.accessibilityValue, "😀", "The used emoji leads Frequently Used")

        // Category jump + highlight.
        view.scrollToSection(8)
        XCTAssertEqual(view.selectedCategoryIndex, 8)
        view.scrollToSection(3)
        XCTAssertEqual(view.selectedCategoryIndex, 3)
        XCTAssertGreaterThan(cv.contentOffset.x, 0)

        // Like Apple's emoji keyboard: no section label row, the grid uses the full height.
        cv.setContentOffset(CGPoint(x: cv.contentOffset.x + 60, y: 0), animated: false)
        cv.layoutIfNeeded()
        let header = cv.layoutAttributesForSupplementaryElement(ofKind: EmojiStripLayout.headerKind, at: IndexPath(item: 0, section: 3))
        XCTAssertTrue(header == nil || header!.frame.height == 0, "No section label row")
        let cell = try XCTUnwrap(cv.layoutAttributesForItem(at: IndexPath(item: 0, section: 1)))
        XCTAssertGreaterThanOrEqual(cell.frame.width, 44, "Cells must be large tap targets")

        // Four rows of larger emoji (bigger tap targets in the fixed-height keyboard).
        let rows = Set((0..<10).compactMap { cv.layoutAttributesForItem(at: IndexPath(item: $0, section: 1))?.frame.minY })
        XCTAssertEqual(rows.count, 4)
    }

    func testSkinTonePickersInsertAndRememberTheChosenTone() throws {
        let (view, window) = try makeEmojiView(defaults: freshDefaults())
        defer { window.isHidden = true }
        var inserted: [String] = []
        view.onInsert = { inserted.append($0) }

        XCTAssertFalse(view.showSkinTonePicker(forBaseGlyph: "😀"), "No callout for emoji without tones")
        XCTAssertTrue(view.showSkinTonePicker(forBaseGlyph: "👍"))
        XCTAssertEqual(view.skinTonePickerOptions, ["👍", "👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"], "Default yellow + 5 tones")
        view.selectSkinToneOption(3)
        view.commitSkinTonePicker()
        XCTAssertNil(view.skinTonePickerOptions)
        XCTAssertEqual(inserted, ["👍🏽"])
        XCTAssertEqual(view.store.preferredVariant(forBase: "👍"), "👍🏽", "Chosen tone becomes the default")
        XCTAssertEqual(view.store.recentEmoji.first, "👍🏽", "Frequently Used keeps the exact toned sequence")

        let thumbsPath = try XCTUnwrap(view.catalog.categories.enumerated().lazy.compactMap { idx, cat in
            cat.items.firstIndex { $0.glyph == "👍" }.map { IndexPath(item: $0, section: idx + 1) }
        }.first)
        let cv = view.collectionView
        cv.layoutIfNeeded()
        XCTAssertEqual(cv.cellForItem(at: thumbsPath)?.accessibilityValue, "👍🏽",
                       "The grid shows the remembered tone")

        // Release away from the callout cancels without inserting.
        XCTAssertTrue(view.showSkinTonePicker(forBaseGlyph: "👋"))
        view.commitSkinTonePicker(accept: false)
        XCTAssertEqual(inserted.count, 1)

        // Multi-person emoji: one tone per person.
        XCTAssertTrue(view.showSkinTonePicker(forBaseGlyph: "🤝"))
        let pair = try XCTUnwrap(view.activePairPicker)
        XCTAssertEqual(pair.currentVariant, "🤝", "Starts on the default")
        pair.choose(person: 0, tone: 1)
        pair.choose(person: 1, tone: 5)
        XCTAssertEqual(pair.currentVariant, "🫱🏻\u{200D}🫲🏿")
        pair.commitPreview()
        XCTAssertNil(view.activePairPicker)
        XCTAssertEqual(inserted.last, "🫱🏻\u{200D}🫲🏿")
        XCTAssertEqual(view.store.preferredVariant(forBase: "🤝"), "🫱🏻\u{200D}🫲🏿")
        XCTAssertTrue(view.showSkinTonePicker(forBaseGlyph: "🤝"))
        XCTAssertEqual(view.activePairPicker?.currentVariant, "🫱🏻\u{200D}🫲🏿", "Re-opens on the remembered pair")
    }

    func testEmojiSearchModeShowsKeywordResults() throws {
        let (view, window) = try makeEmojiView(defaults: freshDefaults())
        defer { window.isHidden = true }
        view.setMode(.search)
        view.setSearchQuery("cat")
        XCTAssertEqual(view.currentSearchResults.first, "🐈")
        view.setSearchQuery("zzzzqq")
        XCTAssertTrue(view.currentSearchResults.isEmpty)
        view.setMode(.browse)
        XCTAssertEqual(view.searchQuery, "", "Leaving search clears the query")
    }

    // MARK: - Search vs. the host's text (device report 2026-11-26: Messages' send left search taking every key)

    func testSearchEndsWhenTheHostClearsTheFieldOnSend() {
        var watch = EmojiSearchHostWatch(before: "texting texting", after: "")
        watch.noteInsert("🔥", at: 10)
        XCTAssertFalse(watch.isHostChange(before: "texting texting🔥", after: "", now: 10.05), "the pick's echo")
        XCTAssertTrue(watch.isHostChange(before: "", after: "", now: 12), "send cleared the field")
        XCTAssertTrue(watch.isHostChange(before: nil, after: nil, now: 12), "nil context = cleared field")
    }

    func testSearchEndsOnASendRightAfterThePick() {
        // Empty field: the text from before the pick is "" too, so only "the host already showed the pick" tells a
        // quick send from a late echo.
        var watch = EmojiSearchHostWatch(before: "", after: "")
        watch.noteInsert("🔥", at: 10)
        XCTAssertFalse(watch.isHostChange(before: "", after: "", now: 10.03), "an echo from before the pick, in time")
        XCTAssertFalse(watch.isHostChange(before: "🔥", after: "", now: 10.08), "the pick's echo")
        XCTAssertTrue(watch.isHostChange(before: "", after: "", now: 10.4), "the host never goes back on its own")
    }

    func testSearchStaysOpenForEchoesOfItsOwnPicks() {
        var watch = EmojiSearchHostWatch(before: "Hi ", after: nil)
        XCTAssertFalse(watch.isHostChange(before: "Hi ", after: "", now: 1), "nothing changed")
        watch.noteInsert("🐈", at: 2)
        watch.noteInsert("🔥", at: 2.2)
        XCTAssertFalse(watch.isHostChange(before: "Hi 🐈", after: "", now: 2.25), "behind: the first pick only")
        XCTAssertFalse(watch.isHostChange(before: "Hi 🐈🔥", after: "", now: 2.3), "caught up")
        XCTAssertFalse(watch.isHostChange(before: "Hi 🐈🔥", after: "", now: 60), "the same text much later")
        XCTAssertTrue(watch.isHostChange(before: "Hi ", after: "", now: 60), "an old state long after the picks")
    }

    func testSearchEndsWhenATapMovesTheHostCursor() {
        let watch = EmojiSearchHostWatch(before: "see you at five", after: "")
        var moved = watch
        XCTAssertTrue(moved.isHostChange(before: "see you", after: " at five", now: 5), "cursor moved back")
        var start = watch
        XCTAssertTrue(start.isHostChange(before: "", after: "see you at five", now: 5), "cursor at the start")
        var edited = watch
        XCTAssertTrue(edited.isHostChange(before: "see you at six", after: "", now: 5), "the host's own edit")
    }

    func testSearchToleratesAHostThatSendsOnlyTheTextNearTheCursor() {
        var watch = EmojiSearchHostWatch(before: "A long first sentence. And a second one", after: "")
        watch.noteInsert("👍", at: 3)
        XCTAssertFalse(watch.isHostChange(before: "And a second one👍", after: "", now: 3.1), "a shorter window")
        XCTAssertFalse(watch.isHostChange(before: "Intro. A long first sentence. And a second one👍", after: "",
                                          now: 3.2), "a longer window")
    }

    // MARK: - Flick momentum and the frozen-grid bug

    /// The glide follows UIKit's own deceleration (`.normal`): the same projected distance and about the same
    /// duration (~2.7 s from 2.3 pt/ms, as the simulator measured for UIKit's own fling).
    func testMomentumCurveMatchesUIKitDeceleration() {
        let rate = Double(UIScrollView.DecelerationRate.normal.rawValue)
        XCTAssertEqual(EmojiMomentumScroller.decelerationRate, rate)
        // UIKit projected 426.5 -> 1571 for a 2.30 pt/ms flick on the iPad simulator.
        XCTAssertEqual(426.5 + EmojiMomentumScroller.totalDistance(velocity: 2.30), 1571, accuracy: 6)
        XCTAssertEqual(EmojiMomentumScroller.duration(velocity: 2.30), 2700, accuracy: 100)
        let atEnd = EmojiMomentumScroller.displacement(velocity: 2.30, afterMilliseconds: EmojiMomentumScroller.duration(velocity: 2.30))
        XCTAssertEqual(atEnd, EmojiMomentumScroller.totalDistance(velocity: 2.30), accuracy: 6, "Ends within a few points of the projection")
        XCTAssertEqual(EmojiMomentumScroller.displacement(velocity: -1.5, afterMilliseconds: 300), -EmojiMomentumScroller.displacement(velocity: 1.5, afterMilliseconds: 300), accuracy: 0.001)
        XCTAssertEqual(EmojiMomentumScroller.duration(velocity: 0.005), 0, "Too slow to glide")
    }

    /// The device bug: display links in the extension stop delivering frames, which left UIKit's deceleration
    /// unfinished (no momentum, and a strip that swallowed every tap as a "scroll catch"). The drag's end now hands
    /// the glide to our scroller, UIKit is never left decelerating, and the glide finishes with no display-link
    /// frames at all.
    func testFlickGlidesAndFinishesWhenDisplayLinksDeliverNoFrames() throws {
        let (view, window) = try makeEmojiView(defaults: freshDefaults())
        defer {
            window.isHidden = true
            EmojiMomentumScroller.linksStallForTesting = false
        }
        EmojiMomentumScroller.linksStallForTesting = true
        let cv = view.collectionView
        let momentum = view.stripMomentumForTesting
        // Run the glide's clock 8x faster than real time so the test takes a fraction of a second.
        let t0 = CACurrentMediaTime()
        momentum.now = { t0 + (CACurrentMediaTime() - t0) * 8 }
        cv.setContentOffset(CGPoint(x: 400, y: 0), animated: false)

        var target = cv.contentOffset
        let velocity = CGPoint(x: 2.0, y: 0)
        cv.delegate?.scrollViewWillEndDragging?(cv, withVelocity: velocity, targetContentOffset: &target)
        XCTAssertEqual(target.x, 400, "UIKit itself must stop where the finger lifts (it never decelerates the strip)")
        XCTAssertTrue(view.isGliding)
        XCTAssertFalse(cv.bounces, "No rubber band: its spring-back runs on the same stalling frame clock")

        let deadline = Date().addingTimeInterval(3)
        while view.isGliding && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertFalse(view.isGliding, "The glide must finish without display-link frames")
        XCTAssertGreaterThan(momentum.timerSteps, 10, "The timer drove the glide while the link was silent")
        XCTAssertEqual(Double(cv.contentOffset.x), 400 + EmojiMomentumScroller.totalDistance(velocity: 2.0), accuracy: 8,
                       "Momentum carried the strip as far as UIKit's projection")
        XCTAssertFalse(cv.isDecelerating)
        XCTAssertGreaterThan(view.selectedCategoryIndex, 0, "The category bar follows the glide")
    }

    /// A finger landing on a gliding strip stops it and selects nothing (as on iOS); the next tap inserts.
    func testTouchCatchesGlideThenNextTapInserts() throws {
        let (view, window) = try makeEmojiView(defaults: freshDefaults())
        defer { window.isHidden = true }
        var inserted: [String] = []
        view.onInsert = { inserted.append($0) }
        let cv = view.collectionView

        var target = cv.contentOffset
        cv.delegate?.scrollViewWillEndDragging?(cv, withVelocity: CGPoint(x: 2.5, y: 0), targetContentOffset: &target)
        XCTAssertTrue(view.isGliding)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let moving = cv.contentOffset.x
        XCTAssertGreaterThan(moving, 0, "It glides after the finger lifts")

        // Touch down mid-glide: the glide stops right there and that touch selects nothing.
        cv.simulateTouchDownForTesting()
        XCTAssertFalse(view.isGliding)
        let caughtAt = cv.contentOffset.x
        let indexPath = try XCTUnwrap(cv.indexPathsForVisibleItems.sorted().first)
        XCTAssertEqual(cv.delegate?.collectionView?(cv, shouldSelectItemAt: indexPath), false, "The catching touch only stops the scroll")
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertEqual(cv.contentOffset.x, caughtAt, "Nothing keeps moving it after the catch")

        // The next tap is an ordinary tap again.
        cv.simulateTouchDownForTesting()
        XCTAssertEqual(cv.delegate?.collectionView?(cv, shouldSelectItemAt: indexPath), true)
        XCTAssertEqual(cv.delegate?.collectionView?(cv, shouldHighlightItemAt: indexPath), true)
        cv.delegate?.collectionView?(cv, didSelectItemAt: indexPath)
        XCTAssertEqual(inserted.count, 1, "Taps keep inserting after a fling")
    }

    /// A category jump, a mode change or closing the panel ends a glide (nothing keeps moving the strip behind them).
    func testCategoryJumpAndClosingStopTheGlide() throws {
        let (view, window) = try makeEmojiView(defaults: freshDefaults())
        defer { window.isHidden = true }
        let cv = view.collectionView
        var target = cv.contentOffset
        cv.delegate?.scrollViewWillEndDragging?(cv, withVelocity: CGPoint(x: 3, y: 0), targetContentOffset: &target)
        XCTAssertTrue(view.isGliding)
        view.scrollToSection(5)
        XCTAssertFalse(view.isGliding)
        let jumped = cv.contentOffset.x
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertEqual(cv.contentOffset.x, jumped, "The jump is not undone by a leftover glide")
        XCTAssertEqual(view.selectedCategoryIndex, 5)

        cv.delegate?.scrollViewWillEndDragging?(cv, withVelocity: CGPoint(x: 3, y: 0), targetContentOffset: &target)
        XCTAssertTrue(view.isGliding)
        view.cancelInteractions()
        XCTAssertFalse(view.isGliding)

        cv.delegate?.scrollViewWillEndDragging?(cv, withVelocity: CGPoint(x: 3, y: 0), targetContentOffset: &target)
        view.removeFromSuperview()
        XCTAssertFalse(view.isGliding, "Leaving the window ends the glide")

        // A flick too slow to glide doesn't start one.
        window.addSubview(view)
        cv.delegate?.scrollViewWillEndDragging?(cv, withVelocity: CGPoint(x: 0.01, y: 0), targetContentOffset: &target)
        XCTAssertFalse(view.isGliding)
    }

    /// Flings through every category (three passes) and checks the process footprint stays bounded: the
    /// glyph cache is capped and CoreText's decoded-bitmap cache is dropped with our private font instance.
    func testScrollingAllCategoriesKeepsMemoryBounded() throws {
        let (view, window) = try makeEmojiView(defaults: freshDefaults())
        defer {
            window.isHidden = true
            view.purgeCaches()
        }
        let cv = view.collectionView
        let renderer = EmojiGlyphRenderer.shared
        renderer.purge()
        renderer.drainForTesting()
        let before = EmojiMemoryProbe.footprintBytes()
        let rendersBefore = renderer.renderCount
        var peak = before
        let maxX = cv.contentSize.width - cv.bounds.width
        XCTAssertGreaterThan(maxX, 10_000, "All categories form one long strip")

        func fling(to target: CGFloat) {
            var x = cv.contentOffset.x
            let step = cv.bounds.width * 0.75 * (target > x ? 1 : -1)
            while abs(target - x) > 0.5 {
                x = step > 0 ? min(target, x + step) : max(target, x + step)
                cv.setContentOffset(CGPoint(x: x, y: 0), animated: false)
                cv.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.008))
                peak = max(peak, EmojiMemoryProbe.footprintBytes())
            }
            renderer.drainForTesting()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }

        fling(to: maxX)
        let afterFirstPass = EmojiMemoryProbe.footprintBytes()
        XCTAssertEqual(view.selectedCategoryIndex, 8, "Category highlight follows the scroll to Flags")
        fling(to: 0)
        fling(to: maxX)
        let after = EmojiMemoryProbe.footprintBytes()
        let renders = renderer.renderCount - rendersBefore
        func mb(_ v: UInt64) -> String { String(format: "%.1f", Double(v) / 1_048_576) }
        let growthMB = Double(Int64(peak) - Int64(before)) / 1_048_576
        let laterMB = Double(Int64(after) - Int64(afterFirstPass)) / 1_048_576
        print("EMOJI-MEMORY before=\(mb(before))MB afterPass1=\(mb(afterFirstPass))MB afterPass3=\(mb(after))MB peak=\(mb(peak))MB peakGrowth=\(String(format: "%.1f", growthMB))MB laterPassesGrowth=\(String(format: "%.1f", laterMB))MB renders=\(renders) privateFont=\(renderer.usesPrivateFont)")
        XCTAssertTrue(renderer.usesPrivateFont, "Glyphs must be drawn with the recyclable private emoji font")
        XCTAssertGreaterThan(renders, 3000, "Every glyph was rendered on each pass (cache is capped, not unbounded)")
        XCTAssertLessThan(growthMB, 24, "Scrolling the whole strip must not grow memory unboundedly")
        XCTAssertLessThan(laterMB, 6, "Repeated passes must not keep growing")
    }
}

