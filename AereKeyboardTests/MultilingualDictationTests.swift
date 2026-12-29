import XCTest

/// Multilingual dictation (docs/research/multilingual-dictation.md): which language dictation listens in, which
/// Parakeet the keyboard runs and how a person moves between v2 and v3, the per-language spoken punctuation, voice
/// commands, fillers and cleanup prompt, and that English alone is exactly as before.
@MainActor
final class MultilingualDictationTests: XCTestCase {
    private let english = KeyboardLanguageSettings()
    private func languages(_ enabled: [KeyboardLanguage], twoLanguage: Bool = false) -> KeyboardLanguageSettings {
        KeyboardLanguageSettings(enabled: enabled, bilingualTyping: true, twoLanguageDictation: twoLanguage)
    }

    private func route(_ settings: KeyboardLanguageSettings, active: KeyboardLanguage? = nil,
                       device: String = "en_US", region: String? = "US") -> DictationLanguageChoice {
        DictationLanguageRouter.resolve(settings: settings, active: active, deviceLocale: Locale(identifier: device),
                                        region: region)
    }

    // MARK: Language routing

    func testEnglishAloneFollowsTheIPhoneLocaleAsBefore() {
        let choice = route(english, device: "en_GB", region: "GB")
        XCTAssertEqual(choice.language, .english)
        XCTAssertTrue(choice.followsDevice)
        XCTAssertEqual(choice.locale.identifier, "en_GB")
        XCTAssertNil(choice.second)
        XCTAssertNil(choice.rulesLanguage)
        XCTAssertEqual(choice.code, "en")
        XCTAssertEqual(choice.speechLanguageCode, "en")
        // An active typing language changes nothing for English alone.
        XCTAssertEqual(route(english, active: .spanish).language, .english)
    }

    func testTheActiveTypingLanguageElseTheFirstEnabledSetsTheDictationLanguage() {
        let both = languages([.spanish, .english])
        XCTAssertEqual(route(both).language, .spanish)
        XCTAssertEqual(route(both, active: .english).language, .english)
        // A language that isn't enabled is ignored.
        XCTAssertEqual(route(both, active: .german).language, .spanish)
        XCTAssertFalse(route(both).followsDevice)
        XCTAssertEqual(route(both).rulesLanguage, "es")
        XCTAssertEqual(route(both).speechLanguageCode, "es")
    }

    func testLocalesFollowTheIPhonesRegion() {
        XCTAssertEqual(DictationLanguageRouter.localeIdentifier(for: .spanish, region: "MX"), "es-MX")
        XCTAssertEqual(DictationLanguageRouter.localeIdentifier(for: .spanish, region: "AR"), "es-US")
        XCTAssertEqual(DictationLanguageRouter.localeIdentifier(for: .spanish, region: "ES"), "es-ES")
        XCTAssertEqual(DictationLanguageRouter.localeIdentifier(for: .spanish, region: nil), "es-ES")
        XCTAssertEqual(DictationLanguageRouter.localeIdentifier(for: .french, region: "CA"), "fr-CA")
        XCTAssertEqual(DictationLanguageRouter.localeIdentifier(for: .french, region: "US"), "fr-FR")
        XCTAssertEqual(DictationLanguageRouter.localeIdentifier(for: .german, region: "AT"), "de-AT")
        XCTAssertEqual(DictationLanguageRouter.localeIdentifier(for: .portuguese, region: "PT"), "pt-PT")
        XCTAssertEqual(DictationLanguageRouter.localeIdentifier(for: .portuguese, region: "BR"), "pt-BR")
        XCTAssertEqual(DictationLanguageRouter.localeIdentifier(for: .english, region: "FR"), "en-US")
        XCTAssertEqual(DictationLanguageRouter.localeIdentifier(for: .english, region: "AU"), "en-AU")
        XCTAssertEqual(route(languages([.german, .english]), region: "CH").locale.identifier, "de-CH")
    }

