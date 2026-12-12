import XCTest

/// The "Try it" lessons (Aere/Lessons.swift) and the keyboard event channel (Shared/KeyboardEvents.swift).
final class LessonCatalogTests: XCTestCase {
    private func observe(_ text: String, starter: String = "", events: [KeyboardEvent] = [], channelReady: Bool = true,
                         style: DictationCleanupStyle = .removeFillers) -> LessonObservation {
        LessonObservation(text: text, starterText: starter, events: events, channelReady: channelReady, cleanupStyle: style)
    }

    // MARK: Catalog

    func testLessonIDsAreUniqueAndEveryLessonIsComplete() {
        let ids = LessonCatalog.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "lesson ids are unique")
        for lesson in LessonCatalog.all {
            XCTAssertFalse(lesson.title.isEmpty, lesson.id)
            XCTAssertFalse(lesson.prompt.text.isEmpty, lesson.id)
            XCTAssertFalse(lesson.hint.isEmpty, lesson.id)
            XCTAssertFalse(lesson.steps.isEmpty, "\(lesson.id): Show Me has steps")
            XCTAssertLessThanOrEqual(lesson.steps.count, 4, "\(lesson.id): Show Me stays short")
            XCTAssertFalse(lesson.cheer.isEmpty, lesson.id)
            if lesson.scriptedTranscript != nil {
                XCTAssertTrue(lesson.requirements.contains(.dictation), "\(lesson.id): a scripted transcript means dictation")
            }
            // A lesson's own starting text never counts as done.
            XCTAssertFalse(lesson.succeeded(observe(lesson.starterText, starter: lesson.starterText)),
                           "\(lesson.id) succeeds before anything happened")
        }
    }

    func testEveryTierALessonIsWired() {
        XCTAssertFalse(LessonCatalog.showsPendingLessons, "unit tests run without --show-pending-lessons")
        // Voice, words, bar and keys have all landed: nothing waits any more.
        XCTAssertEqual(LessonCatalog.pending.map(\.id), [])
        let wired = LessonCatalog.tierA.filter { !$0.feature.isPending }
        XCTAssertEqual(Set(wired.map(\.feature.id)),
                       ["A1", "A2", "A3", "A4", "A5", "A6", "A7", "A8", "A9", "A10", "A11", "A12"])
        // A pending lesson (made up here) stays hidden.
        XCTAssertFalse(LessonFeature.pending("A99").isAvailable)
        for lesson in LessonCatalog.tierA {
            XCTAssertGreaterThan(lesson.release, 1, "\(lesson.id) is offered in What's New")
        }
        // Today's lessons always show; the wired ones show while their setting is on.
        let available = Set(LessonCatalog.available.map(\.id))
        XCTAssertTrue(Set(LessonCatalog.current.map(\.id)).isSubset(of: available))
        XCTAssertTrue(available.isDisjoint(with: LessonCatalog.pending.map(\.id)))
    }

    func testFirstRunIsTheHighlightsAndLeavesOutWhatIsNotSetUp() {
        let everything = LessonCatalog.all.filter { !$0.feature.isPending }
        let ready = LessonCatalog.firstRun(.ready, from: everything)
        XCTAssertFalse(ready.hidDictation)
        XCTAssertEqual(ready.lessons.map(\.id), ["dictate", "changeOfMind", "voiceCommands", "editByVoice", "fixIt",
                                                 "deleteSwipe", "swipe", "trackpad"],
                       "first run stays short: the rest live in Learn and What's New")
        XCTAssertLessThanOrEqual(LessonCatalog.firstRunOrder.count, 8)
        // A highlight whose feature is off (here: without voice commands) is simply left out.
        let withoutCommands = LessonCatalog.firstRun(.ready, from: everything.filter { $0.id != "voiceCommands" })
        XCTAssertFalse(withoutCommands.lessons.contains { $0.id == "voiceCommands" })
        XCTAssertFalse(withoutCommands.hidDictation, "an off feature isn't a setup problem")

        let noFullAccess = LessonEnvironment(keyboardHasFullAccess: false, dictationPermissionsGranted: true, cleanupEnabled: true)
        let limited = LessonCatalog.firstRun(noFullAccess, from: everything)
        XCTAssertTrue(limited.hidDictation)
        XCTAssertEqual(limited.lessons.map(\.id), ["deleteSwipe", "swipe", "trackpad"], "typing lessons still run")

        let noMic = LessonEnvironment(keyboardHasFullAccess: true, dictationPermissionsGranted: false, cleanupEnabled: true)
        XCTAssertEqual(noMic.unmet(LessonCatalog.dictate), .dictation)
        XCTAssertNil(noMic.unmet(LessonCatalog.fixIt), "✨ Fix needs Full Access, not the microphone")
        XCTAssertEqual(LessonCatalog.firstRun(noMic, from: everything).lessons.map(\.id),
                       ["fixIt", "deleteSwipe", "swipe", "trackpad"])
        let cleanupOff = LessonEnvironment(keyboardHasFullAccess: true, dictationPermissionsGranted: true, cleanupEnabled: false)
        XCTAssertEqual(cleanupOff.unmet(LessonCatalog.changeOfMind), .cleanup)
        XCTAssertNil(cleanupOff.unmet(LessonCatalog.dictate))
        XCTAssertNil(noFullAccess.unmet(LessonCatalog.swipe))
    }

    func testFullAccessLessons() {
        let noFullAccess = LessonEnvironment(keyboardHasFullAccess: false, dictationPermissionsGranted: true, cleanupEnabled: true)
        for lesson in [LessonCatalog.clipboardChip, LessonCatalog.fixIt, LessonCatalog.pasteLast] {
            XCTAssertEqual(noFullAccess.unmet(lesson), .fullAccess, lesson.id)
        }
        // My Words and learned fixes are dictation lessons: dictation (which needs Full Access) is what's missing.
        for lesson in [LessonCatalog.myWords, LessonCatalog.learnedFixes] {
            XCTAssertTrue(lesson.requirements.contains(.fullAccess), lesson.id)
            XCTAssertEqual(noFullAccess.unmet(lesson), .dictation, lesson.id)
        }
        for lesson in [LessonCatalog.deleteSwipe, LessonCatalog.oneHanded, LessonCatalog.shortcodes, LessonCatalog.editingPanel] {
            XCTAssertNil(noFullAccess.unmet(lesson), "\(lesson.id) works without Full Access")
        }
    }

    func testWiredWordsLessonsCheckTheirEvents() {
        func done(_ lesson: Lesson, _ events: [KeyboardEvent], text: String = "Text Siobhan I'm running late") -> Bool {
            lesson.succeeded(LessonObservation(text: text, starterText: "", events: events, channelReady: true))
        }
        XCTAssertTrue(done(LessonCatalog.myWords, [.dictationInserted, .vocabularyWordUsed]))
        XCTAssertFalse(done(LessonCatalog.myWords, [.dictationInserted]))
        XCTAssertTrue(done(LessonCatalog.learnedFixes, [.learnedFixApplied]))
        XCTAssertTrue(done(LessonCatalog.pasteLast, [.pastedLastDictation]))
        XCTAssertFalse(done(LessonCatalog.pasteLast, []), "typed, not pasted")
        XCTAssertTrue(done(LessonCatalog.fixIt, [.proofreadApplied], text: "I went to the store yesterday."))
        XCTAssertTrue(LessonCatalog.deleteSwipe.succeeded(LessonObservation(
            text: "This sentence has a", starterText: LessonCatalog.deleteSwipe.starterText,
            events: [.deleteSwipeUsed], channelReady: true)))
    }

    func testVoiceLessonsCheckTheirEvents() {
        func done(_ lesson: Lesson, _ text: String, _ events: [KeyboardEvent]) -> Bool {
            lesson.succeeded(LessonObservation(text: text, starterText: lesson.starterText, events: events, channelReady: true))
        }
        XCTAssertTrue(done(LessonCatalog.liveWords, "I'm on my way, see you in 10 minutes.", [.liveWordsShown, .dictationInserted]))
        XCTAssertFalse(done(LessonCatalog.liveWords, "I'm on my way", [.liveWordsShown]), "not before ✓")
        XCTAssertTrue(done(LessonCatalog.voiceCommands, "", [.dictationInserted, .voiceCommandRan]))
        XCTAssertFalse(done(LessonCatalog.voiceCommands, "Buy eggs and milk.", [.dictationInserted]))
        XCTAssertTrue(done(LessonCatalog.editByVoice, "See you on Sunday at the park.", [.dictationInserted, .voiceEditApplied]))
        XCTAssertFalse(done(LessonCatalog.editByVoice, "See you on Saturday at the park.", [.dictationInserted]))
        XCTAssertTrue(done(LessonCatalog.spokenFormatting, "Meet at 5:30.", [.dictationInserted]))
        XCTAssertTrue(done(LessonCatalog.openMic, "Running 5 minutes late.", [.openMicOn, .dictationInserted]))
        // Words in the field while speaking (live words) never count before the dictation lands.
        XCTAssertFalse(done(LessonCatalog.spokenSymbols, "Are you free tonight? 😂", [.liveWordsShown]))
        // Two-part scripts (voice's synthetic speech): "/" separates the two dictations.
        XCTAssertEqual(LessonCatalog.voiceCommands.scriptedTranscript?.components(separatedBy: "/").count, 2)
        XCTAssertEqual(LessonCatalog.editByVoice.scriptedTranscript?.components(separatedBy: "/").count, 2)
    }

    func testWhatsNewOffersLessonsNewerThanTheSeenRelease() {
        let highlights = LessonCatalog.firstRunOrder.filter { id in LessonCatalog.available.contains { $0.id == id } }
        XCTAssertEqual(LessonCatalog.newLessons(seenRelease: 0).map(\.id), highlights,
                       "updating from before lessons existed offers the highlights, not every lesson")
        let tierAHighlights = highlights.filter { id in LessonCatalog.available.contains { $0.id == id && $0.release > 1 } }
        XCTAssertEqual(LessonCatalog.newLessons(seenRelease: 1).map(\.id), tierAHighlights,
                       "after the first lessons: the Tier A highlights")
        XCTAssertLessThanOrEqual(LessonCatalog.newLessons(seenRelease: 0).count, LessonCatalog.whatsNewLimit)
        XCTAssertTrue(LessonCatalog.newLessons(seenRelease: LessonCatalog.latestRelease).isEmpty)
    }

    // MARK: Hex parity (release 3)

    private let hexParityIDs = ["languages", "fieldWords", "emojiMeaning", "neverLoseDictation", "dictateAnywhere",
                                "keyColors", "keyFlicks"]

    func testHexParityLessonsAreReleaseThreeAtTheEnd() {
        XCTAssertEqual(LessonCatalog.hexParity.map(\.id), hexParityIDs)
        XCTAssertEqual(LessonCatalog.all.suffix(hexParityIDs.count).map(\.id), hexParityIDs, "appended to all")
        for lesson in LessonCatalog.hexParity {
            XCTAssertEqual(lesson.release, 3, lesson.id)
            XCTAssertFalse(lesson.feature.isPending, lesson.id)
            XCTAssertNotNil(LessonCatalog.lesson(lesson.id))
        }
        XCTAssertLessThanOrEqual(LessonCatalog.hexParity.count, LessonCatalog.whatsNewLimit, "What's New can offer them all")
        XCTAssertTrue(Set(LessonCatalog.firstRunOrder).isDisjoint(with: hexParityIDs),
                      "no first-run highlight: one would cut What's New down to it")
        XCTAssertEqual(LessonCatalog.latestRelease, 3)
        for id in ["fieldWords", "neverLoseDictation", "dictateAnywhere"] {
            XCTAssertTrue(LessonCatalog.lesson(id)!.requirements.contains(.dictation), id)
        }
        for lesson in [LessonCatalog.languages, LessonCatalog.emojiMeaning, LessonCatalog.keyColors, LessonCatalog.keyFlicks] {
            XCTAssertTrue(lesson.requirements.isEmpty, "\(lesson.id) is a typing lesson")
        }
    }

    func testWhatsNewAfterReleaseTwoOffersTheHexParityLessons() {
        let available = LessonCatalog.hexParity.filter(\.feature.isAvailable).map(\.id)
        XCTAssertEqual(LessonCatalog.newLessons(seenRelease: 2).map(\.id), available)
        XCTAssertTrue(available.contains("languages") && available.contains("neverLoseDictation"))
        XCTAssertTrue(LessonCatalog.newLessons(seenRelease: 3).isEmpty)
        XCTAssertFalse(LessonCatalog.newLessons(seenRelease: 1).contains { $0.release == 3 },
                       "after release 1: release 2's highlights, as before")
    }

    func testHexParityLessonsShowWhileTheirSettingIsOn() {
        let fieldWords = AppGroupConfig.fieldWordsInDictationEnabled
        let meaning = AppGroupConfig.emojiMeaningEnabled
        let suggestions = AppGroupConfig.emojiSuggestionsEnabled
        let flicks = AppGroupConfig.keyFlickPreference
        defer {
            AppGroupConfig.fieldWordsInDictationEnabled = fieldWords
            AppGroupConfig.emojiMeaningEnabled = meaning
            AppGroupConfig.emojiSuggestionsEnabled = suggestions
            AppGroupConfig.keyFlickPreference = flicks
        }
        AppGroupConfig.fieldWordsInDictationEnabled = false
        XCTAssertFalse(LessonCatalog.fieldWords.feature.isAvailable)
        AppGroupConfig.fieldWordsInDictationEnabled = true
        XCTAssertTrue(LessonCatalog.fieldWords.feature.isAvailable)

        AppGroupConfig.emojiSuggestionsEnabled = true
        AppGroupConfig.emojiMeaningEnabled = false
        XCTAssertFalse(LessonCatalog.emojiMeaning.feature.isAvailable)
        AppGroupConfig.emojiMeaningEnabled = true
        XCTAssertTrue(LessonCatalog.emojiMeaning.feature.isAvailable)
        AppGroupConfig.emojiSuggestionsEnabled = false
        XCTAssertFalse(LessonCatalog.emojiMeaning.feature.isAvailable, "meaning needs Emoji Suggestions")

        // Flicks: only where they're on for this screen (the unfolded Duo by default, off on iPhone and closed).
        let wide = DeviceModel.isUnfolded
        AppGroupConfig.keyFlickPreference = KeyFlickPreference()
        XCTAssertEqual(LessonCatalog.keyFlicks.feature.isAvailable, wide, "the defaults")
        AppGroupConfig.keyFlickPreference = KeyFlickPreference(unfolded: !wide, phone: wide)
        XCTAssertFalse(LessonCatalog.keyFlicks.feature.isAvailable, "off for this screen")
        AppGroupConfig.keyFlickPreference = KeyFlickPreference(unfolded: wide, phone: !wide)
        XCTAssertTrue(LessonCatalog.keyFlicks.feature.isAvailable, "on for this screen")
    }

    func testLanguagesLessonNeedsTwoLanguagesAndBothKept() {
        let lesson = LessonCatalog.languages
        func done(_ text: String, languages: Int) -> Bool {
            var o = observe(text)
            o.typingLanguageCount = languages
            return lesson.succeeded(o)
        }
        XCTAssertTrue(done("I need to comprar pan", languages: 2))
        XCTAssertTrue(done("I need to comprar pan mañana", languages: 3))
        XCTAssertFalse(done("I need to comprar pan", languages: 1), "English alone: add a language first")
        XCTAssertFalse(done("I need to compare pan", languages: 2), "corrected into English")
    }

    func testFieldWordsLessonNeedsTheFieldsSpellingInTheDictation() {
        let lesson = LessonCatalog.fieldWords
        let starter = lesson.starterText
        XCTAssertEqual(starter, "We deploy on Vercel.")
        XCTAssertTrue(lesson.succeeded(observe(starter + " Is Vercel down again?", starter: starter, events: [.dictationInserted])))
        XCTAssertFalse(lesson.succeeded(observe(starter + " Is Versal down again?", starter: starter, events: [.dictationInserted])),
                       "spelled another way")
        XCTAssertFalse(lesson.succeeded(observe(starter + " Is Vercel down again?", starter: starter)), "typed, not dictated")
        XCTAssertFalse(lesson.succeeded(observe(starter + " is vercel down", starter: starter, events: [.dictationInserted])),
                       "the field's spelling, capital and all")
        XCTAssertTrue(lesson.succeeded(observe(starter + " Is Vercel down again?", starter: starter, channelReady: false)),
                      "no event channel")
    }

    func testEmojiMeaningLessonNeedsTheEmoji() {
        let lesson = LessonCatalog.emojiMeaning
        XCTAssertTrue(lesson.succeeded(observe("Let's 🎊")))
        XCTAssertTrue(lesson.succeeded(observe("🥳")))
        XCTAssertFalse(lesson.succeeded(observe("celebrate")))
        XCTAssertFalse(lesson.succeeded(observe("Let's celebrate 🔥")), "another emoji")
    }

    func testNeverLoseADictationNeedsUndoOrPasteThenTheText() {
        let lesson = LessonCatalog.neverLoseDictation
        XCTAssertTrue(lesson.succeeded(observe("A long thought", events: [.cancelledDictationRestored, .dictationInserted])))
        XCTAssertTrue(lesson.succeeded(observe("A long thought", events: [.heldDictationPasted, .dictationInserted])),
                      "the Paste chip after a stopped dictation counts too")
        XCTAssertFalse(lesson.succeeded(observe("A long thought", events: [.dictationInserted])), "dictated, nothing undone")
        XCTAssertFalse(lesson.succeeded(observe("", events: [.cancelledDictationRestored])), "Undo, but nothing went in yet")
        XCTAssertFalse(lesson.succeeded(observe("Earlier", events: [.dictationInserted, .cancelledDictationRestored])),
                       "an earlier dictation doesn't count for the Undo")
        XCTAssertFalse(lesson.succeeded(observe("Pasted", events: [.appDictationPasted, .dictationInserted])),
                       "Dictate Anywhere's paste is its own lesson")
    }

    func testDictateAnywhereNeedsTheAppsDictationPasted() {
        let lesson = LessonCatalog.dictateAnywhere
        XCTAssertTrue(lesson.succeeded(observe("Remind me to call Sam.", events: [.appDictationPasted, .dictationInserted])))
        XCTAssertFalse(lesson.succeeded(observe("Remind me to call Sam.", events: [.heldDictationPasted, .dictationInserted])),
                       "the keyboard's own stopped dictation")
        XCTAssertFalse(lesson.succeeded(observe("Remind me to call Sam.", events: [.dictationInserted])))
        XCTAssertFalse(lesson.succeeded(observe("Remind me to call Sam.", channelReady: false)), "typed")
    }

    func testKeyColorsLessonNeedsAColorPickedOnTheCard() {
        let lesson = LessonCatalog.keyColors
        XCTAssertEqual(lesson.setup, .keyColorPicker)
        func done(_ theme: KeyColorTheme, picked: Bool) -> Bool {
            var o = observe("", events: picked ? [.keyColorsPicked] : [])
            o.keyColorTheme = theme
            return lesson.succeeded(o)
        }
        XCTAssertTrue(done(.ink, picked: true))
        XCTAssertFalse(done(.standard, picked: true), "the iPhone look is no colour")
        XCTAssertFalse(done(.red, picked: false), "picked before the lesson: pick one here")
        XCTAssertFalse(KeyboardEvent.known.contains(.keyColorsPicked), "the app's own: the keyboard never posts it")
    }

    func testKeyFlicksLessonNeedsAFlick() {
        let lesson = LessonCatalog.keyFlicks
        XCTAssertEqual(lesson.demo, .flick(letter: "e", character: "3"))
        XCTAssertTrue(lesson.succeeded(observe("3", events: [.keyFlickTyped])))
        XCTAssertFalse(lesson.succeeded(observe("3")), "typed from the 123 page")
        XCTAssertFalse(lesson.succeeded(observe("e", events: [.swipeTyped])))
        XCTAssertTrue(lesson.succeeded(observe("3@", channelReady: false)), "no event channel")
    }

    func testProgressIsStoredAndSeenOnlyGoesUp() {
        let defaults = UserDefaults(suiteName: "LessonCatalogTests.progress")!
        defaults.removePersistentDomain(forName: "LessonCatalogTests.progress")
        XCTAssertEqual(LessonProgress.seenRelease(defaults), 0)
        LessonProgress.markSeen(release: 2, defaults)
        LessonProgress.markSeen(release: 1, defaults)
        XCTAssertEqual(LessonProgress.seenRelease(defaults), 2)
        LessonProgress.markCompleted("swipe", defaults)
        LessonProgress.markCompleted("swipe", defaults)
        XCTAssertEqual(LessonProgress.completed(defaults), ["swipe"])
        LessonProgress.reset(defaults)
        XCTAssertTrue(LessonProgress.completed(defaults).isEmpty)
    }

    // MARK: Text helpers

    func testWordsAndPhrases() {
        XCTAssertEqual(LessonText.words("I’ll call Sam, at 6:30!"), ["i'll", "call", "sam", "at", "6", "30"])
        let o = observe("Remind me to call Sam at noon.")
        XCTAssertTrue(o.contains(phrase: "Call Sam"))
        XCTAssertFalse(o.contains(phrase: "call mum"))
        XCTAssertTrue(observe("Buy oat milk\nCall Sam", starter: "Buy milk\nCall Sam").editedInside)
        XCTAssertFalse(observe("Buy milk\nCall Sam hi", starter: "Buy milk\nCall Sam").editedInside, "typed at the end")
    }

    // MARK: Success checks

    func testDictateNeedsADictationWhenEventsWork() {
        let lesson = LessonCatalog.dictate
        XCTAssertTrue(lesson.succeeded(observe("Remind me to call Sam at noon.", events: [.dictationInserted])))
        XCTAssertFalse(lesson.succeeded(observe("Remind me to call Sam at noon.")), "typed, not dictated")
        XCTAssertTrue(lesson.succeeded(observe("remind me to call sam at noon", channelReady: false)),
                      "no event channel: the sentence itself counts")
    }

    func testChangeOfMindKeepsOnlyTheNewValueFromEitherEngine() {
        let lesson = LessonCatalog.changeOfMind
        // Parakeet writes digits without commas; Apple writes words with commas. The rule pass resolves both.
        for raw in ["Let's meet at 5 actually 6", "Let's meet at five, actually six.", "let's meet at 5, actually, 6"] {
            let cleaned = FillerWordCleaner.clean(DictationTextFormatter.applySpokenCommands(raw))
            XCTAssertTrue(lesson.succeeded(observe(cleaned, events: [.dictationInserted])), "\(raw) → \(cleaned)")
        }
        XCTAssertFalse(lesson.succeeded(observe("Let's meet at 5, actually 6", events: [.dictationInserted])),
                       "cleanup didn't resolve it")
    }

    func testSpokenSymbolsFromEitherEngine() {
        let lesson = LessonCatalog.spokenSymbols
        for raw in ["Are you free tonight question mark laughing emoji", "Are you free tonight? Laughing emoji."] {
            let formatted = DictationTextFormatter.applySpokenCommands(raw)
            XCTAssertTrue(lesson.succeeded(observe(formatted, events: [.dictationInserted])), "\(raw) → \(formatted)")
        }
        XCTAssertFalse(lesson.succeeded(observe("Are you free tonight question mark laughing emoji")))
    }

    func testUndoCleanupNeedsTheUndo() {
        let lesson = LessonCatalog.undoCleanup
        XCTAssertFalse(lesson.succeeded(observe("So I think we're good.", events: [.dictationInserted])))
        XCTAssertTrue(lesson.succeeded(observe("Um so I think uh we're good", events: [.dictationInserted, .cleanupUndone])))
    }

    func testCasualStyleChecksTheCasualLook() {
        let lesson = LessonCatalog.cleanupStyle
        let raw = DictationTextFormatter.applySpokenCommands(lesson.scriptedTranscript ?? "")
        let casual = DictationCleaner(style: .casual).fallback(for: raw)
        XCTAssertTrue(lesson.succeeded(observe(casual, events: [.dictationInserted], style: .casual)), casual)
        XCTAssertFalse(lesson.succeeded(observe("Hey, are you coming tonight? I'll bring snacks.", events: [.dictationInserted],
                                                style: .casual)), "not casual yet")
        XCTAssertTrue(lesson.succeeded(observe("Hey, are you coming tonight? I'll bring snacks.", events: [.dictationInserted],
                                               style: .professional)), "another style: any dictation counts")
    }

    func testTrackpadNeedsAVerticalMoveAndAnEditInside() {
        let lesson = LessonCatalog.trackpad
        let starter = lesson.starterText
        let edited = "Buy oat milk\nCall Sam\nBook flights"
        XCTAssertTrue(lesson.succeeded(observe(edited, starter: starter, events: [.trackpadMovedVertically])))
        XCTAssertFalse(lesson.succeeded(observe(edited, starter: starter, events: [.trackpadMoved])), "sideways only")
        XCTAssertFalse(lesson.succeeded(observe(starter + " hi", starter: starter, events: [.trackpadMovedVertically])),
                       "typed at the end")
        XCTAssertTrue(lesson.succeeded(observe(edited, starter: starter, channelReady: false)), "no event channel")
    }

    func testSwipeNeedsASwipedWord() {
        let lesson = LessonCatalog.swipe
        XCTAssertTrue(lesson.succeeded(observe("hello", events: [.swipeTyped])))
        XCTAssertTrue(lesson.succeeded(observe("jello", events: [.swipeTyped])), "any swiped word counts")
        XCTAssertFalse(lesson.succeeded(observe("hello")), "tapped, not swiped")
    }

    func testLaunchOptionsForLessons() {
        let options = LaunchOptions(arguments: ["--open-lesson", "swipe", "--lesson-scripted-dictation", "--show-pending-lessons",
                                                "--reset-lessons", "--lesson-no-dictation"], environment: [:])
        XCTAssertEqual(options.openLesson, "swipe")
        XCTAssertTrue(options.lessonScriptedDictation)
        XCTAssertTrue(options.showPendingLessons)
        XCTAssertTrue(options.resetLessons)
        XCTAssertTrue(options.lessonNoDictation)
        XCTAssertTrue(options.noModelDownload, "lesson test runs never download the model")
        XCTAssertEqual(LaunchOptions(arguments: ["--onboarding-step", "6"], environment: [:]).onboardingStep, 6)
        XCTAssertEqual(LaunchOptions(arguments: ["--reset-lessons", "--lessons-seen-release", "2"], environment: [:])
            .lessonsSeenRelease, 2)
        XCTAssertNil(options.lessonsSeenRelease)
    }
}

