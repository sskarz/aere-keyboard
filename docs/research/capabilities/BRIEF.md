# Shared brief for the 2026-11-26 capabilities research team

You are one of seven research agents. Today is 2026-11-26. Current iOS is 27.x (Xcode 27.3 beta, iOS 27.3 SDK on this Mac).

## The product
Aere (repo: <repo>) is a third-party iOS custom keyboard (`UIInputViewController` extension, `AereKeyboard/`) plus its containing app (`Aere/`). Bundle `com.sanskarthapa.aere`, keyboard `com.sanskarthapa.aere.keyboard`, App Group `group.com.sanskarthapa.aere`. It is headed for the App Store (public TestFlight now). Older docs call it "Keyfold"; same app.

Already shipped: in-keyboard dictation (hidden 1x1 WKWebView + getUserMedia, which gets the mic through WebKit's out-of-process GPU/media XPC service even though AVAudioEngine is blocked in extensions); Apple SpeechAnalyzer live captions; NVIDIA Parakeet TDT 0.6B on the Neural Engine inside the keyboard for final text; Apple Foundation Models cleanup (fillers, changes of mind, styles); spoken symbols; n-gram + LSTM next-word prediction; spatial/space-aware autocorrect; swipe typing; space-bar trackpad (vertical too); emoji keyboard; bottom-row editor; smart chips (FieldContext.swift, SmartChips.swift); a background-audio "bridge" mode in the app with Darwin notifications.

The owner came from Pixel phones / Gboard and wants Aere smarter and more intuitive: more ways to reach things like passkeys/password managers, smarter dictation, Android-class smart features. They want an extensive list of everything possible that will NOT get the app rejected or banned. The WKWebView mic trick is considered acceptable (Hex, an open-source keyboard using the same trick, is on the App Store). Don't be timid about clever workarounds, but flag real App Review risk precisely (cite the guideline number).

## Read first (prior research; build on it, don't repeat it; challenge it where it may be wrong or outdated)
- CLAUDE.md and GEMINI.md at the repo root
- docs/research/smart-features-and-autofill.md
- docs/research/password-manager-sheet-and-chips.md
- docs/research/suggestion-bar-chips.md
- docs/research/hex-and-on-device-stt.md
- skim the rest of docs/research/ titles as relevant

## Rules
- Research only, plus optional throwaway spikes. Do NOT edit files under Aere/, AereKeyboard/, Shared/, tests, scripts, or the Xcode project. Do NOT commit, push, or switch branches. The only files you write in the repo are your own report(s) in docs/research/capabilities/.
- Spikes: put throwaway code in your own folder under /tmp/aere-capabilities/<your-slug>/. Use your OWN simulator (`xcrun simctl create` or clone; several sessions share this Mac, never grab a booted one). Turn off keyboard clicks on it. Delete your simulator when done. Keep spikes small and time-boxed (~45 min total); a spike that would take longer goes in the report as "needs spike" with a plan. Remember the simulator can't run Apple's speech models and has no camera; say what needs a physical device.
- Use the web heavily (WebSearch, web fetch), Apple docs (developer.apple.com, SDK headers in the Xcode 27.3 beta SDK on this Mac: `xcrun --sdk iphoneos --show-sdk-path`, grep the .framework headers / .swiftinterface files for availability and `NS_EXTENSION_UNAVAILABLE` / `API_UNAVAILABLE(...extension)` markers), Apple Developer Forums (DTS answers), WWDC sessions, GitHub code of shipping keyboards, vendor docs.
- Tag every claim: [Doc] Apple docs/headers/guidelines, [DTS] Apple engineer on forums, [Spike] verified by you this pass, [Community] vendors/blogs/users, [Test] plausible but unverified.
- Never put the owner's name or email in any web request.

## Report format (docs/research/capabilities/<NN>-<slug>.md)
1. TL;DR (10 bullets max).
2. Findings, in depth, with sources (URLs).
3. **Candidate list**: a table, one row per buildable idea, columns: Idea | How it works (the API/trick) | Full Access? | App Review risk (Low/Med/High + guideline) | Device-only? | Effort (S/M/L) | User value (1-5) | Evidence tag | Spike needed?
4. Dead ends: things that look possible but are not, and why (so nobody retries them).
5. Open questions for the owner.
Write plainly and concretely. When finished, reply with a 15-line summary of your top findings and the report path.

## Update from the owner (after launch)
Cloud and internet features are ON the table, not only on-device. That includes Apple Private Cloud Compute (find out whether, and how, third-party apps or keyboard extensions can reach it as of iOS 27, e.g. via Foundation Models or other APIs), third-party cloud LLM/ASR APIs (OpenAI, Anthropic, Groq, Deepgram, Gemini, etc.), and Aere-run servers. Treat them as opt-in features, and note the Full Access, latency, cost and privacy-disclosure (5.1.1/5.1.2) implications for each.