    func testTwoLanguageDictationHearsTheFirstTwoEnabledLanguages() {
        let settings = languages([.english, .spanish, .french], twoLanguage: true)
        XCTAssertEqual(route(settings).language, .english)
        XCTAssertEqual(route(settings).second, .spanish)
        XCTAssertEqual(route(settings, active: .spanish).language, .spanish)
        XCTAssertEqual(route(settings, active: .spanish).second, .english)
        // Typing in the third language: dictation stays on the first two.
        XCTAssertEqual(route(settings, active: .french).language, .english)
        XCTAssertEqual(route(settings, active: .french).second, .spanish)
        // Off, or one language: no second.
        XCTAssertNil(route(languages([.english, .spanish])).second)
        XCTAssertNil(route(languages([.spanish], twoLanguage: true)).second)
    }

    func testParakeetWritesALanguageOnlyWhenTheLoadedModelKnowsIt() {
        let spanish = route(languages([.spanish, .english]))
        let englishFirst = route(languages([.english, .spanish]))
        let pair = route(languages([.english, .spanish], twoLanguage: true))
        XCTAssertFalse(ParakeetLanguageRoute.supports(.v2, choice: spanish))
        XCTAssertTrue(ParakeetLanguageRoute.supports(.v2, choice: englishFirst))
        XCTAssertFalse(ParakeetLanguageRoute.supports(.v2, choice: pair), "v2 can't hear the Spanish half")
        XCTAssertTrue(ParakeetLanguageRoute.supports(.v3, choice: pair))
        XCTAssertTrue(ParakeetLanguageRoute.supports(.v3, choice: spanish))
        for language in [KeyboardLanguage.english, .spanish, .french, .german, .portuguese, .italian, .dutch, .polish,
                         .swedish] {
            XCTAssertTrue(ParakeetModelVersion.v3.supports(language), language.rawValue)
        }
        XCTAssertFalse(ParakeetModelVersion.v2.supports(.french))
    }

    func testTheRouteFallsBackToAppleForALanguageTheModelDoesntKnow() {
        var inputs = KeyboardFinalTextRoute.Inputs(plan: .ready, loaded: true, loading: false, transcribing: false,
                                                   audioSeconds: 5, footprint: 40 << 20, available: 120 << 20)
        XCTAssertEqual(KeyboardFinalTextRoute.decide(inputs), .parakeet)
        inputs.languageSupported = false
        XCTAssertEqual(KeyboardFinalTextRoute.decide(inputs), .apple(.language))
    }

    // MARK: Which model

    func testEnglishAloneKeepsV2AndAnotherLanguageWantsV3() {
        XCTAssertFalse(ParakeetModelLineup.multilingualForEnglishOnly, "owner decision pending: v3's English is worse")
        XCTAssertEqual(ParakeetModelLineup.target(languages: english), .v2)
        XCTAssertEqual(ParakeetModelLineup.target(languages: languages([.english, .spanish])), .v3)
        XCTAssertEqual(ParakeetModelLineup.target(languages: languages([.german])), .v3)
        XCTAssertEqual(ParakeetModelLineup.target(languages: english, multilingualForEnglishOnly: true), .v3)
    }

    func testTheOldModelStaysInUseUntilTheNewOneIsIn() {
        XCTAssertEqual(ParakeetModelLineup.loadOrder(target: .v3, complete: [.v2]), [.v2])
        XCTAssertEqual(ParakeetModelLineup.loadOrder(target: .v3, complete: [.v2, .v3]), [.v3, .v2])
        XCTAssertEqual(ParakeetModelLineup.loadOrder(target: .v3, complete: []), [])
        XCTAssertEqual(ParakeetModelLineup.loadOrder(target: .v2, complete: [.v3]), [.v3])
    }