// MARK: - The session

@MainActor
final class LessonSessionTests: XCTestCase {
    private func session(_ lessons: [Lesson], environment: LessonEnvironment = .ready) -> LessonSession {
        let session = LessonSession(lessons: lessons, environment: environment, persistsProgress: false)
        session.cleanupStyleProvider = { .removeFillers }
        return session
    }

    func testSuccessCelebratesThenMovesOn() async throws {
        let s = session([LessonCatalog.swipe, LessonCatalog.trackpad])
        s.receive(.channelReady)
        XCTAssertTrue(s.channelReady)
        s.text = "hello"
        XCTAssertEqual(s.phase, .trying, "typed hello: no swipe yet")
        s.receive(.swipeTyped)
        XCTAssertEqual(s.phase, .celebrating)
        XCTAssertEqual(s.primaryTitle, "Next")
        XCTAssertEqual(s.succeededIDs, ["swipe"])
        try await Task.sleep(nanoseconds: UInt64((LessonSession.celebrationDuration + 0.3) * 1_000_000_000))
        XCTAssertEqual(s.current?.id, "trackpad", "the next lesson comes by itself")
        XCTAssertEqual(s.phase, .trying)
        XCTAssertEqual(s.text, LessonCatalog.trackpad.starterText, "the field starts over with the lesson's text")
        XCTAssertTrue(s.events.isEmpty, "events are per lesson")
    }

