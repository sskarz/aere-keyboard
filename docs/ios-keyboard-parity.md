# iOS System Keyboard: Parity Inventory for a Custom Keyboard Extension

Target: match the feel of Apple's built-in iPhone keyboard (iOS 17 to iOS 27), including on iPhone Duo (466x678pt closed, about 900+pt wide unfolded).
Status: research document, no code. Compiled 2026-11-20.

## How to read this doc

- **Priority**: **P0** = users notice within seconds. **P1** = noticed within a day of use. **P2** = power-user or edge case.
- **Source tags** (full URLs are at the end):
  - `[Apple]` Apple Support or Developer documentation.
  - `[AX]` Apple *App Extension Programming Guide: Custom Keyboard*.
  - `[KK]` KeyboardKit 7.9 open-source constants. These are a widely used reverse-engineering of the system keyboard, close but not pixel-exact.
  - `[MR]` MacRumors. `[MS]` MacStories.
  - `[DF]` Apple Developer Forums reports from third parties.
  - `[est]` estimated from observation or community knowledge. **Verify on a device** with screen recording at 120 fps, or an overlay comparison of screenshots.
- Pixel values are in points (pt). "Pitch" means the distance from one row or key centre to the next (key size plus gutter).
- iOS 26 introduced the "Liquid Glass" visual refresh: rounder keys, slightly taller keys, rounded keyboard corners and a translucent background. Apple publishes no numbers. Measure iOS 26/27 values from screenshots and treat the pre-26 numbers below as the structural baseline.

---

## 1. Layout and geometry

### 1.1 Core metrics (iPhone)