    func testPlanWithOtherLanguagesUsesWhicheverModelIsIn() {
        let settings = KeyboardParakeetSettings(defaults: UserDefaults(suiteName: "MultilingualPlan-\(UUID().uuidString)")!)
        settings.recordKeyboardLimit(180 << 20)
        func plan(_ languages: KeyboardLanguageSettings, _ complete: Set<ParakeetModelVersion>) -> KeyboardParakeetPlan {
            KeyboardParakeetPlan.current(settings: settings, locale: Locale(identifier: "en_US"), physicalMemory: 8 << 30,
                                         os: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0),
                                         languages: languages, complete: complete)
        }
        // English alone, exactly as before.
        XCTAssertEqual(plan(english, [.v2]), .ready)
        XCTAssertEqual(plan(english, []), .awaitingDownload)
        // Spanish added: v2 still writes the English while v3 downloads.
        XCTAssertEqual(plan(languages([.english, .spanish]), [.v2]), .ready)
        // Spanish alone and only v2 in: v2 has nothing to write (v3 downloads: `ParakeetMigration`).
        XCTAssertEqual(plan(languages([.spanish]), [.v2]), .notEnglish)
        XCTAssertEqual(plan(languages([.spanish]), [.v3]), .ready)
        XCTAssertEqual(plan(languages([.spanish]), []), .awaitingDownload)
    }

    /// Telugu in English letters is only typed: whatever else is enabled, in any order, dictation is what it would be
    /// without it (the language heard, the second one, the model wanted and the keyboard's plan).
    func testTeluguChangesNothingInDictation() {
        let store = KeyboardParakeetSettings(defaults: UserDefaults(suiteName: "MultilingualTelugu-\(UUID().uuidString)")!)
        store.recordKeyboardLimit(180 << 20)
        func plan(_ languages: KeyboardLanguageSettings, _ locale: String, _ complete: Set<ParakeetModelVersion>) -> KeyboardParakeetPlan {
            KeyboardParakeetPlan.current(settings: store, locale: Locale(identifier: locale), physicalMemory: 8 << 30,
                                         os: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0),
                                         languages: languages, complete: complete)
        }
        let others: [[KeyboardLanguage]] = [[.english], [.spanish], [.english, .spanish], [.spanish, .english], [.english, .german, .french]]
        var checked = 0
        for enabled in others {
            for position in 0...enabled.count {
                var with = enabled
                with.insert(.telugu, at: position)
                for two in [false, true] {
                    let a = languages(with, twoLanguage: two), b = languages(enabled, twoLanguage: two)
                    XCTAssertEqual(a.dictation, b)
                    XCTAssertEqual(b.dictation, b, "nothing to leave out")
                    XCTAssertEqual(ParakeetModelLineup.target(languages: a), ParakeetModelLineup.target(languages: b), "\(with)")
                    for (device, region) in [("en_US", "US"), ("en_GB", "GB"), ("en_IN", "IN"), ("te_IN", "IN"), ("es_MX", "MX")] {
                        let actives: [KeyboardLanguage?] = [nil, .telugu] + enabled
                        for active in actives {
                            XCTAssertEqual(route(a, active: active, device: device, region: region),
                                           route(b, active: active == .telugu ? nil : active, device: device, region: region), "\(with) \(device)")
                            checked += 1
                        }
                        for complete: Set<ParakeetModelVersion> in [[], [.v2], [.v3], [.v2, .v3]] {
                            XCTAssertEqual(plan(a, device, complete), plan(b, device, complete), "\(with) \(device) \(complete)")
                        }
                    }
                    for version in [ParakeetModelVersion.v2, .v3] {
                        XCTAssertEqual(ParakeetModelLineup.serves(version, languages: a), ParakeetModelLineup.serves(version, languages: b))
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 200)
        // English with Telugu: English alone's model and the iPhone's own locale. Telugu alone dictates as English alone.
        for enabled: [KeyboardLanguage] in [[.english, .telugu], [.telugu, .english], [.telugu]] {
            XCTAssertEqual(ParakeetModelLineup.target(languages: languages(enabled)), .v2)
            XCTAssertEqual(route(languages(enabled), active: .telugu, device: "en_IN", region: "IN"), route(english, device: "en_IN", region: "IN"))
            XCTAssertNil(route(languages(enabled, twoLanguage: true)).second)
        }
    }

    // MARK: Migration

    private func migration(target: ParakeetModelVersion, complete: Set<ParakeetModelVersion>,
                           onDisk: Set<ParakeetModelVersion>? = nil, failed: Bool = false,
                           keyboard: ParakeetModelVersion? = nil) -> ParakeetMigration {
        ParakeetMigration.resolve(target: target, complete: complete, onDisk: onDisk ?? complete,
                                  downloadFailed: failed, keyboardReady: keyboard)
    }

    func testMigrationFromV2ToV3KeepsV2UntilTheKeyboardHasV3Ready() {
        // Existing English user, nothing changed.
        XCTAssertEqual(migration(target: .v2, complete: [.v2]), .current(.v2))
        // Spanish added: v3 downloads, v2 in use.
        let downloading = migration(target: .v3, complete: [.v2], onDisk: [.v2, .v3], keyboard: .v2)
        XCTAssertEqual(downloading, .downloading(from: .v2, to: .v3))
        XCTAssertTrue(downloading.downloadsTarget)
        XCTAssertTrue(downloading.isMigrating)
        XCTAssertNil(downloading.removable)
        // The download failed: v2 still in use, tried again later.
        let failed = migration(target: .v3, complete: [.v2], failed: true, keyboard: .v2)
        XCTAssertEqual(failed, .failed(from: .v2, to: .v3))
        XCTAssertTrue(failed.downloadsTarget)
        XCTAssertNil(failed.removable)
        // v3 downloaded and checked, the keyboard still on v2: switch, keep v2.
        let verified = migration(target: .v3, complete: [.v2, .v3], keyboard: .v2)
        XCTAssertEqual(verified, .verified(from: .v2, to: .v3))
        XCTAssertFalse(verified.downloadsTarget)
        XCTAssertNil(verified.removable, "v2 stays until the keyboard has v3 ready")
        // The keyboard has v3 ready: v2 goes.
        let cleanup = migration(target: .v3, complete: [.v2, .v3], keyboard: .v3)
        XCTAssertEqual(cleanup, .cleanup(remove: .v2, keep: .v3))
        XCTAssertEqual(cleanup.removable, .v2)
        // After the cleanup.
        XCTAssertEqual(migration(target: .v3, complete: [.v3], keyboard: .v3), .current(.v3))
    }

    func testMigrationEdgeCases() {
        // A new user who enables Spanish in onboarding downloads v3 straight away.
        XCTAssertEqual(migration(target: .v3, complete: []), .fresh(.v3))
        XCTAssertEqual(migration(target: .v2, complete: []), .fresh(.v2))
        XCTAssertTrue(ParakeetMigration.fresh(.v3).downloadsTarget)
        XCTAssertFalse(ParakeetMigration.fresh(.v3).isMigrating)
        // A partial v2 left over when v3 is in: deleted.
        XCTAssertEqual(migration(target: .v3, complete: [.v3], onDisk: [.v2, .v3]), .cleanup(remove: .v2, keep: .v3))
        // Back to English only: v3 stays in use while v2 downloads again.
        XCTAssertEqual(migration(target: .v2, complete: [.v3], keyboard: .v3), .downloading(from: .v3, to: .v2))
        // The keyboard couldn't load v3 (it said unavailable, so no ready version): v2 is kept.
        XCTAssertEqual(migration(target: .v3, complete: [.v2, .v3], keyboard: nil), .verified(from: .v2, to: .v3))
    }

    func testKeyboardReadyVersionNeedsAReadyKeyboard() {
        let settings = KeyboardParakeetSettings(defaults: UserDefaults(suiteName: "MultilingualReady-\(UUID().uuidString)")!)
        XCTAssertNil(settings.keyboardReadyVersion)
        settings.setKeyboardState(.ready)
        XCTAssertEqual(settings.keyboardReadyVersion, .v2, "a keyboard from before versions existed ran v2")
        settings.keyboardReadyVersion = .v3
        XCTAssertEqual(settings.keyboardReadyVersion, .v3)
        settings.setKeyboardState(.unavailable, detail: "not on the Neural Engine")
        XCTAssertNil(settings.keyboardReadyVersion)
    }

    func testMigrationDownloadsOnWiFiInTheBackgroundUnlessTheyAskedForLater() {
        let migrating = ParakeetMigration.downloading(from: .v2, to: .v3)
        func decide(_ plan: KeyboardParakeetPlan, _ consent: ParakeetDownloadConsent?, free: Int64? = 10_000_000_000)
            -> ParakeetDownloadPolicy.Decision {
            ParakeetDownloadPolicy.decide(plan: plan, choice: nil, consent: consent, onboardingDone: true,
                                          freeBytes: free, bytesOnDisk: 0, migration: migrating)
        }
        XCTAssertEqual(decide(.ready, nil), .start(allowsCellular: false))
        XCTAssertEqual(decide(.ready, .wifi), .start(allowsCellular: false))
        XCTAssertEqual(decide(.ready, .anyNetwork), .start(allowsCellular: true))
        XCTAssertEqual(decide(.notEnglish, nil), .start(allowsCellular: false))
        XCTAssertEqual(decide(.ready, .later), .later)
        XCTAssertEqual(decide(.off, nil), .notWanted)
        XCTAssertEqual(decide(.deviceTooSmall, nil), .notWanted)
        if case .lowSpace = decide(.ready, nil, free: 100_000_000) {} else { XCTFail("needs space") }
        // No migration: exactly the old decision.
        XCTAssertEqual(ParakeetDownloadPolicy.decide(plan: .ready, choice: nil, consent: nil, onboardingDone: true,
                                                     freeBytes: nil, bytesOnDisk: 0, migration: .current(.v2)),
                       .notWanted)
    }

    func testV3ManifestAndItsPiecesDontCollideWithV2s() {
        XCTAssertEqual(ParakeetModelFiles.totalBytes(for: .v3), 483_105_645)
        XCTAssertEqual(ParakeetModelFiles.totalBytes(for: .v2), ParakeetModelFiles.totalBytes)
        XCTAssertTrue(ParakeetModelFiles.v3Files.contains { $0.path.hasPrefix("JointDecisionv3.mlmodelc/") })
        XCTAssertTrue(ParakeetModelFiles.v3Files.filter { $0.size > 1_000_000 }.allSatisfy { $0.sha256 != nil })
        let v2 = ParakeetDownloadLayout.standard
        let v3 = ParakeetDownloadLayout.standard(for: .v3)
        XCTAssertEqual(v2.allPieces.first?.id, "Preprocessor.mlmodelc/analytics/coremldata.bin#0", "v2 ids unchanged")
        XCTAssertTrue(v3.allPieces.allSatisfy { $0.id.hasPrefix("v3/") })
        XCTAssertTrue(Set(v2.allPieces.map(\.id)).isDisjoint(with: v3.allPieces.map(\.id)))
        XCTAssertNotNil(v3.piece(id: "v3/Encoder.mlmodelc/weights/weight.bin#3"))
        XCTAssertNil(v2.piece(id: "v3/Encoder.mlmodelc/weights/weight.bin#3"))
        XCTAssertEqual(v3.directory.lastPathComponent, "parakeet-tdt-0.6b-v3")
        XCTAssertEqual(v2.directory, ParakeetModelStore.directory)
        let url = v3.allPieces[0].url.absoluteString
        if AppGroupConfig.defaults.string(forKey: ParakeetModelFiles.baseURLOverrideKey) == nil {
            XCTAssertTrue(url.contains(ParakeetModelFiles.v3Repository) && url.contains(ParakeetModelFiles.v3Revision), url)
        }
    }

    func testStatusDuringAMigration() {
        let downloading = ParakeetStatus.resolve(plan: .ready, download: .downloading(0.4), consent: nil, keyboard: .ready,
                                                 detail: "", migration: .downloading(from: .v2, to: .v3))
        XCTAssertEqual(downloading.tag, "40%")
        XCTAssertTrue(downloading.detail.contains("Parakeet writes your English"), downloading.detail)
        XCTAssertTrue(downloading.detail.contains("483"), downloading.detail)
        let verified = ParakeetStatus.resolve(plan: .ready, download: .idle, consent: nil, keyboard: .ready, detail: "",
                                              migration: .verified(from: .v2, to: .v3))
        XCTAssertEqual(verified.tag, "Switching")
        // No migration: as before.
        let plain = ParakeetStatus.resolve(plan: .ready, download: .idle, consent: nil, keyboard: .ready, detail: "")
        XCTAssertEqual(ParakeetStatus.resolve(plan: .ready, download: .idle, consent: nil, keyboard: .ready, detail: "",
                                              migration: .current(.v2)), plain)
        let fresh = ParakeetStatus.resolve(plan: .awaitingDownload, download: .idle, consent: nil, keyboard: nil,
                                           detail: "", migration: .fresh(.v3))
        XCTAssertTrue(fresh.detail.contains("483"), fresh.detail)
    }

    // MARK: Spoken punctuation

    func testSpanishSpokenPunctuation() {
        func es(_ text: String) -> String { SpokenSymbols.apply(text, loadsCatalog: false, language: "es") }
        XCTAssertEqual(es("hola coma qué tal punto"), "hola, qué tal.")
        XCTAssertEqual(es("abrir interrogación vienes mañana cerrar interrogación"), "¿vienes mañana?")
        XCTAssertEqual(es("lista nueva línea leche"), "lista\nLeche")
        XCTAssertEqual(es("gracias punto y aparte nos vemos"), "gracias.\n\nNos vemos")
        XCTAssertEqual(es("ana arroba gmail punto com"), "ana@gmail.com")
        XCTAssertEqual(es("compra pan punto y coma leche"), "compra pan; leche")
        // Prose stays prose.
        XCTAssertEqual(es("desde mi punto de vista"), "desde mi punto de vista")
        XCTAssertEqual(es("a las cinco en punto"), "a las cinco en punto")
        XCTAssertEqual(es("una coma de más"), "una coma de más")
        XCTAssertEqual(es("el punto es importante"), "el punto es importante")
    }

    func testFrenchGermanPortugueseSpokenPunctuation() {
        func fr(_ text: String) -> String { SpokenSymbols.apply(text, loadsCatalog: false, language: "fr") }
        func de(_ text: String) -> String { SpokenSymbols.apply(text, loadsCatalog: false, language: "de") }
        func pt(_ text: String) -> String { SpokenSymbols.apply(text, loadsCatalog: false, language: "pt") }
        XCTAssertEqual(fr("bonjour virgule ça va point d'interrogation"), "bonjour, ça va?")
        XCTAssertEqual(fr("bonjour virgule ça va point d’interrogation"), "bonjour, ça va?")
        XCTAssertEqual(fr("merci point à demain"), "merci. À demain")
        XCTAssertEqual(fr("liste à la ligne lait"), "liste\nLait")
        XCTAssertEqual(fr("le point de vue"), "le point de vue")
        XCTAssertEqual(fr("c'est un point important"), "c'est un point important")
        XCTAssertEqual(de("Hallo Komma wie geht's Fragezeichen"), "Hallo, wie geht's?")
        XCTAssertEqual(de("Liste neue Zeile Milch"), "Liste\nMilch")
        XCTAssertEqual(de("Danke Punkt bis morgen"), "Danke. Bis morgen")
        XCTAssertEqual(de("das ist ein wichtiger Punkt für mich"), "das ist ein wichtiger Punkt für mich")
        XCTAssertEqual(de("auf den Punkt"), "auf den Punkt")
        XCTAssertEqual(pt("oi vírgula tudo bem ponto de interrogação"), "oi, tudo bem?")
        XCTAssertEqual(pt("lista nova linha leite"), "lista\nLeite")
        XCTAssertEqual(pt("do meu ponto de vista"), "do meu ponto de vista")
    }

    func testEnglishSpokenPunctuationIsUnchangedAndOtherLanguagesKeepTheirOwnWords() {
        let samples = ["great question mark", "see you soon period", "new line milk", "the period of time",
                       "I'm laughing emoji", "open quote hi close quote", "tell her period"]
        for text in samples {
            XCTAssertEqual(SpokenSymbols.apply(text, loadsCatalog: false, language: "en"),
                           SpokenSymbols.apply(text, loadsCatalog: false, language: nil), text)
        }
        XCTAssertEqual(SpokenSymbols.apply("great question mark", loadsCatalog: false, language: "en"), "great?")
        // Spanish words don't fire in English, nor English words in Spanish.
        XCTAssertEqual(SpokenSymbols.apply("hola coma", loadsCatalog: false, language: "en"), "hola coma")
        XCTAssertEqual(SpokenSymbols.apply("great question mark", loadsCatalog: false, language: "es"), "great question mark")
        // A language without its own table gets English's, as before.
        XCTAssertEqual(SpokenSymbols.apply("great question mark", loadsCatalog: false, language: "it"), "great?")
    }

    // MARK: Voice commands

    func testCoreVoiceCommandsInEachLanguage() {
        func command(_ utterance: String, _ code: String) -> VoiceCommand? {
            VoiceCommand.phrases(for: code)[VoiceCommandParser.normalized(utterance)]
        }
        XCTAssertEqual(command("Borra eso.", "es"), .deleteThat)
        XCTAssertEqual(command("Envíalo", "es"), .send)
        XCTAssertEqual(command("Deshacer", "es"), .undo)
        XCTAssertEqual(command("Borra todo", "es"), .clearAll)
        XCTAssertEqual(command("Efface ça.", "fr"), .deleteThat)
        XCTAssertEqual(command("Envoie-le", "fr"), .send)
        XCTAssertEqual(command("Arrête la dictée", "fr"), .stop)
        XCTAssertEqual(command("Lösch das.", "de"), .deleteThat)
        XCTAssertEqual(command("Abschicken", "de"), .send)
        XCTAssertEqual(command("Stopp", "de"), .stop)
        XCTAssertEqual(command("Apaga isso", "pt"), .deleteThat)
        XCTAssertEqual(command("Enviar mensagem", "pt"), .send)
        XCTAssertEqual(command("Desfazer", "pt"), .undo)
        // English still works in another language; not the other way round.
        XCTAssertEqual(command("delete that", "es"), .deleteThat)
        XCTAssertNil(command("borra eso", "en"))
        XCTAssertEqual(VoiceCommand.phrases(for: "en"), VoiceCommand.phrases)
        XCTAssertEqual(VoiceCommand.longestPhrase(for: "en"), VoiceCommand.longestPhrase)
        for code in ["es", "fr", "de", "pt"] {
            XCTAssertEqual(Set(VoiceCommand.phrases(for: code).values), Set(VoiceCommand.allCases), code)
        }
    }

    // MARK: Fillers and cleanup

    func testFillersPerLanguage() {
        XCTAssertEqual(FillerWordCleaner.clean("eh, creo que sí, eh, mañana", language: "es"), "Creo que sí, mañana")
        XCTAssertEqual(FillerWordCleaner.clean("es caro, o sea, no lo compro", language: "es"), "Es caro, no lo compro")
        XCTAssertEqual(FillerWordCleaner.clean("euh, on se voit demain ?", language: "fr"), "On se voit demain ?")
        XCTAssertEqual(FillerWordCleaner.clean("ähm ich komme ich komme später", language: "de"), "Ich komme später")
        XCTAssertEqual(FillerWordCleaner.clean("eu tenho um carro", language: "pt"), "Eu tenho um carro",
                       "Portuguese 'um' is a word")
        XCTAssertEqual(FillerWordCleaner.clean("er kommt morgen", language: "de"), "Er kommt morgen",
                       "German 'er' is a word")
        XCTAssertEqual(FillerWordCleaner.clean("no no no quiero", language: "es"), "No no no quiero")
        // English alone: exactly `clean(_:)`.
        for text in ["um so I think, like, we go", "i i think yeah", "at 5 nevermind lets do 6"] {
            XCTAssertEqual(FillerWordCleaner.clean(text, language: nil), FillerWordCleaner.clean(text), text)
            XCTAssertEqual(FillerWordCleaner.clean(text, language: "en"), FillerWordCleaner.clean(text), text)
        }
    }

    func testCleanupPromptWritesInTheDictatedLanguageAndNeverTranslates() {
        for style in DictationCleanupStyle.allCases {
            XCTAssertEqual(DictationCleanupInstructions.instructions(for: style),
                           DictationCleanupInstructions.instructions(for: style, language: nil))
            XCTAssertEqual(DictationCleanupInstructions.instructions(for: style),
                           DictationCleanupInstructions.instructions(for: style, language: "en"))
        }
        let spanish = DictationCleanupInstructions.instructions(for: .removeFillers, language: "es")
        XCTAssertTrue(spanish.hasPrefix("The transcript is in Spanish."), spanish)
        XCTAssertTrue(spanish.contains("Never translate"))
        XCTAssertEqual(DictationCleanupInstructions.prompt(for: "hola", language: "fr"),
                       DictationCleanupInstructions.prompt(for: "hola") + "\nWrite it in French. Do not translate.")
        XCTAssertEqual(DictationCleanupInstructions.prompt(for: "hi", language: "en"),
                       DictationCleanupInstructions.prompt(for: "hi"))
        let cleaner = DictationCleaner(style: .removeFillers, languageCode: "es", cleanupLanguage: "es")
        XCTAssertEqual(cleaner.fallback(for: "eh, hola"), "Hola")
        XCTAssertNil(cleaner.immediateResult(for: "hola"), "the fast path is English only")
        XCTAssertNil(DictationCleaner(style: .removeFillers, languageCode: "en", cleanupLanguage: "en").cleanupLanguage)
    }

    func testSpanishListsAndEnglishOnlyNumbers() {
        XCTAssertEqual(SpokenFormatting.apply("primero leche, segundo pan", language: "es"), "1. Leche\n2. Pan")
        XCTAssertEqual(SpokenFormatting.apply("tengo dos gatos", language: "es"), "tengo dos gatos")
        XCTAssertEqual(SpokenFormatting.apply("j'ai deux chats", language: "fr"), "j'ai deux chats")
    }

    // MARK: Two-language merge on real readings

    private func word(_ text: String, _ start: Double, _ end: Double, _ confidence: Double) -> TwoLanguageTimedWord {
        TwoLanguageTimedWord(text: text, start: start, end: end, confidence: confidence)
    }

    /// Apple's English and Spanish readings of a mixed clip from the benchmark (macOS 27.3 SpeechTranscriber, `say`
    /// voices Eddy (English (US)) then Eddy (Spanish (Mexico)): "Hey I'm on my way pero voy a llegar un poco tarde").
    func testMergeKeepsTheSpanishHalfOfAMixedClip() {
        let english = [
            word("Hey,", 0.120, 0.600, 0.883), word(" I'm", 0.600, 0.900, 0.884), word(" on", 0.900, 1.020, 0.993),
            word(" my", 1.020, 1.200, 0.996), word(" way.", 1.200, 1.560, 0.732), word(" Yeah,", 1.740, 2.460, 0.055),
            word(" yeah,", 2.460, 2.580, 0.111), word(" yeah,", 2.580, 2.940, 0.035), word(" vocal", 2.940, 3.180, 0.411),
            word(" started.", 3.180, 3.780, 0.592),
        ]
        let spanish = [
            word("Hey,", 0.240, 0.720, 0.570), word(" I", 0.720, 0.840, 0.758), word(" my", 0.840, 1.260, 0.758),
            word(" way,", 1.260, 1.800, 0.857), word(" pero", 1.800, 2.220, 0.956), word(" voy", 2.220, 2.460, 0.911),
            word(" a", 2.460, 2.580, 0.937), word(" llegar", 2.580, 2.760, 0.963), word(" un", 2.760, 2.940, 0.962),
            word(" poco", 2.940, 3.120, 0.931), word(" tarde.", 3.120, 4.080, 0.993),
        ]
        let merged = TwoLanguageMerger.merge(primary: english, secondary: spanish)
        XCTAssertTrue(merged.usedSecondary)
        XCTAssertTrue(merged.text.hasSuffix("pero voy a llegar un poco tarde."), merged.text)
        XCTAssertFalse(merged.text.contains("vocal"), merged.text)
    }
}
