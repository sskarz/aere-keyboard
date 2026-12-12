import XCTest

/// Spoken punctuation and emoji ("question mark", "new line", "laughing emoji"): the deterministic pass every engine's
/// final text goes through (`SpokenSymbols`), and the cleanup keeping what it put in.
final class SpokenSymbolsTests: XCTestCase {
    private func spoken(_ text: String) -> String { DictationTextFormatter.applySpokenCommands(text) }

    override func tearDown() {
        DictationSpokenMarks.last = []
        super.tearDown()
    }

    // MARK: Punctuation

    func testEverySpokenPunctuationMark() {
        let cases: [(String, String)] = [
            ("see you period", "see you."),
            ("see you full stop", "see you."),
            ("hello comma world", "hello, world"),
            ("is it ready question mark", "is it ready?"),
            ("wow exclamation point", "wow!"),
            ("wow exclamation mark", "wow!"),
            ("three things colon eggs", "three things: eggs"),
            ("first semicolon second", "first; second"),
            ("first semi colon second", "first; second"),
            ("milk dash and bread", "milk – and bread"),
            ("wait em dash what", "wait—what"),
            ("well hyphen known", "well-known"),
            ("and then ellipsis", "and then…"),
            ("and then dot dot dot", "and then…"),
            ("he said open quote hello close quote and left", "he said \"hello\" and left"),
            ("he said quote I'm fine unquote and left", "he said \"I'm fine\" and left"),
            ("he said open quote hi end quote", "he said \"hi\""),
            ("maybe open paren or not close paren", "maybe (or not)"),
            ("maybe open parenthesis or not close parenthesis", "maybe (or not)"),
            ("see open bracket one close bracket", "see [one]"),
            ("Sam apostrophe s car", "Sam's car"),
            ("sam at sign example dot com", "sam@example.com"),
            ("hashtag blessed", "#blessed"),
            ("hash sign one", "#one"),
            ("rock ampersand roll", "rock & roll"),
            ("50 percent sign off", "50% off"),
            ("dollar sign 50", "$50"),
            ("dear Sam new line thanks", "dear Sam\nThanks"),
            ("dear Sam new paragraph thanks", "dear Sam\n\nThanks"),
            ("milk next line eggs", "milk\nEggs"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(spoken(input), expected, input)
        }
    }

    func testSpacingAndCapitals() {
        XCTAssertEqual(spoken("ok period see you then"), "ok. See you then", "a capital after a spoken sentence end")
        XCTAssertEqual(spoken("really question mark yes"), "really? Yes")
        XCTAssertEqual(spoken("wow exclamation point that's great"), "wow! That's great")
        XCTAssertEqual(spoken("eggs comma milk comma bread"), "eggs, milk, bread", "no capital after a comma")
        XCTAssertEqual(spoken("hello   comma   world"), "hello, world", "no space before, one after")
        XCTAssertEqual(spoken("what question mark exclamation point"), "what?!")
        XCTAssertEqual(spoken("New line, hello"), "\nHello")
        XCTAssertEqual(spoken("see you new line"), "see you\n")
        XCTAssertEqual(spoken("Meet at 3:30, OK?"), "Meet at 3:30, OK?", "text without commands is untouched")
    }

    // MARK: Emoji

    func testCommonSpokenEmojiNames() {
        let cases: [(String, String)] = [
            ("laughing emoji", "😂"),
            ("crying emoji", "😭"),
            ("heart emoji", "❤️"),
            ("thumbs up emoji", "👍"),
            ("skull emoji", "💀"),
            ("smiley face", "🙂"),
            ("smiley face emoji", "🙂"),
            ("fire emoji", "🔥"),
            ("party emoji", "🎉"),
            ("100 emoji", "💯"),
            ("one hundred emoji", "💯"),
            ("winky face", "😉"),
            ("pizza emoji", "🍕"),
            ("hearts emoji", "❤️"),
            // Names from Apple's own list.
            ("laugh out loud emoji", "😂"),
            ("heart eyes emoji", "😍"),
            ("fingers crossed emoji", "🤞"),
            ("purple heart emoji", "💜"),
            ("car emoji", "🚗"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(spoken(input), expected, input)
        }
    }

    func testEmojiNamesFromTheCatalog() throws {
        guard EmojiCatalog.shared() != nil else { throw XCTSkip("emoji catalog not bundled") }
        XCTAssertEqual(spoken("avocado emoji"), "🥑")
        XCTAssertEqual(spoken("face with tears of joy emoji"), "😂")
        XCTAssertEqual(spoken("thumbs down emoji"), "👎")
        XCTAssertEqual(spoken("grinning emoji"), "😀", "the catalog's name with \"face\" added")
    }

    func testEmojiInASentence() {
        XCTAssertEqual(spoken("that was hilarious laughing emoji see you later"), "that was hilarious 😂 see you later")
        XCTAssertEqual(spoken("That was hilarious crying emoji thumbs up emoji fire emoji."), "That was hilarious 😭 👍 🔥",
                       "an engine's final period after an emoji goes")
        XCTAssertEqual(spoken("Happy birthday party emoji skull emoji 100 emoji laughing emoji"), "Happy birthday 🎉 💀 💯 😂")
        XCTAssertEqual(spoken("send me the heart emoji"), "send me the ❤️")
        XCTAssertEqual(spoken("thanks for the gift full stop smiley face"), "thanks for the gift. 🙂")
    }

    func testEmojiOnlyWithTheWordEmoji() {
        XCTAssertEqual(spoken("I was laughing so hard"), "I was laughing so hard")
        XCTAssertEqual(spoken("the fire was out"), "the fire was out")
        XCTAssertEqual(spoken("I love emoji"), "I love emoji")
        XCTAssertEqual(spoken("that's the perfect emoji for it"), "that's the perfect emoji for it")
        XCTAssertEqual(spoken("which emoji should I use"), "which emoji should I use")
        XCTAssertEqual(spoken("I drew a smiley face on it"), "I drew a smiley face on it", "a smiley face as a thing")
    }

    // MARK: Words that only sound like commands

    func testPunctuationWordsInsideANounPhraseStayWords() {
        let unchanged = [
            "the period of time",
            "It took a long period of time to build",
            "a comma-separated list",
            "a comma separated list",
            "I had a question mark on it",
            "put a period at the end",
            "her period started today",
            "the Oxford comma is great",
            "a trial period",
            "I need to dash home",
            "the new line of products",
            "I'll get a quote tomorrow",
            "hashtag is trending",
            "a dollar sign",
            "my colon",
            "The commander was in a coma",
            "periodic newline colonial",
            "Good question, Mark.",
            "Great! Point taken.",
        ]
        for text in unchanged {
            XCTAssertEqual(spoken(text), text, text)
        }
    }

    func testCommandsAtAPauseOrTheEndStillConvert() {
        XCTAssertEqual(spoken("tell her period"), "tell her.")
        XCTAssertEqual(spoken("it ends here period"), "it ends here.")
        XCTAssertEqual(spoken("I had a question, comma, about it"), "I had a question, about it")
    }

    // MARK: What the engines already wrote

    func testMarksTheEngineAlreadyWroteAreNotDoubled() {
        XCTAssertEqual(spoken("Is it raining? Question mark."), "Is it raining?")
        XCTAssertEqual(spoken("Hello, comma, world."), "Hello, world.")
        XCTAssertEqual(spoken("Thanks. Period."), "Thanks.")
        XCTAssertEqual(spoken("Really, question mark."), "Really?")
        XCTAssertEqual(spoken("Are you coming tonight? I am laughing emoji."), "Are you coming tonight? I am 😂")
        // SpeechTranscriber wrote "!" for "exclamation" and left "Point", and "%" for "percent" and left "sign".
        XCTAssertEqual(spoken("Hello, how are you? New line, see you soon! Point heart emoji."),
                       "Hello, how are you?\nSee you soon! ❤️")
        XCTAssertEqual(spoken("save 50% sign today"), "save 50% today")
        XCTAssertEqual(spoken("He said 😂"), "He said 😂")
    }

    /// What Parakeet and SpeechTranscriber really wrote for `say` clips of these phrases (docs/research/spoken-symbols.md).
    func testRealEngineTranscripts() {
        let cases: [(String, String)] = [
            // Parakeet: every command as words.
            ("Are you coming tonight question mark I am laughing emoji.", "Are you coming tonight? I am 😂"),
            ("That is great exclamation mark I will be there at 6 period", "That is great! I will be there at 6."),
            ("Dear Sam New Paragraph Thanks for the gift full stop smiley face", "Dear Sam\n\nThanks for the gift. 🙂"),
            ("3 things colon egg semi colon milk dash and bread dot dot dot", "3 things: egg; milk – and bread…"),
            ("He said open quote hello close quote and left", "He said \"hello\" and left"),
            ("I had a question mark on it and you put a period at the end",
             "I had a question mark on it and you put a period at the end"),
            ("It took a long period of time to build a comma-separated list",
             "It took a long period of time to build a comma-separated list"),
            // SpeechTranscriber: its own commas and periods around the command words.
            ("That was hilarious, crying emoji, thumbs up, emoji, fire emoji.", "That was hilarious 😭 👍 🔥"),
            ("Three things colon eggs, semicolon milk dash and bread dot, dot, dot.", "Three things: eggs; milk – and bread…"),
            ("He said open quote, hello, close quote, and left.", "He said \"hello\" and left."),
            ("Dear Sam, new paragraph, thanks for the gift full stop smiley face.", "Dear Sam,\n\nThanks for the gift. 🙂"),
            ("That is great exclamation mark. I will be there at 6 period.", "That is great! I will be there at 6."),
            ("It took a long period of time to build a comma separated list.",
             "It took a long period of time to build a comma separated list."),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(spoken(input), expected, input)
        }
    }

    func testThePassIsIdempotent() {
        for text in ["Are you coming tonight question mark I am laughing emoji.", "dear Sam new paragraph thanks",
                     "he said open quote hi close quote", "hashtag blessed dollar sign 50", "wow exclamation point party emoji"] {
            let once = spoken(text)
            XCTAssertEqual(spoken(once), once, text)
        }
    }

    // MARK: Marks for the cleanup

    func testRemembersTheMarksItPutIn() {
        _ = spoken("That is great exclamation point I will be there question mark")
        XCTAssertEqual(DictationSpokenMarks.last, [.init(before: ["is", "great"], symbol: "!"),
                                                   .init(before: ["be", "there"], symbol: "?")])
        _ = spoken("no commands here!")
        XCTAssertEqual(DictationSpokenMarks.last, [], "the recognizer's own \"!\" is not one the speaker asked for")
    }

    func testTheLiveCaptionPassDoesNotTouchTheMarks() {
        _ = spoken("wow exclamation point")
        XCTAssertEqual(SpokenSymbols.apply("great question mark", loadsCatalog: false), "great?")
        XCTAssertEqual(DictationSpokenMarks.last, [.init(before: ["wow"], symbol: "!")])
    }
}

/// The cleanup (rule-based pass, output check, `finish`) keeps the symbols the speaker asked for, in every style.
final class SpokenSymbolCleanupTests: XCTestCase {
    typealias Check = DictationCleanupOutputCheck

    override func tearDown() {
        DictationSpokenMarks.last = []
        super.tearDown()
    }

    /// The text the cleanup gets: the engine's words through the spoken-symbol pass.
    private func dictate(_ engineText: String) -> String { DictationTextFormatter.applySpokenCommands(engineText) }

    func testTheRuleBasedPassKeepsEmojiAndSymbols() {
        XCTAssertEqual(FillerWordCleaner.clean("um that was hilarious 😂 uh see you"), "That was hilarious 😂 see you")
        XCTAssertEqual(FillerWordCleaner.clean("so um he said \"hi\" (twice) #blessed $50 😭"),
                       "So he said \"hi\" (twice) #blessed $50 😭")
        // A Rambler self-correction still resolves with an emoji after it.
        XCTAssertEqual(FillerWordCleaner.clean("So I'm thinking we meet at 5, actually nevermind, let's do 6 👍"),
                       "So I'm thinking we meet at 6 👍")
        XCTAssertEqual(FillerWordCleaner.clean("Wanna come at 5? Actually nevermind, let's do 6. 🎉"), "Wanna come at 6? 🎉")
    }

    func testTheOutputCheckAcceptsEmojiAnswers() {
        let input = dictate("um that was hilarious laughing emoji see you at 6")
        XCTAssertEqual(input, "um that was hilarious 😂 see you at 6")
        for style in [DictationCleanupStyle.removeFillers, .casual, .polished, .professional, .concise] {
            XCTAssertNotNil(Check.validate("That was hilarious 😂 See you at 6.", input: input, style: style), "\(style)")
        }
        XCTAssertNotNil(Check.validate("That was hilarious, see you at 6.", input: input, style: .polished),
                        "a dropped emoji is put back by finish, not a reason to reject")
    }

    func testAnAnswerThatSpellsTheEmojiOutIsRejected() {
        let input = "That was hilarious 😂 see you at 6"
        XCTAssertNil(Check.validate("That was hilarious laughing emoji, see you at 6.", input: input, style: .removeFillers))
        XCTAssertEqual(Check.rejectionReason("that was hilarious laughing emoji, see you at 6", input: input, style: .casual),
                       "spelled out an emoji")
    }

    func testWordKeepingStylesRejectALostLineBreakOrSymbol() {
        let input = "He said \"I'll be there\" and left 😭"
        XCTAssertEqual(Check.rejectionReason("he said i'll be there and left 😭", input: input, style: .casual), "lost \"\"\"")
        XCTAssertEqual(Check.rejectionReason("Hello, how are you? See you soon! ❤️", input: "Hello, how are you?\nSee you soon! ❤️",
                                             style: .casual), "lost line break")
        XCTAssertNil(Check.rejectionReason("he said \"i'll be there\" and left 😭", input: input, style: .casual))
    }

    func testFinishPutsBackADroppedEmojiInEveryStyleButCustom() {
        let input = "That was hilarious 😂 see you at 6"
        XCTAssertEqual(Check.finish("That was hilarious, see you at 6.", style: .removeFillers, input: input),
                       "That was hilarious 😂, see you at 6.")
        XCTAssertEqual(Check.finish("that was hilarious, see you at 6", style: .casual, input: input),
                       "that was hilarious 😂, see you at 6")
        XCTAssertEqual(Check.finish("It was hilarious. See you at 6.", style: .polished, input: input),
                       "It was hilarious 😂. See you at 6.")
        XCTAssertEqual(Check.finish("See you at 6.", style: .concise, input: input), "See you at 6. 😂",
                       "the words before it are gone: at the end")
        XCTAssertEqual(Check.finish("• Hilarious\n• See you at 6", style: .bulletList, input: input),
                       "• Hilarious 😂\n• See you at 6")
        XCTAssertEqual(Check.finish("Arr, that be hilarious", style: .custom, input: input), "Arr, that be hilarious",
                       "Custom follows the user's own instruction")
        XCTAssertEqual(Check.finish("That was hilarious 😂 🔥 see you at 6", style: .removeFillers, input: input),
                       "That was hilarious 😂 see you at 6", "an emoji the model made up goes")
    }

    func testCasualKeepsSpokenExclamationAndQuestionMarks() {
        let input = dictate("That is great exclamation point I will be there at 6 period can you save me a seat question mark")
        XCTAssertEqual(input, "That is great! I will be there at 6. Can you save me a seat?")
        // The model dropped the "!" (Casual's rules drop every "!" they don't know was asked for).
        XCTAssertEqual(Check.finish("that is great, i will be there at 6, can you save me a seat?", style: .casual, input: input),
                       "that is great! i will be there at 6, can you save me a seat?")
        XCTAssertEqual(Check.finish("That is great! I will be there at 6. Can you save me a seat?", style: .casual, input: input),
                       "that is great! i will be there at 6, can you save me a seat?",
                       "the spoken \"period\" follows Casual's commas-only rule")
    }

    func testCasualStillDropsAnExclamationMarkTheEngineAddedItself() {
        let input = dictate("Wow, that's amazing! See you soon.")
        XCTAssertEqual(Check.finish("Wow, that's amazing! See you soon.", style: .casual, input: input),
                       "wow, that's amazing, see you soon")
    }

    func testCasualAtTheEndOfTheText() {
        let input = dictate("Happy birthday Sam party emoji can't wait to see you exclamation point")
        XCTAssertEqual(input, "Happy birthday Sam 🎉 can't wait to see you!")
        XCTAssertEqual(Check.finish("happy birthday sam 🎉 can't wait to see you", style: .casual, input: input),
                       "happy birthday sam 🎉 can't wait to see you!")
        let period = dictate("thanks for the gift period smiley face")
        XCTAssertEqual(period, "thanks for the gift. 🙂")
        XCTAssertEqual(Check.finish(period, style: .casual, input: period), "thanks for the gift 🙂",
                       "a spoken period at the end is dropped, not left as a comma before the emoji")
    }

    func testCasualPutsBackASpokenComma() {
        let input = dictate("hello comma how are you question mark")
        XCTAssertEqual(Check.finish("hello how are you?", style: .casual, input: input), "hello, how are you?")
    }

    func testRestructuringStylesGetTheirSpokenMarkWhereASentenceEnds() {
        let input = dictate("That is great exclamation mark I will be there at 6 period")
        XCTAssertEqual(Check.finish("That is great. I will be there at 6.", style: .polished, input: input),
                       "That is great! I will be there at 6.")
        XCTAssertEqual(Check.finish("That is great, and I will be there at 6.", style: .professional, input: input),
                       "That is great, and I will be there at 6.", "not in the middle of a sentence the rewrite merged")
    }

    func testCasualFallbackKeepsEverything() {
        let cleaner = DictationCleaner(style: .casual, languageCode: "en")
        let input = dictate("um so that was hilarious laughing emoji new line see you at 5 actually nevermind lets do 6 exclamation point")
        XCTAssertEqual(cleaner.fallback(for: input), "that was hilarious 😂\nsee you at 6!")
    }

    func testTheModelIsToldToKeepTheEmoji() {
        let prompt = DictationCleanupInstructions.prompt(for: "that was hilarious 😂", style: .casual)
        XCTAssertTrue(prompt.contains("Keep the emoji 😂"), prompt)
        XCTAssertFalse(DictationCleanupInstructions.prompt(for: "that was hilarious", style: .casual).contains("emoji"))
        XCTAssertFalse(DictationCleanupInstructions.prompt(for: "that was hilarious 😂", style: .custom, customPrompt: "no emoji")
            .contains("Keep the emoji"))
    }
}

/// Through the keyboard: the engine's words in, the field's text out.
@MainActor
final class SpokenSymbolFlowTests: XCTestCase {
    private var text = ""
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        text = ""
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] in self.text.append($0) }
        vm.deleteBackwardHandler = { [unowned self] in if !self.text.isEmpty { self.text.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
        vm.hasFullAccess = true
    }

    override func tearDown() async throws {
        DictationSpokenMarks.last = []
        try await super.tearDown()
    }

    private func waitUntilIdle() async {
        for _ in 0..<200 where vm.state != .idle { try? await Task.sleep(nanoseconds: 25_000_000) }
    }

    func testParakeetStyleTranscriptWithCleanupOff() {
        vm.postProcessorProvider = { nil }
        vm.finishDictation(with: "Are you coming tonight question mark I am laughing emoji.")
        XCTAssertEqual(text, "Are you coming tonight? I am 😂")
    }

    func testRemoveFillersFastPathKeepsTheSymbols() async {
        vm.postProcessorProvider = { DictationCleaner(style: .removeFillers, languageCode: "en") }
        vm.finishDictation(with: "Hello comma how are you question mark new line see you soon exclamation point heart emoji")
        await waitUntilIdle()
        XCTAssertEqual(text, "Hello, how are you?\nSee you soon! ❤️")
    }

    /// Casual without the model (unavailable, timed out or rejected): its rule-based text.
    private final class CasualRulesOnly: DictationPostProcessor {
        let cleaner = DictationCleaner(style: .casual, languageCode: "en")
        func process(_ transcript: String) async throws -> String { throw DictationCleanerError.unavailable }
        func fallback(for transcript: String) -> String { cleaner.fallback(for: transcript) }
    }

    func testCasualKeepsTheSpokenSymbols() async {
        vm.postProcessorProvider = { CasualRulesOnly() }
        vm.finishDictation(with: "um that is great exclamation point see you at 6 period heart emoji")
        await waitUntilIdle()
        // Lower case, the spoken "period" gone at the end, the spoken "!" and the emoji kept; the field's start
        // capitalizes the first word.
        XCTAssertEqual(text, "That is great! see you at 6 ❤️")
    }
}