    func testSkipAndFinish() {
        var finished = 0
        let s = session([LessonCatalog.swipe, LessonCatalog.trackpad])
        s.onFinish = { finished += 1 }
        XCTAssertEqual(s.primaryTitle, "Skip")
        s.primaryAction()
        XCTAssertEqual(s.current?.id, "trackpad")
        XCTAssertTrue(s.isLast)
        s.primaryAction()
        XCTAssertEqual(finished, 1, "skipping the last lesson finishes")
        XCTAssertTrue(s.succeededIDs.isEmpty)
    }

    func testLastLessonWaitsForDone() async throws {
        var finished = 0
        let s = session([LessonCatalog.swipe])
        s.onFinish = { finished += 1 }
        s.receive(.channelReady)
        s.text = "hi"
        s.receive(.swipeTyped)
        try await Task.sleep(nanoseconds: UInt64((LessonSession.celebrationDuration + 0.3) * 1_000_000_000))
        XCTAssertEqual(s.phase, .done)
        XCTAssertEqual(s.primaryTitle, "Done")
        XCTAssertEqual(finished, 0, "Done waits for a tap")
        s.primaryAction()
        XCTAssertEqual(finished, 1)
    }

    func testKeyColorsCardPickCompletesTheLesson() {
        let s = session([LessonCatalog.keyColors, LessonCatalog.keyFlicks])
        var theme = KeyColorTheme.standard
        s.keyColorThemeProvider = { theme }
        s.receive(.channelReady)
        s.receive(.keyColorsPicked)
        XCTAssertEqual(s.phase, .trying, "the iPhone look picked: not yet")
        theme = .blue
        s.receive(.keyColorsPicked)
        XCTAssertEqual(s.phase, .celebrating)
    }

