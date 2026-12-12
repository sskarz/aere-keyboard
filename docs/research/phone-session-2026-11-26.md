# Phone session: Tier A (about 20 minutes)

Use a Debug build of main (the experiments X1 and X2 were dropped on 2026-11-27). Claude builds and installs it once your iPhone is unlocked and connected.

Tell Claude what you see as you go (a screenshot or a sentence is enough). The parts are independent: stop any time.

## Part A: try the new features (about 15 minutes)

Open Aere first. Home shows **What's New** (or do Home › Help › **Learn Aere**). The lessons walk through each feature for real. Then try them in Messages, Notes, Mail and one third-party app (WhatsApp, Slack or Gmail).

| Feature | Try | Watch for |
|---|---|---|
| Live words (A1) | Dictate a sentence | Underlined words appear in the field while you talk, then turn into the cleaned-up text. Note any app where they look wrong, double up, or a delete afterwards goes missing. |
| Voice commands (A2) | Dictate, pause, say "delete that"; also "undo", "clear", "send" in Messages | Commands act, not typed. Any false trigger while speaking normally? |
| Edit by voice (A3) | Dictate "see you Saturday", then "change Saturday to Sunday"; then "make it shorter" | The change happens with Undo. How long "make it shorter" takes. |
| Formatting (A11) | "meet at five thirty", "one milk two eggs three bread" | 5:30, a list. |
| Open mic | Double-tap 🎤, speak a few sentences with pauses, say "stop" | It keeps listening across pauses; orange dot behaviour. |
| My Words (A4) | Add a name with "sounds like" in Dictation › Your Words, then dictate it | Spelled your way. |
| Learned fixes (A5) | Fix the same dictated word twice | Third dictation comes out fixed. |
| Last Dictation (A6) | Dictate in Notes, then open an empty Messages field | 🕘 Last Dictation chip. |
| Clipboard (A7) | Copy text with a phone number in Safari, go to Messages | 📋 Paste and Number chips. Does iOS ask "Allow Paste"? Every time, or once? |
| ✨ Fix (A8) | Type "i has went to the store." | ✨ Fix appears after the period; tap it. Speed? |
| Writing Tools (A8) | ••• › Writing Tools on a sentence | Results and speed. |
| Scan Text (A9) | ••• › Scan Text, pick a screenshot | Lines to insert; any slowness. |
| Delete swipe (A10) | Hold delete, slide left | Words marked, lift deletes, Restore works. Any flicker? |
| Editing panel, one-handed, `:fire`, Incognito (A12) | ••• menu | Feel and layout, on the iPhone and (if you have it) the Duo. |

## Part B: device-only checks (about 5 minutes, mostly Claude reading logs)

1. **Parakeet memory on iOS 27.** The iOS 27 release notes say Neural Engine memory now counts against the app. Dictate three long sentences with Parakeet on. Claude reads the keyboard's footprint and any jetsam report over the cable. *If the keyboard dies mid-dictation, say so right away.*
2. **Foundation Models inside the keyboard:** ✨ Fix and "make it shorter" latency (from Part A).
3. **Grammar checker:** did ✨ Fix appear for "should of" without an obvious typo? (iOS 27's grammar API gave nothing in the simulator.)

## After

Claude records the results in the master list and gives a fix list for anything that misbehaved in Part A.