| Metric | Value | Source | Pri |
|---|---|---|---|
| Row pitch, portrait, iPhones at or below 393pt wide (SE, mini, standard, Pro) | **54pt** (key height + vertical gutter) | [KK] | P0 |
| Row pitch, portrait, Plus/Max (428 to 440pt wide) | **56pt** | [KK] | P0 |
| Row pitch, landscape (all iPhones) | **40pt** | [KK] | P0 |
| Key insets, portrait | 3pt horizontal, 6pt vertical on each side, so a **6pt horizontal gutter**, a **12pt vertical gutter** and a visible key height of **42pt** | [KK] | P0 |
| Key insets, Max portrait | 3pt horizontal, 5.5pt vertical, so a visible key height of **45pt** | [KK] | P0 |
| Key insets, landscape | 3pt horizontal, 4pt vertical, so a visible key height of **32pt** | [KK] | P0 |
| Outer side margin | 3pt from screen edge to the first key face (only the key's own inset; the row spans the full width) | [KK] | P0 |
| Key corner radius | **5pt** up to iOS 18. iOS 26/27 Liquid Glass keys are visibly rounder, about **8 to 9pt** | [KK] / [est] | P0 |
| Key shadow | 1pt solid drop shadow straight down (y offset 1, blur 0). Black at 30% alpha in light mode, 70% in dark mode. No shadow on emoji cells or invisible margin keys | [KK] | P1 |
| iOS 26+ key height change | Users report keys about "5 px" taller than iOS 18 (Apple Community). Re-measure | [est] | P1 |

**Letter-key widths in portrait.** Ten keys per top row, with the full row width divided evenly. The visible key width is (W / 10) − 6.

| Width W | Visible letter key | Example devices |
|---|---|---|
| 375 | 31.5 | SE, mini |
| 393 | 33.3 | 14/15/16 Pro |
| 430 | 37.0 | Plus/Pro Max |
| 440 | 38.0 | 16 Pro Max |
| 466 | 40.6 | iPhone Duo closed (projected) |

- **Row 2 (a to l).** Nine keys with the same width as row 1, centred. That leaves a half-key-pitch margin on each side. The margin area is still a hit target: tapping left of "a" types "a". [KK] P0.
- **Row 3.** Shift and delete are each **13% of W** wide, including the 6pt gutter: about 42.75pt visible at 375pt and 45pt at 393pt. Then seven letters at standard width. The leftover space becomes a wider gap between shift and z, and between m and delete. Those gaps are dead visually but map to the nearest key for hits. [KK] P0.
- **Numbers/symbols row 3.** The five punctuation keys (. , ? ! ') are wider: 14% of W each. Left is "#+=" (or "123" on the symbols page) at 13%, right is delete at 13%. [KK] P0.

### 1.2 Bottom row and the "chin" (Face ID iPhones)

On Face ID iPhones (X and later), the **globe/emoji key and the dictation mic sit in a strip below the key area** (the "chin", above the home indicator). They are not in the key rows. On Touch ID iPhones (SE) they are in the bottom row. [est, well established]

| Configuration | Bottom key row (left to right) | Chin | Pri |
|---|---|---|---|
| Face ID, one language plus Emoji | `123` · `space` · `return` | Left: emoji face. Right: mic | P0 |
| Face ID, two or more keyboards | `123` · `emoji` · `space` · `return` | Left: globe. Right: mic | P0 |
| Touch ID (SE) | `123` · `globe`/`emoji` · `mic` · `space` · `return` | none | P0 |
| Landscape (Face ID) | `123` · `emoji` · `space` · `return` · `mic` (KK places dictation after return in landscape) | system globe/mic at the screen sides | P1 |

| Bottom-row widths | Portrait | Landscape | Source |
|---|---|---|---|
| `123` / `ABC` key, emoji key, globe key | 12.3% of W each | 9.5% | [KK] |
| `return` | 25% of W | 19.5% | [KK] |
| `space` | everything remaining | remaining | [KK] |

- The chin's icons are SF Symbols at about 24 to 26pt (`globe`, `face.smiling`, `mic`), drawn in label grey with no key background. Chin height is about 75pt minus the 34pt home indicator, so roughly a 41pt tap band. [est] P0.
- **For a third-party keyboard on Face ID iPhones, the system draws its own globe and mic in the chin.** That is why `needsInputModeSwitchKey` returns `false` there. Do not draw a second globe. [AX]/[DF] P0.

### 1.3 Keyboard total height (portrait, approximate)

| Device class | Keys only | With suggestion bar | Source |
|---|---|---|---|
| SE (375x667, Touch ID) | 216 | **260** | [est] (classic 216 + 44) |
| Face ID, 375/390/393 wide | 291 | **336** | [est] (291 from a Stack Overflow report) |
| Face ID, 414/428/430/440 wide | 301 | **346** | [DF] (iPhone 11 on iOS 26: system 346 vs custom 301, a 45pt difference) |
| Landscape iPhones | about 160 to 171 | about 193 to 209 | [est] |

- **Suggestion (predictive) bar height: about 44 to 45pt in portrait** ([DF] 346 − 301 = 45; KeyboardKit uses 50). About 38pt in landscape [est]. P0.
- **Bar content.** Three equal slots separated by 1pt hairlines about 25 to 30pt tall, at secondary colour and 50% opacity. Text is SF 16 to 17pt Regular. A quoted literal slot reads `"teh"`. [KK]/[est] P0.
- **Autocorrect slot highlight (pre-iOS 17 look).** The candidate gets a white rounded background at 50% opacity with a 4pt radius. [KK] P1.

### 1.4 Constant height as width grows (critical for iPhone Duo)

- **The system keyboard's height is set by a fixed row pitch (54/56/40pt), not by width.** A wider screen only produces wider keys. From 375 to 440pt (+17% width), the height changes by only about 10pt, because the pitch moves from 54 to 56. [KK] P0.
- The system switches layout *class* by width or size class. It does not scale proportionally:
  - Compact-width phones use the phone layout.
  - Regular width (iPad) uses the iPad layout: 64pt pitch portrait and 86pt landscape on 10 to 11-inch iPads; 69/88pt on 12.9/13-inch Pro. [KK] P0.
- **iPhone Duo, closed (466pt wide).** Expect the phone layout with a 54 to 56pt pitch, so a total of about 336 to 346pt. Two reported facts:
  - iOS 27.3 beta made outer-display keys **narrower** with slightly thinner, smaller lettering, paired with horizontal Reachability (9to5Mac). P1.
  - Apple: on Duo, **one-handed keyboard modes exist only when closed in portrait**. P1.
- **iPhone Duo, unfolded (about 900+pt wide).** Reported behaviour:
  - The keyboard sits on the lower half when the device is flat (MacRumors).
  - It offers a **split layout** in horizontal/partly folded postures (9to5Mac).
  - Apple Support: "Tap the More button, then tap Split", and "More, then Full" to rejoin.
  - A developer report says the system keyboard **insets the whole keyboard and places globe/dictation at the sides** when unfolded, and at the sides of the bottom row when folded. Another report says these became normal keys in 27.1 RC. [DF] P0.
- **Implementation rule for parity.** Compute height = rows × pitch + bar + chin.
  - Pick the pitch from a width-class table (54 / 56 / 64), never from a ratio of width.
  - Cap the full-width key width. Beyond about 540pt, either centre an inset keyboard with a maximum key width of about 44 to 48pt [est], or switch to split.
  - Explicitly pin the extension's `view` height constraint. The default height the system assigns to an extension on very wide or unusual screens is unreliable. Developers report 0 → 956 → 452 → 268pt resize flicker at launch on iOS 17 to 26.2, reportedly fixed in iOS 27 [DF].
  - This explains why the keyboard gets taller than Apple's on wide screens. P0.

### 1.5 Typography

| Element | Font | Source | Pri |
|---|---|---|---|
| Lowercase letter caps | SF Pro **26pt Light** | [KK] | P0 |
| Uppercase letter caps and symbols | SF Pro **23pt Regular** | [KK] | P0 |
| Digits and symbols on the 123 page | 23pt Regular. Some glyphs get a baseline nudge: `- / : ; @` sit 3pt higher and `( )` sit 4pt higher | [KK] | P1 |
| `space`, `return` and other word labels | **16pt Regular** | [KK] | P0 |
| `123` label | 16pt | [KK] | P0 |
| `ABC` label | 15pt | [KK] | P0 |
| `#+=` label | 14pt | [KK] | P0 |
| Icon keys (shift, delete, globe, emoji) | SF Symbols at about **20pt Light**. Delete icon is Regular weight | [KK] | P0 |
| Letter case on caps | Lowercase caps by default, uppercase when shifted ("Show Lowercase Keys" accessibility setting, on by default) | [Apple]/[est] | P0 |

### 1.6 Colours

| Element | Light | Dark | Source |
|---|---|---|---|
| Keyboard background | `#D5D6DD` (rgb 0.835, 0.839, 0.867) | `#2C2C2C` | [KK] |
| Character key | `#FFFFFF` | `#6B6B6B` | [KK] |
| System key (shift, delete, 123, return-default) | `#ABB1BA` | `#474747` | [KK] |
| Character key pressed | turns system-key colour | turns system-key colour | [KK] |
| System key pressed | turns white | turns character-key colour | [KK] |
| Primary return key (non-default `returnKeyType`) | system blue `#007AFF` with white text | blue | [KK] |
| Primary return key pressed | white | grey | [KK] |
| Shift when active | Character-key colour with a filled black glyph | Character-key colour | [KK]/[est] |
| Label | black | white | [KK] |
| Host forces dark keyboard (`keyboardAppearance = .dark`) | dark palette even in light mode | — | [KK]/[Apple] |

- KeyboardKit has separate colour assets for "forced dark" (`#979797` key, `#757575` system key, `#6A6A6A` background). [KK] P1.
- iOS 26+ background is a translucent glass material that shows a tinted blur of the content behind it. "Reduce Transparency" makes it opaque. Extension views **cannot sample the host content behind them**, so use an opaque approximation (see [DF] "Inaccessible background of the system keyboard in iOS 26"). P1.

### 1.7 Landscape iPhone

- Pitch is 40pt and visible keys are 32pt high. The suggestion bar is about 38pt. Bottom-row widths are 9.5% for `123`/emoji and 19.5% for return. [KK] P0.
- Face ID landscape: the notch/Dynamic Island side gets safe-area padding, and the keyboard is inset horizontally by the safe area. Globe and mic go in the side safe-area margins. [est] P1.
- Old Plus models in landscape had extra edit keys (cut/copy/paste, arrows, undo). Modern iOS on Face ID devices does not. [est] P2.

### 1.8 iPad and the split keyboard

| Item | Value | Source | Pri |
|---|---|---|---|
| Pitch, iPad portrait (10 to 11 inch) | 64pt. Insets 6pt horizontal, 4pt vertical. Radius 5. Bottom keyboard inset 4pt | [KK] | P1 |
| Pitch, iPad landscape | 86pt. Insets 7pt horizontal, 6pt vertical. Radius 7 | [KK] | P1 |
| Pitch, 12.9/13-inch Pro | 69pt portrait (insets 4/4, radius 6). 88pt landscape (insets 7/5, radius 8) | [KK] | P2 |
| Layout | Row 1: q to p plus delete. Row 2: a to l plus return. Row 3: shift, z to m, `,!`, `.?`, shift. Row 4: `.?123`, globe, mic, space, `.?123`, dismiss-keyboard key | [est] | P1 |
| Large iPad Pro | Mac-like: number row, tab, caps lock, both shifts, `.?123`/emoji | [est] | P2 |
| Key flicks | Each key shows a grey secondary glyph (digit or symbol) above the letter. Flicking down types it | [est] (iOS 11+) | P2 |
| iPad landscape fonts | `ABC` and `123` 22pt, `#+=` 20pt | [KK] | P2 |
| Floating keyboard | Pinching in gives a phone-sized keyboard that supports QuickPath. Pinching out restores full size | [Apple] | P2 |
| Split | Touch and hold the keyboard key, then slide to Split, or drag apart with two fingers. Two thumb halves | [Apple] | P1 |
| Ghost keys on split | Invisible duplicate keys at the inner edge of each half (for example t/y, g/h, b/n). Tapping just inside the opposite half types the letter that sits across the gap | [est] | P1 |
| Split on iPhone Duo unfolded | Apple Support: "More → Split / More → Full". Half-keyboards under each thumb | [Apple]/9to5Mac | P0 for the Duo target |

---

## 2. Key interaction

| Interaction | What the user does → what happens | Timing / size | Pri |
|---|---|---|---|
| **Key highlight** | Touch down: the key changes to its pressed colour at once, with no fade in. Touch up: it reverts at once, or after about 50 to 100ms [est] | instant | P0 |
| **Key preview (callout)** | Touch down on a **character key** (letters, digits, symbols; not space, return, delete, shift, 123, emoji): a balloon pops up above the key showing a large glyph. Controlled by Settings › General › Keyboard › **Character Preview**. Not shown on iPad | appears on touch down, gone on touch up | P0 |
| Preview shape | The cap over the key is about 0.75 × key height, joined by smooth concave "shoulders" to a wider bubble above. Bubble is about key width + 2×(10 to 12pt), about 55pt tall minimum, with a 10pt bubble corner radius. Neck curve is about 8×15pt. Shadow is black 10% with radius 5. Hairline border is black 50% at 0.5pt. Glyph is about 34 to 44pt Light, bottom-aligned | [KK] radius 10, curve 8×15, min height 55, padding 2, shadow 10%/r5; glyph `.largeTitle` Light | P0 |
| Edge-key previews | For q/p (and a/l in some layouts) the bubble shifts or skews **inward** so it stays on screen. The neck connects off-centre | [est] | P1 |
| Top-row preview overflow | Top-row previews extend **above** the key area into the suggestion bar region. Extensions cannot draw outside their view [AX], so the suggestion bar must sit inside the extension view and the popups must overlay it | — | P0 |
| **Slide-retarget** | Finger slides from "g" to "h" before lifting: the highlight and preview move to "h", and lifting types "h". Character keys commit on **touch up** using the key under the finger | — | P0 |
| **Rollover / multi-touch** | Second finger touches down while the first is still down: the first key **commits immediately** and the second becomes pending. Unlimited fingers. No taps dropped, no reordering | — | P0 |
| Gap and margin hits | There are no dead zones. Every point in the key area maps to the nearest key, including gutters, row-2 side margins, and the shift-z gap | — | P0 |
| Hidden adaptive hit targets | iOS invisibly enlarges the hit regions of letters the language model predicts next. Visible key sizes never change | [est, widely reported] | P1 |
| **Long-press alternates** | Hold a character key about **0.4 to 0.5s**: the preview turns into a horizontal strip of alternates. The base letter appears under the finger, and the strip opens toward screen centre (keys on the right half open leftward). Slide horizontally to highlight (blue fill, white glyph). Vertical drift is tolerated, so selection keeps tracking x. Release types the highlighted item. Releasing far off the strip types the last highlighted item [est] | [KK] long-press 0.5s; [Apple] "touch and hold … slide … release" | P0 |
| Alternates (English US) | a: àáâäæãåā · c: çćč · e: èéêëēėę · i: îïíīįì · l: ł · n: ñń · o: ôöòóœøōõ · s: ßśš · u: ûüùúū · y: ÿ · z: žźż | [KK] (order as iOS on expansion; verify) | P0 |
| Symbol alternates | 0: ° · -: – — • · /: \ · $: ₽ ¥ € ¢ £ ₩ · &: § · ": „ " " « » · .: … · ?: ¿ · !: ¡ · ': ' ' \` · %: ‰ | [est] | P1 |
| Alternate cell size | About key width × key height each, up to 50×50pt max. Font is `.title3` (about 20pt). 6pt vertical text padding | [KK] | P1 |
| **Delete: tap** | Touch **down** deletes one grapheme cluster (emoji, flag and ZWJ sequences count as one) | instant | P0 |
| Delete: hold | After **about 0.5s**, repeats at **about 10 characters per second** (0.1s interval) | [KK] 0.5s / 0.1s | P0 |
| Delete: acceleration | After **about 3 to 4 seconds** of holding, switches to **whole words** per tick | [KK] >3s; Xojo forum "after 4 seconds… words" | P0 |
| Delete after swipe or suggestion | One tap deletes the whole swiped word (setting "Delete Slide-to-Type by Word") | [Apple] | P0 |
| Delete on a selection | Deletes the whole selection in one tap (host-side behaviour) | — | P1 |
| **Shift: single tap** | Acts on touch down. Next letter is uppercase, then shift auto-releases. Icon goes from `shift` (outline) to `shift.fill`, and the key background becomes the character-key colour | — | P0 |
| Shift: double tap | Two taps within **about 0.3 to 0.35s** turn on Caps Lock (icon `capslock.fill`, an arrow with an underline). Needs Settings "Enable Caps Lock" | [Apple]; [est] 0.3s (KK 0.2–0.5s) | P0 |
| Shift: tap while active | Turns it off. Also cancels an auto-cap | — | P0 |
| Shift: hold plus other finger | Holding shift and tapping letters with another finger types each letter uppercase. Shift returns to lowercase on release | [est] | P1 |
| **Shift press-slide** | Touch shift, slide onto a letter, release: types one uppercase letter, and shift reverts | [Apple] | P0 |
| **Auto-capitalisation** | Shift auto-engages:<br>• at the start of the field<br>• after `. ` `! ` `? ` (terminal punctuation plus space)<br>• after a newline<br>Respects the host's `autocapitalizationType` (none / words / sentences / allCharacters). Also capitalises standalone "i" → "I" and "i'm" → "I'm". Off via Settings "Auto-Capitalization" | [Apple]/[AX] | P0 |
| Auto-cap recompute | Re-evaluated after every insert or delete, cursor move, and text change (deleting back to the sentence start re-engages shift) | — | P0 |
| **Haptics** | Settings › Sounds & Haptics › Keyboard Feedback › **Haptic** (iOS 16+). A light, sharp tick on **touch down** of every key. Each delete repeat ticks. Trackpad activation gives a distinct tick | [Apple]; [est] details | P0 |
| **Click sounds** | Settings › Keyboard Feedback › **Sound**. Three system sounds:<br>• **1104** for characters<br>• **1155** for delete<br>• **1156** for modifiers (shift, 123/ABC, globe, emoji, return)<br>Space and return use the deeper modifier-style click on modern iOS [est]; KK maps space to 1104. Plays on touch down. Muted by the ring/silent switch | [KK] IDs | P1 |
| Extension sound API | Use `UIDevice.current.playInputClick()` (requires the view to adopt `UIInputViewAudioFeedback`) **plus Full Access**, or `AudioServicesPlaySystemSound`. Both are silent without Full Access | [AX] | P1 |

---

## 3. The "123" key behaviours

| Interaction | Behaviour | Pri |
|---|---|---|
| **Tap 123** | Switches to the numbers page on **touch down**. The label becomes `ABC` | P0 |
| Numbers page | Row 1: `1 2 3 4 5 6 7 8 9 0`<br>Row 2: `- / : ; ( ) $ & @ "`<br>Row 3: `#+=` · `. , ? ! '` · delete<br>Row 4: `ABC` · (emoji) · space · return<br>`$` is locale-dependent | P0 |
| Symbols page (`#+=`) | Row 1: `[ ] { } # % ^ * + =`<br>Row 2: `_ \ \| ~ < > € £ ¥ •`<br>Row 3: `123` · `. , ? ! '` · delete | P0 |
| **Press-and-slide** | Hold `123`, slide onto `5`, release: types "5" and **returns to letters**. Works for any key on the numbers page. The page appears on touch down, so the finger can travel. Same on `#+=` → symbol, then back to letters | P0 |
| Shift press-and-slide | See section 2 | P0 |
| **Auto-return after space** | On the numbers/symbols page, after typing at least one character from that page, a **space** switches back to letters. Annoying for "1 2 3", but it is Apple's behaviour (Apple Community thread) | P0 |
| Auto-return after apostrophe | Typing `'` on the numbers page **returns to letters immediately** (for "don't", "it's") | P0 |
| Other punctuation | `. , ? ! - /` etc. keep you on the numbers page [est] | P1 |
| Return on numbers page | Inserts a newline (or the action) and returns to letters [est] | P2 |
| Double-tap 123 | No caps-lock style lock. You stay on the page until space or `'` [est] | P2 |
| Long-press digits | Digits with alternates (0 → °). Others have none on US English | P2 |
| Field-driven start page | `numbersAndPunctuation` fields open on the numbers page and stay there (no auto-return) [est] | P1 |

---

## 4. Space bar

| Interaction | Behaviour | Timing | Pri |
|---|---|---|---|
| **Tap space** | Inserts " " on touch **up** (a long-press would turn it into the trackpad). Commits any pending autocorrect | — | P0 |
| **Double-space period** | Settings › Keyboard › **"." Shortcut**. Typing space, space quickly after a word replaces `word␣` with `word.␣` and engages auto-cap. Does not fire if the character before the first space is whitespace, terminal punctuation, or the field is empty. Fires after letters, digits, `)` `"` and emoji [est] | inter-tap gap: system about 0.3 to 0.5s [est]; KK allows 3s | P0 |
| **Space-bar trackpad** | Touch and hold space with one finger until the keyboard turns light grey [Apple]:<br>• key labels fade out (blank keys)<br>• a haptic tick plays [est]<br>• the cursor then follows the finger in **2D** (vertical moves across lines), with a relative mapping and momentum-free motion | activation about 0.4 to 0.5s [est] | P0 |
| Trackpad: select | While in trackpad mode, add a second finger (touch and hold anywhere on the keyboard). Moving the first finger extends a **selection** [Apple] | — | P1 |
| Trackpad: exit | Lift the finger. Labels fade back in about 0.2s [est] | — | P0 |
| Trackpad: hold elsewhere | Long-pressing a blank keyboard area (not space) also enters trackpad mode on 3D Touch devices. Space only on others | — | P2 |
| Sensitivity | Roughly one character per 5 to 8pt horizontal [est]. KK: low 10, medium 5, high 2 pt/char. KK ignores drags with more than 50pt vertical travel because extensions cannot move vertically | [KK] | P0 |
| Space after suggestion or swipe | Accepting a suggestion or swiping a word inserts the word plus a space automatically | — | P0 |
| **Smart space removal** | When the trailing space was auto-inserted (after a suggestion or swiped word), typing `. , ? ! : ;` removes that space and attaches the punctuation (`hello ,` → `hello,`). A following swiped word re-adds the separating space [est] | — | P0 |
| Inline completion acceptance | With an inline gray prediction showing, tapping space **accepts** it. See section 5 | — | P1 (system only) |
| Space label | "space" (localised), 16pt. iOS 17+ may briefly show the current language name on a multilingual layout switch [est] | — | P2 |

---

## 5. Autocorrect, predictions and text features

| Feature | Behaviour | Pri |
|---|---|---|
| **When autocorrect fires** | On commit: space, punctuation (`. , ? ! : ;` and closing quote or paren), or return. Never while still typing a word. Accept a correction by entering space, punctuation or return [Apple] | P0 |
| **Suggestion bar: 3 slots, typing a word** | If a correction is pending:<br>• **left** = literal typed word **in quotes** (`"teh"`); tap to keep it as typed [Apple]<br>• **middle** = the autocorrect candidate, which space applies<br>• **right** = the next alternative<br>If no correction is pending: three completions, with the most likely in the middle [est]. Tapping inserts the word plus a space | P0 |
| Suggestion bar after a space | Shows **next-word predictions** (3) [Apple] | P0 |
| Suggestion bar: emoji | An emoji can appear as a candidate for words with an emoji meaning ("pizza" → 🍕). Tapping it **replaces** the word with the emoji [Apple]/[est] | P1 |
| Contextual info | "I'm at" → offers current location; "My number is" → offers phone number. **System only** (no extension API) [Apple] | P2 |
| Reject a correction | Tap the quoted literal, or tap the "x" on the correction bubble (when predictive is off) [Apple] | P0 |
| Rejection learning | After rejecting the same correction several times, the iPhone stops offering it [Apple]. iOS 17+: a reverted word is **not auto-corrected again** but may still get a red underline [MS] | P1 |
| **Revert via backspace** | Right after an autocorrection, backspace over the auto-inserted space puts the original typed word back in the suggestion bar (quoted) with the alternatives. Tapping it reverts [est] | P0 |
| **Blue underline (iOS 17+)** | Every auto-corrected word gets a **temporary light-blue underline** [MS]/[MR]. Tapping the word shows a popup with the **original word** plus other candidates; tap to revert. The underline fades once you keep typing (after a few words or at the end of the sentence) [est]. **Host-rendered. An extension cannot draw on the text** | P1 (no direct parity) |
| **Inline predictions (iOS 17+)** | A gray completion appears after the caret (word or multi-word, for example "didn" → "'t"). **Space accepts.** Keep typing to reject. To undo, press delete, then tap the word you were typing [Apple]. Toggle "Show Predictions Inline". Only in native text views [MS]. **Not available to extensions**: `setMarkedText` shows underlined marked text, not gray ghost text | P1 (workaround in section 9) |
| Transformer language model | iOS 17+ uses an on-device transformer for autocorrect and prediction. It corrects less aggressively for slang and acronyms and personalises over time [MR]. English, Spanish and French first [MS] | P0 for quality, no API |
| Sentence-level / grammar | After a sentence is finished, misused words are highlighted; tapping shows fixes; some are corrected automatically. Covers affect/effect, then/than, their/there/they're, to/too/two, your/you're, its/it's [MR]. iOS 26.4 "improved typing accuracy for rapid typers" [MR]. iOS 27 "alternative words" feature was rumoured but is unconfirmed | P1 |
| Corrects previous word | The model can revise the **previous** word once the next word gives context ("I ate a pear of" → "pair of") [est] | P1 |
| QuickPath interaction | The new iOS 17 suggestions do not apply to swiped words [MS] | P2 |
| **Contractions** | dont → don't, cant → can't, wont → won't, im → I'm, ive → I've, youre → you're, isnt → isn't, didnt → didn't, thats → that's, Ill/id stay ambiguous (offered, not forced) [est] | P0 |
| **Auto-capitalise "i"** | Standalone `i` (also `i'm`, `i'd`, `i'll`, `i've`) becomes uppercase on commit [est] | P0 |
| Proper nouns | Names from Contacts and learned words get capitalised (system lexicon). Extensions get contact names via `UILexicon` [AX] | P1 |
| Spell-check underline | Red dotted underline on misspellings is drawn by the **host text view** (Check Spelling setting), not the keyboard | n/a |
| **Smart Punctuation** | Setting "Smart Punctuation":<br>• `"` and `'` become curly quotes (" " ' '), with direction from context: opening after whitespace or start, closing otherwise. The apostrophe inside words is `'`<br>• `--` becomes `—` (em dash)<br>The host applies this for `smartQuotesType` / `smartDashesType`. Extensions insert raw characters and the host may convert them [est] | P1 |
| **Text replacements** | Settings › Keyboard › Text Replacement (for example "omw" → "On my way!"). The expansion appears in the suggestion bar and is applied on space. Extensions can read these pairs via `UILexicon` (`requestSupplementaryLexicon`) [AX] | P1 |
| Multilingual typing | iOS 17+: type in up to 3 languages on one layout without switching, with predictions for each [est]. iOS 27 adds automatic punctuation on multilingual keyboards (9to5Mac) | P2 |
| Predictive off | Settings "Predictive Text" off hides the bar and inline predictions. Autocorrect can still show corrections [Apple] | P1 |
| Secure / OTP | `oneTimeCode` fields show "From Messages/Mail" codes in the bar. Password AutoFill key. **System keyboard only** | P2 |

---

## 6. Swipe typing (QuickPath / "Slide to Type")

| Aspect | Behaviour | Pri |
|---|---|---|
| Enable | Settings › Keyboard › **Slide to Type**. Related toggle: **Delete Slide-to-Type by Word** [Apple] | P0 |
| Gesture start | Touch down on a **letter** key, then move. Once travel exceeds about a key width before lift-off (about 15 to 25pt [est]), the touch becomes a swipe: the preview is cancelled and nothing is typed until lift | P0 |
| Tap vs swipe | Short or small movement (inside the key, or a slide-retarget to the adjacent key with no further path) is a tap. A path covering two or more keys plus enough length or curvature is a swipe. A swipe starting on a system key (shift, 123, delete, space) is never QuickPath | P0 |
| Trail | A thin (about 4 to 6pt) translucent ribbon, white or bluish in light mode, follows the finger. The tail fades and tapers over about 0.2 to 0.4s. Removed on lift [est] | P1 |
| Commit | On lift, the best word is inserted. A separating space is auto-inserted **before** the word if the previous character is not whitespace or opening punctuation, and a trailing space follows [est] | P0 |
| Alternatives | The suggestion bar shows **alternatives to the swiped word**, not next-word predictions [Apple/Macworld]. Tapping one replaces the swiped word | P0 |
| Delete after swipe | Deletes the **entire swiped word** in one tap (with the setting on) [Apple] | P0 |
| Capitalisation | Respects auto-cap (first word of a sentence), one-shot shift (capitalises the first letter) and caps lock (ALL CAPS). Shift resets after the word [est] | P0 |
| Mixing with taps | You can switch between tapping and sliding mid-sentence [Apple]. A tapped word after a swiped word needs no special handling | P0 |
| Punctuation after swipe | `. , ? !` remove the auto trailing space (see section 4) | P0 |
| Hesitation | Pausing mid-path does not commit; only lift does. Accuracy degrades if you pause [Macworld] | P2 |
| Languages | Not available for all languages [Apple]. iOS 27 adds Vietnamese VNI | P2 |
| iPad | Only on the floating (small) keyboard [MR] | P2 |
| Extension note | No system API. You need your own decoder (lexicon plus path model). Watch memory (section 9) | — |

---

## 7. Emoji keyboard

| Aspect | Behaviour | Pri |
|---|---|---|
| Open | Tap the **emoji key** (smiley in the chin, or in the bottom row with several keyboards). With only English plus Emoji, the chin shows the emoji face; otherwise the globe | P0 |
| Globe tap | Cycles to the next enabled keyboard | P0 |
| **Globe or emoji long-press** | Opens a menu listing all enabled keyboards (slide to choose, release), plus **Keyboard Settings…** and the three one-handed layout icons [Apple]. Extensions: call `handleInputModeList(from:with:)` on your globe key to get the system menu (iOS 10+) | P0 |
| Layout | A horizontally scrolling grid, **5 rows on iPhone portrait**, columns flowing left to right across **all categories continuously** (one long strip, not pages). Emoji glyph about 32 to 33pt in a cell about 40 to 44pt [KK: rows 5, item 40, font 33, hSpacing 10, vSpacing 6] | P0 |
| Section header | Small caps grey label at the top-left ("SMILEYS & PEOPLE"), about 12pt semibold, sticky while scrolling within the category [KK 12pt] | P1 |
| Bottom bar | `ABC` (returns to letters, 14pt [KK]) on the left. Category icons in the middle. **Delete** on the right (deletes the last emoji or character). The selected category gets a circular grey highlight [KK primary 10%] | P0 |
| Category order | Frequently Used (clock) · Smileys & People · Animals & Nature · Food & Drink · Activity · Travel & Places · Objects · Symbols · Flags. iOS 17+ adds a **Stickers**/Memoji strip at the start [MR] | P0 |
| Tap a category icon | Jumps the strip to that category's first column. Dragging along the icon bar scrubs categories [est] | P1 |
| Frequently Used / Recents | Ranked by frequency and recency, about 30 slots [est]. Updated on insert. Persists across sessions | P0 |
| **Skin tones** | Long-press an emoji that supports skin tones (about 0.4s) to show a popup with **6 options** (yellow default plus 5 Fitzpatrick tones). Multi-person emoji (🤝, 👫, 💏) get a **two-column picker** to choose each person's tone. Slide and release to pick | P0 |
| Remembered tone | The chosen tone becomes that emoji's default on its grid cell and in Recents [est] | P1 |
| **Search** | A "Search Emoji" field at the top of the emoji keyboard (iPhone, iOS 14+). Tapping it shows the letter keyboard plus one horizontal results row. Typing filters by keyword. Tapping a result inserts it into the host and keeps search open. iOS 18+: "Describe an Emoji", with Genmoji creation when there are no results (on Apple Intelligence devices) | P1 |
| Scrolling | Native momentum scrolling with no paging snap [est]. 120Hz on ProMotion | P0 |
| Word → emoji | The suggestion bar offers an emoji for the current word (section 5) | P1 |
| Emoji replacement | In Messages, after typing, tapping the emoji key highlights replaceable words in orange; tapping one swaps it. **System only** | P2 |
| Emoji preview | Touch down on an emoji shows a pressed highlight (rounded grey square); there is no balloon [est] | P1 |
| Memory | About 3,800+ emoji. Rendering them all as `UILabel`s or images can blow the extension budget. Use a recycled collection view, lazy glyph drawing, a small text-layer cache, and no pre-rendered PNG atlas in memory | P0 (crash risk) |
| Version coverage | Show only emoji supported by the device's iOS version (Unicode 15.1 on iOS 17.4+, 16.0 on iOS 18.4 / 26.x, with additions in 26.4). Hide unsupported glyphs, which render as tofu [est] | P1 |

---

## 8. Other behaviours

| Feature | Behaviour | Pri |
|---|---|---|
| **Dictation mic** | Chin right (Face ID) or bottom row (Touch ID). Tap to start dictation. Since iOS 16 the keyboard **stays up** during dictation, so you can type while dictating. The cursor glows (iOS 17). Toggle in Settings › Keyboard › Enable Dictation. On third-party keyboards, the system chin mic **switches to the system keyboard's dictation** | P0 for this app |
| Extension dictation | `[AX]`: extensions have **no microphone access**. Workarounds: record in the containing app (open the app, then return), or use your own server pipeline with the app as host | P0 for this app |
| **One-handed keyboard** | Long-press globe/emoji, then pick the left or right icon. The keyboard narrows by about 15% [est] and docks to that side. A **chevron** in the empty strip restores full width (tap the edge) [Apple]. On Duo, closed portrait only [Apple]. Extensions get no API or state for this, so implement your own mode | P1 |
| Dismiss / hide | iPhone has no dismiss key; the host dismisses (scroll-to-dismiss, Return in single-line fields). iPad shows a dismiss key. Extension: `dismissKeyboard()` exists for your own button | P2 |
| Caret navigation | Space trackpad (section 4). Long-press in the text, or drag the caret, is host-side. Extensions can only move horizontally: `adjustTextPosition(byCharacterOffset:)` | P0 |
| Undo / redo | Shake to Undo, three-finger swipe left/right, three-finger double-tap, and the undo key in the iPad shortcut bar. All **host-side**. Extensions cannot reach the host `UndoManager` | P2 |
| Copy / paste | Three-finger pinch in/out (host). Paste from the keyboard (for example clipboard chips) needs **Full Access** for `UIPasteboard` [AX] | P2 |
| Return key labels (`returnKeyType`) | default "return" (grey system key, or a ↵ glyph on some iOS 26 layouts [est]) · go "go" · google/yahoo/search "search" · join "join" · next "next" · route "route" · send "send" · done "done" · emergencyCall "Emergency Call" · continue "continue". **Non-default types are blue** with white text [KK]/[est]. Labels are localised | P0 |
| `enablesReturnKeyAutomatically` | Return is greyed out and disabled while the field is empty. Read `textDocumentProxy.enablesReturnKeyAutomatically` and `hasText` | P1 |
| Keyboard types | See table 8.1 | P0/P1 |
| **VoiceOver** | Keys announce their label: "q", "capital Q", "shift", "delete", "space", "return", "more, numbers" (123), "more, letters" (ABC), "next keyboard", "emoji". Typing modes are Standard (double-tap), **Touch typing** (lift to type) and Direct Touch. The inserted character is spoken. Extensions should set `accessibilityTraits = [.keyboardKey]` on keys and `.allowsDirectInteraction` on the key area, with labels matching Apple's | P1 |
| Bold Text | System key labels go **bold** (`UIAccessibility.isBoldTextEnabled`, trait `legibilityWeight == .bold`) | P1 |
| Larger Text (Dynamic Type) | The system keyboard **does not** scale its keys or labels with Dynamic Type. Keep fixed sizes [est]. The suggestion bar also does not scale | P1 |
| Increase Contrast | Darker system keys and key borders, and a more opaque background | P2 |
| Reduce Transparency | The iOS 26 glass background becomes opaque | P2 |
| Reduce Motion | Key previews still appear. Mode transitions (trackpad fade, emoji open) cross-fade instead of slide [est] | P2 |
| Show Lowercase Keys | Settings › Accessibility › Keyboards. When off, caps always show uppercase | P1 |
| Dark mode | Follows the system style and the host's `keyboardAppearance` (`.dark` forces dark). From iOS 27.3 the keyboard's window turns dark for it, and the keys follow the window; before that Aere reads `textDocumentProxy.keyboardAppearance` | P0 |
| Full Access (RequestsOpenAccess) | Without it, the extension has: no network, no shared App Group container writes, no pasteboard, no `playInputClick`/sounds, no haptics (`UIFeedbackGenerator` is silent in practice [est]), no location or contacts. `UILexicon` still works [AX] | P0 |

### 8.1 Keyboard types and their special keys

| `UIKeyboardType` | System behaviour | Custom keyboard gets it? | Pri |
|---|---|---|---|
| default / asciiCapable | Letters layout | yes | P0 |
| numbersAndPunctuation | Opens on the numbers page and stays there | yes | P1 |
| URL | Bottom row replaces part of space with `.` `/` and a **`.com`** key. Long-press `.com` gives `.net` `.org` `.edu` `.us` and country variants. Return label "go". Safari's own address bar uses `[123][space][.][go]` (KK adds "." when return is go) [est] | yes | P1 |
| emailAddress | Bottom row `123 · space (narrow) · @ · . · return` [KK]. Long-press `.` → `.com` etc. [est] | yes | P1 |
| twitter | `123 · space · @ · # · return` | yes | P2 |
| webSearch | `123 · space · . · search/go` (blue) | yes | P2 |
| numberPad | 3×4 grid: 1-9, then blank, 0, delete. Letters under the digits (ABC, DEF…) | **yes**, you must provide it | P1 |
| decimalPad | numberPad with the locale decimal separator bottom-left | yes | P1 |
| asciiCapableNumberPad | ASCII digits only | yes | P2 |
| phonePad / namePhonePad | `+ * #` pad | **no, the system keyboard is forced** [AX] | — |
| Secure text (`isSecureTextEntry`) | Password fields | **no, the system keyboard is forced** [AX] | — |

---

## 9. Constraints that block parity, and workarounds

| Constraint | Effect | Workaround | Pri |
|---|---|---|---|
| **Memory limit** (unpublished) | Jetsam kills the extension and the system keyboard replaces it. Reports vary: 30MB (iOS 8 era), commonly about 48 to 70MB on modern iOS, with anecdotes up to 120MB on iOS 17+ [DF/StackOverflow] | Check the jetsam/`EXC_RESOURCE` `limit=` value on target devices.<br>• Memory-map the lexicon and decoder files (clean pages)<br>• Load models lazily<br>• Keep one key view layer tree<br>• Recycle emoji cells; no image atlases<br>• Avoid heavy SwiftUI hierarchies<br>• Cap undo and telemetry buffers | P0 |
| Cold launch latency | The system keyboard is instant; extensions spawn a process | Draw the first frame with a static layout. Defer lexicon and model load until after `viewDidAppear` | P0 |
| **Height assignment / flicker** | The system resizes the extension view several times on launch (0 → 956 → 452 → final) on iOS 17 to 26.2. Reportedly fixed in iOS 27 [DF] | Explicit height constraint on `view` (priority 999). Set it in `viewWillAppear`. Base height on width class, not aspect ratio (section 1.4) | P0 |
| **iPhone Duo specifics** | • `needsInputModeSwitchKey` reportedly always `false`<br>• reserved-regions API and hinge detection reportedly broken in keyboard extensions during the 27.x betas<br>• system globe/dictation are sometimes drawn **over** a full-width custom keyboard, sometimes beside a squeezed one [DF] | Respect horizontal safe-area insets. Keep the bottom-row extremes free of critical keys when the system overlays globe/mic. Re-test each 27.x build. File and track FB24979539 / FB25073949 | P0 |
| No access to Apple's language model | No autocorrect, prediction, transformer, grammar or multi-word correction, no learned-word dictionary, no per-user learning | Ship your own n-gram or small quantized model (memory-mapped). Learn from accepted text in the extension container (with Full Access, sync via App Group). `UITextChecker` gives basic spell-check candidates (available in extensions) | P0 |
| No inline gray predictions | The keyboard cannot style host text | Show completions in the suggestion bar middle slot, and accept with a space only if the user enables it. `setMarkedText` gives an underlined provisional word (good for swipe previews; risky in some hosts) | P1 |
| No blue revert underline | The keyboard cannot draw on host text | After autocorrect, show the original word in the bar's left slot (quoted) until the next word. Backspace right after a correction reverts | P1 |
| Text context limits | `documentContextBeforeInput` and `AfterInput` are truncated (often only the current paragraph or a few hundred characters) and can be `nil` in some hosts (web views) | Keep a shadow buffer of what you inserted. Tolerate `nil`. Re-sync on `textDidChange` | P0 |
| Caret movement | Horizontal by character only (`adjustTextPosition`). No vertical moves, no selection. Emoji or composed characters may need multiple offsets [KK] | Horizontal-only trackpad, with offsets measured in grapheme units of the context | P1 |
| No text selection, edit menu, undo | — | Optional own "select word / delete word" gestures. Own undo for the last autocorrect only | P2 |
| Secure fields, phonePad, namePhonePad | The system keyboard is forced | None (expected) | — |
| Host can ban custom keyboards | `shouldAllowExtensionPointIdentifier` returns false (banking or HIPAA apps) | None | — |
| Cannot draw above the view | Top-row previews would be clipped [AX] | Keep the suggestion bar inside the extension view and draw previews over it | P0 |
| Sounds and haptics | Need Full Access | Prompt for Full Access with a clear rationale. Degrade silently | P1 |
| No mic in extensions | No in-keyboard dictation [AX] | Hand off to the containing app (an App Group plus a URL bounce through the responder chain is fragile and App Review-sensitive), or rely on the system chin mic | P0 for this app |
| No system settings access | Cannot read Auto-Cap, Caps Lock, "." Shortcut, Character Preview, Slide to Type, or Keyboard Feedback toggles [AX] | Mirror them in your own settings, defaulting to Apple's defaults (all on) | P1 |
| No enabled-keyboard list | — | `handleInputModeList(from:with:)` for the globe long-press menu | P1 |
| AutoFill / OTP / contacts autofill | System only | None | P2 |
| Genmoji, stickers, Memoji, Writing Tools | System only | None (offer Unicode emoji only) | P2 |
| Liquid Glass backdrop | Cannot sample host pixels behind the keyboard [DF] | Opaque colours matched to the system's average appearance per mode | P1 |

---

## 10. Prioritised acceptance checklist

### P0

- [ ] In portrait on a 375 to 393pt iPhone, the letter row pitch is 54pt: key faces 42pt tall, 6pt horizontal gutters, 12pt vertical gutters.
- [ ] In portrait on a 428 to 440pt iPhone, the row pitch is 56pt and key faces are 45pt tall.
- [ ] In landscape on any iPhone, the row pitch is 40pt and key faces are 32pt tall.
- [ ] Total keyboard height in portrait is within ±4pt of the system keyboard on the same device: about 336pt on 390/393, about 346pt on Max, about 260pt on SE, including a 44 to 45pt suggestion bar.
- [ ] Widening the keyboard from 375 to 466pt (Duo closed) increases its height by no more than the 54 → 56 pitch step (8pt).
- [ ] Unfolded Duo (900+pt wide) has a keyboard no taller than the system keyboard on the same posture: no proportional height scaling, key width capped, or split mode.
- [ ] Extension height is pinned explicitly and shows no visible resize flicker on first appearance.
- [ ] Row 2 is centred with half-key margins, and tapping in the margin left of "a" types "a" (likewise right of "l").
- [ ] Shift and delete are each 13% of the width. Taps in the shift–z and m–delete gaps hit the nearer key.
- [ ] No point inside the key area is a dead zone: every tap produces a key.
- [ ] Bottom row on a Face ID iPhone shows `123 · space · return` (plus emoji when several keyboards are enabled). `123` is 12.3% and return is 25% of the width.
- [ ] No duplicate globe key is drawn when `needsInputModeSwitchKey` is false.
- [ ] Key corner radius matches the OS: 5pt on iOS 18 and earlier, the measured Liquid Glass radius on iOS 26+.
- [ ] Light mode: background #D5D6DD, character keys white, system keys #ABB1BA, 1pt shadow at 30% black.
- [ ] Dark mode: background #2C2C2C, character keys #6B6B6B, system keys #474747.
- [ ] A host with `keyboardAppearance = .dark` gets the dark palette even in light system mode.
- [ ] Lowercase letter labels are 26pt Light. Uppercase labels are 23pt Regular. `space`/`return`/`123` labels are 16pt.
- [ ] Touching a letter key shows a balloon preview above it within one frame. It disappears on lift. No preview appears for space, return, shift, delete or 123.
- [ ] Top-row previews are fully visible: drawn over the suggestion bar, not clipped.
- [ ] Sliding from "g" to "h" before lifting types "h", with the preview following.
- [ ] Two fast overlapping taps "t" then "h" always produce "th" in order, with none dropped. Five-finger rollover types all five.
- [ ] Holding "e" for 0.5s shows the alternates strip. Sliding to "é" and releasing types "é".
- [ ] Alternates strips for keys on the right half open leftward and stay on screen.
- [ ] Tapping delete removes exactly one grapheme (👨‍👩‍👧 counts as one) on touch down.
- [ ] Holding delete starts repeating after about 0.5s at about 10 characters/s. After about 3 to 4s it deletes whole words.
- [ ] Tapping shift makes only the next letter uppercase, then shift releases.
- [ ] Double-tapping shift within about 0.3s turns on caps lock (capslock icon) until shift is tapped again.
- [ ] Touching shift, sliding to "a" and releasing types "A" and returns to lowercase.
- [ ] Shift auto-engages at field start, after ". ", "! ", "? " and after a newline, honouring the field's `autocapitalizationType`.
- [ ] Deleting back to the start of a sentence re-engages auto-shift.
- [ ] Tapping 123 switches to the numbers page on touch down. The key then reads "ABC".
- [ ] Holding 123, sliding to "5" and releasing types "5" and returns to the letters page.
- [ ] Holding 123, sliding to "#+=" and then to "%" types "%" and returns to letters.
- [ ] On the numbers page, typing "5" then space returns to the letters page.
- [ ] On the numbers page, typing "'" returns to the letters page immediately.
- [ ] Typing "." or "," on the numbers page stays on the numbers page.
- [ ] The numbers page shows exactly `1–0 / - / : ; ( ) $ & @ " / #+= . , ? ! '`. The symbols page shows `[ ] { } # % ^ * + = / _ \ | ~ < > € £ ¥ •`.
- [ ] Double-tapping space after a word replaces "word␣" with "word.␣" and engages shift. It does nothing after punctuation or at field start.
- [ ] Long-pressing space for about 0.5s blanks the key labels, plays a haptic (with Full Access), and dragging then moves the cursor about one character per 5 to 8pt.
- [ ] Lifting from trackpad mode restores the labels and types no space.
- [ ] Tapping a suggestion inserts the word plus one space.
- [ ] A following "," or "." removes that auto-space ("hello," not "hello ,").
- [ ] Autocorrect applies only on space, punctuation or return, never mid-word.
- [ ] While a correction is pending, the bar shows `"typed"` on the left, the correction in the middle and an alternative on the right. Tapping the left slot keeps the typed word.
- [ ] After a space with no current word, the bar shows three next-word predictions.
- [ ] Backspacing immediately after an autocorrection offers the original word, and tapping it reverts.
- [ ] Typing "dont " yields "don't ", "im " yields "I'm ", and a standalone "i " yields "I ".
- [ ] Swiping across h-e-l-l-o and lifting inserts "hello " with no stray characters and no key previews during the swipe.
- [ ] A swipe that starts on shift, 123, delete or space never triggers swipe typing.
- [ ] A second swiped word is automatically separated from the first by exactly one space.
- [ ] After a swiped word, one delete tap removes the whole word.
- [ ] After a swipe, the suggestion bar shows alternatives to the swiped word, and tapping one replaces it.
- [ ] Swiping at a sentence start produces a capitalised word. With caps lock on, it produces ALL CAPS.
- [ ] Tapping the emoji key opens the emoji keyboard: 5 rows, continuous horizontal scroll, ABC bottom-left, delete bottom-right.
- [ ] Category tabs follow Apple's order. Tapping a tab jumps to that category.
- [ ] Inserted emoji appear in Frequently Used, persisted across launches.
- [ ] Long-pressing 👍 shows the 6-tone picker. Picking a tone inserts it and makes it that emoji's default.
- [ ] Scrolling the entire emoji strip on a device stays under the measured memory limit, with no jetsam kill.
- [ ] Long-pressing the globe key shows the system input-mode list (`handleInputModeList`).
- [ ] The return key label and colour match `returnKeyType`: "return" grey, and "go/search/send/done/next/join/route/continue" blue.
- [ ] The extension's memory high-water mark during a 10-minute typing session stays below 80% of the measured device limit.
- [ ] The first frame is visible within about 150ms of the extension view appearing, with no blank flash.
- [ ] Dictation entry point: tapping the mic always gives a working dictation path (system chin mic or in-app hand-off) with no dead button.

### P1

- [ ] On iOS 26+ key faces match a system screenshot within 1pt in height and corner radius.
- [ ] Delete glyph uses Regular weight. Other icons use Light at about 20pt.
- [ ] Key preview balloon has a 10pt bubble radius, a concave neck, a 10% black shadow (radius 5) and a hairline border, and it shifts inward for q and p.
- [ ] Glyphs `- / : ; @ ( )` on the numbers page use Apple's baseline offsets (3 and 4pt).
- [ ] Holding shift with one finger while tapping letters with another types each letter uppercase.
- [ ] Symbol long-presses work: "-" gives – — •, "$" gives € £ ¥ ¢ ₩ ₽, "." gives …, "?" gives ¿, "!" gives ¡, and the quote keys give curly variants.
- [ ] Haptic tick on touch down for every key when Keyboard Feedback › Haptic is on (with Full Access). One tick per delete repeat.
- [ ] Click sounds (with Full Access) use 1104 for characters, 1155 for delete and 1156 for modifiers.
- [ ] Hit regions of predicted next letters are invisibly enlarged by a few points, and visible key sizes never change.
- [ ] `numbersAndPunctuation` fields open on the numbers page and do not auto-return.
- [ ] `emailAddress` fields show `@` and `.` beside a narrowed space. `URL` fields show `/`, `.` and `.com`, and long-pressing `.com` gives domain variants.
- [ ] `numberPad` and `decimalPad` fields show a 3×4 digit grid with delete, and the locale decimal separator where relevant.
- [ ] Return is disabled and greyed out while the field is empty when `enablesReturnKeyAutomatically` is true.
- [ ] Suggestion bar offers an emoji for emoji-mappable words, and tapping it replaces the word.
- [ ] Rejecting the same correction 3 times stops it from being auto-applied again.
- [ ] Previous-word revision: when the next word disambiguates ("pear of"), the bar or autocorrect fixes the previous word.
- [ ] Text Replacement shortcuts from `UILexicon` expand on space and appear in the bar.
- [ ] Contact names from `UILexicon` are never autocorrected and are capitalised.
- [ ] Middle-slot completion can optionally be accepted with space, as a substitute for inline predictions.
- [ ] Swipe trail renders a tapered, fading ribbon following the finger at 120Hz on ProMotion devices.
- [ ] Emoji category header label is sticky at the top-left while scrolling within a category.
- [ ] Emoji search: typing "heart" filters results in a row, and tapping one inserts it.
- [ ] Multi-person emoji (🤝) shows a two-person tone picker.
- [ ] Unsupported emoji for the running iOS version are hidden: no tofu boxes.
- [ ] One-handed mode docks the keyboard left or right with a chevron to restore it. On Duo, only when closed in portrait.
- [ ] Split mode on Duo unfolded: two thumb halves, with invisible ghost keys at the inner edges (t/y, g/h, b/n).
- [ ] Duo: the keyboard respects side safe-area insets, and no keys sit under the system-drawn globe/mic.
- [ ] Trackpad with a second finger switches to selection, or is documented as unsupported (extension limit).
- [ ] VoiceOver announces keys with Apple's labels, supports Touch typing (`.allowsDirectInteraction`), and speaks the inserted character.
- [ ] Bold Text makes all key labels bold.
- [ ] Dynamic Type changes do not resize keys.
- [ ] "Show Lowercase Keys" off makes caps always uppercase (own setting mirror).
- [ ] Settings mirror exists for Auto-Cap, Caps Lock, "." Shortcut, Character Preview, Slide to Type, Delete-by-Word, Predictive, Sound and Haptic, all defaulting to on.
- [ ] Liquid Glass look is approximated with opaque colours, and Reduce Transparency uses opaque colours.
- [ ] Landscape bottom row: `123`/emoji at 9.5% and return at 19.5%, keys inset by the safe area on Face ID devices.

### P2

- [ ] iPad layout: 64pt pitch in portrait and 86pt in landscape, with return on row 2, dual shift, `.?123` and a dismiss key.
- [ ] iPad key flicks: a grey secondary glyph on each key, and flicking down types it.
- [ ] iPad floating keyboard (pinch in) uses the phone layout and supports swipe.
- [ ] `twitter` keyboard shows `@` and `#`. `webSearch` shows `.` and a blue "search"/"go".
- [ ] Return on the numbers page returns to letters.
- [ ] Space label briefly shows the active language after a language switch.
- [ ] Emoji category bar supports drag-scrubbing across icons.
- [ ] Undo of the last autocorrect via own gesture or bar slot.
- [ ] Paste chip in the suggestion bar (with Full Access).
- [ ] Increase Contrast darkens system keys and adds key borders.
- [ ] Reduce Motion cross-fades mode transitions.
- [ ] Multilingual typing (two languages on one layout) with per-language predictions.

---

## Sources

- Apple Support, Type with the onscreen keyboard on iPhone (accents, Shift slide, caps lock, "." shortcut, slide to type, one-handed layouts, iPhone Duo split via More button, Keyboard Feedback): https://support.apple.com/guide/iphone/type-with-the-onscreen-keyboard-iph3c50f96e/ios
- Apple Support, Use predictive text on iPhone (inline predictions accepted with Space, quoted original word, reject "x", learning after repeated rejections): https://support.apple.com/guide/iphone/use-predictive-text-iphd4ea90231/ios
- Apple Support, iPad split keyboard: https://support.apple.com/en-al/guide/ipad/ipad997da62f/ios and https://support.apple.com/HT207521
- Apple, App Extension Programming Guide, Custom Keyboard (secure, phone pad, no selection, no artwork above the view, no mic, Open Access capabilities, UILexicon, height): https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html
- Apple, Creating a custom keyboard: https://developer.apple.com/documentation/uikit/creating-a-custom-keyboard
- KeyboardKit 7.9.0 source (layout configuration, colours, fonts, callout styles, gestures, feedback IDs, behaviour thresholds): https://github.com/KeyboardKit/KeyboardKit/tree/7.9.0/Sources/KeyboardKit
- MacStories, iOS 17 review, keyboard and autocorrect (light blue underline, revert learning, inline predictions, transformer languages, QuickPath note): https://www.macstories.net/stories/ios-and-ipados-17-the-macstories-review/9
- MacRumors, iOS 17 keyboard guide (blue underline, revert, sentence autofill, grammar pairs): https://www.macrumors.com/guide/ios-17-keyboard
- MacRumors, QuickPath how-to: https://www.macrumors.com/how-to/use-quickpath-swipe-keyboard-iphone-and-ipad
- Macworld, QuickPath: https://www.macworld.com/article/3432168/how-to-use-the-quickpath-swipe-keyboard.html
- MacRumors / iPhone Life / How-To Geek, 123 press-and-slide trick: https://www.macrumors.com/how-to/speed-up-iphone-typing-simple-keyboard-trick and https://www.howtogeek.com/243031/quickly-type-numbers-and-symbols-on-the-iphone-with-this-shortcut/
- Apple Community, space returns to ABC after numbers: https://discussions.apple.com/thread/3134818
- MacRumors, space-bar trackpad: https://www.macrumors.com/how-to/speed-up-text-navigation-iphone-hidden-trackpad/ and TidBITS https://tidbits.com/2024/08/31/tipbits-use-trackpad-mode-when-editing-text-on-the-iphone-and-ipad/
- Xojo forum, delete switches to words after about 4s: https://forum.xojo.com/t/bksp-auto-repeat/43472
- Apple Developer Forums, Keyboard extensions and reserved regions (iPhone Duo globe/dictation placement, `needsInputModeSwitchKey` false, FB numbers): https://developer.apple.com/forums/thread/847963
- Apple Developer Forums, custom keyboard height flicker (iOS 17 to 26.2, reported fixed in 27): https://developer.apple.com/forums/thread/813579
- Apple Developer Forums, standard keypad height mismatch: https://developer.apple.com/forums/thread/855579
- Apple Developer Forums, iOS 26 system keyboard background inaccessible: https://developer.apple.com/forums/thread/801060
- 9to5Mac, iOS 27.3 changes the iPhone Duo keyboard: https://9to5mac.com/2026/11/05/ios-27-3-changes-the-iphone-duo-keyboard-heres-how/
- 9to5Mac, iPhone Duo videos reveal split keyboard: https://9to5mac.com/2026/09/18/iphone-duo-videos-reveal-split-keyboard-app-multitasking-more/
- MacRumors, iOS 27 adapts to iPhone Duo: https://macrumors.com/2026/09/10/apple-details-how-ios-27-adapts-to-iphone-duo
- 9to5Mac, iOS 27 keyboard and typing improvements: https://9to5mac.com/2026/06/12/ios-27-brings-new-keyboards-and-typing-improvements-across-multiple-languages/
- MacRumors, iOS 27 keyboard rumour ("alternative words", unconfirmed): https://www.macrumors.com/2026/04/01/ios-27-upgraded-keyboard-rumor/
- Apple Community, iOS 26 keyboard key height and rounded corners: https://discussions.apple.com/thread/256140994
- Stack Overflow archive, custom keyboard memory constraints: https://kiwix.lema.org/stackoverflow.com_en_all_2023-11/questions/33703247/ios-custom-keyboard-memory-constraints
- AppleInsider / Emojipedia, Genmoji and emoji search in the emoji keyboard: https://appleinsider.com/articles/25/08/22/inside-ios-26-genmoji-tapbacks-smarter-ai-deeper-customization