    func testLanguagesLessonReadsTheLanguagesWhenTyping() {
        let s = session([LessonCatalog.languages])
        var count = 1
        s.typingLanguageCountProvider = { count }
        s.receive(.channelReady)
        s.text = "I need to comprar pan"
        XCTAssertEqual(s.phase, .trying, "English alone")
        count = 2
        s.text = "I need to comprar pan "
        XCTAssertEqual(s.phase, .celebrating)
    }

    func testUnmetRequirementNeverSucceeds() {
        let noDictation = LessonEnvironment(keyboardHasFullAccess: false, dictationPermissionsGranted: false, cleanupEnabled: true)
        let s = session([LessonCatalog.spokenSymbols], environment: noDictation)
        XCTAssertEqual(s.unmetRequirement, .dictation)
        s.text = "Free? 😂"
        XCTAssertEqual(s.phase, .trying, "the card explains what's missing instead")
        s.environment = .ready
        XCTAssertNil(s.unmetRequirement)
        s.text = "Free tonight? 😂"
        XCTAssertEqual(s.phase, .celebrating)
    }
}

// MARK: - The keyboard side: events from the real dictation, trackpad and swipe paths

@MainActor
final class LessonKeyboardEventTests: XCTestCase {
    /// The rule-based cleanup the keyboard falls back to (no model in the simulator), as a post-processor.
    private final class RulesOnly: DictationPostProcessor {
        let style: DictationCleanupStyle
        init(_ style: DictationCleanupStyle) { self.style = style }
        func process(_ transcript: String) async throws -> String { throw DictationCleanerError.unavailable }
        func fallback(for transcript: String) -> String { DictationCleaner(style: style).fallback(for: transcript) }
    }

    func testEventNamesRoundTripAndRecordsAreCapped() {
        for event in KeyboardEvent.known {
            XCTAssertEqual(KeyboardEvent(darwinName: event.darwinName), event)
        }
        XCTAssertEqual(Set(KeyboardEvent.known).count, KeyboardEvent.known.count)
        XCTAssertNil(KeyboardEvent(darwinName: "com.example.other"))

        let defaults = UserDefaults(suiteName: "LessonKeyboardEventTests.records")!
        defaults.removePersistentDomain(forName: "LessonKeyboardEventTests.records")
        for i in 0..<(KeyboardEventChannel.recordLimit + 5) {
            KeyboardEventChannel.appendRecord(KeyboardEventRecord(event: .voiceCommandRan, detail: "c\(i)", at: Double(i)),
                                              defaults: defaults)
        }
        let records = KeyboardEventChannel.records(defaults: defaults)
        XCTAssertEqual(records.count, KeyboardEventChannel.recordLimit)
        XCTAssertEqual(records.last?.detail, "c\(KeyboardEventChannel.recordLimit + 4)")
        XCTAssertEqual(KeyboardEventChannel.records(since: Date(timeIntervalSince1970: 20), defaults: defaults).count, 5)
    }

    func testTheKeyboardPostsNothingUnlessALessonListens() {
        XCTAssertFalse(KeyboardEventChannel.isListening, "nothing listens by default")
        KeyboardEventChannel.noteTrackpadStep(vertical: true)
        KeyboardEventChannel.endTrackpadGesture() // no crash, nothing posted
    }

    /// Each dictation lesson's scripted sentence, run through the keyboard's real final-text path (spoken symbols,
    /// rule-based cleanup, Undo Cleanup), passes its own check: what the lesson UI tests and Apple's speech fallback
    /// both rely on.
    /// The field words lesson's script, dictated after the lesson's starter text: the field's "Vercel" spells the
    /// dictated "vercel" (`FieldVocabulary`), and the lesson notices.
    func testFieldWordsLessonPassesThroughTheRealPipeline() async throws {
        let lesson = LessonCatalog.fieldWords
        let enabled = AppGroupConfig.fieldWordsInDictationEnabled
        AppGroupConfig.fieldWordsInDictationEnabled = true
        defer {
            AppGroupConfig.fieldWordsInDictationEnabled = enabled
            DictationVocabulary.fieldWords = []
        }
        var text = lesson.starterText
        let vm = KeyboardViewModel()
        vm.insertTextHandler = { text.append($0) }
        vm.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
        vm.documentContextBeforeInputProvider = { text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { !text.isEmpty }
        vm.postProcessorProvider = { RulesOnly(.removeFillers) }
        vm.hasFullAccess = true
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        vm.fieldWordsWillStartDictation()
        XCTAssertTrue(DictationVocabulary.fieldWords.contains("Vercel"), "\(DictationVocabulary.fieldWords)")
        vm.finishDictation(with: try XCTUnwrap(lesson.scriptedTranscript))
        let deadline = Date().addingTimeInterval(3)
        while vm.state != .idle && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(vm.state, .idle)
        let observation = LessonObservation(text: text, starterText: lesson.starterText, events: [.dictationInserted],
                                            channelReady: true)
        XCTAssertTrue(lesson.succeeded(observation), text)
    }

    func testEveryScriptedDictationLessonPassesThroughTheRealPipeline() async throws {
        for lesson in LessonCatalog.current where lesson.scriptedTranscript != nil {
            var text = lesson.starterText
            let vm = KeyboardViewModel()
            vm.insertTextHandler = { text.append($0) }
            vm.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
            vm.documentContextBeforeInputProvider = { text }
            vm.documentContextAfterInputProvider = { "" }
            vm.hasTextProvider = { !text.isEmpty }
            let style: DictationCleanupStyle = lesson.setup == .cleanupStylePicker ? .casual : .removeFillers
            vm.postProcessorProvider = { RulesOnly(style) }
            vm.hasFullAccess = true
            vm.finishDictation(with: lesson.scriptedTranscript!)
            let deadline = Date().addingTimeInterval(3)
            while vm.state != .idle && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertEqual(vm.state, .idle, lesson.id)
            var events: [KeyboardEvent] = [.dictationInserted]
            if lesson.id == LessonCatalog.undoCleanup.id {
                XCTAssertNotNil(vm.cleanupUndo, "the bar offers Undo Cleanup")
                vm.undoCleanup()
                events.append(.cleanupUndone)
            }
            let observation = LessonObservation(text: text, starterText: lesson.starterText, events: events,
                                                channelReady: true, cleanupStyle: style)
            XCTAssertTrue(lesson.succeeded(observation), "\(lesson.id): \(lesson.scriptedTranscript!) → \(text)")
        }
    }
}
