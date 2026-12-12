# Vertical space-bar trackpad

Shipped 2026-11-25 in TestFlight build 20261125.1629. The work was commit bf8ce4b, merged in sskarz/aere#3.

Holding space and dragging now moves the cursor up and down between lines, as Apple's keyboard does, and not only sideways.

## The constraint

A keyboard extension can only move the cursor by a character offset (`adjustTextPosition(byCharacterOffset:)`). It has no line geometry and no "move up" API. So every vertical step becomes an offset computed from `documentContextBeforeInput` and `documentContextAfterInput`.

## What it does (`AereKeyboard/TrackpadLineNavigator.swift`)

**Lines ended with return are exact.**
- A step goes to the same column on the line above or below, clamped to that line's length.
- The goal column is sticky across vertical steps, as in a text editor; a horizontal move resets it.
- Past the first or last line, the cursor goes to the start or end of the text.
- `\r\n` and empty lines are handled.

**Wrapped paragraphs are estimated.**
- A greedy word wrap estimates the screen lines.
- Characters per line = (keyboard width − 2 × 20 pt) ÷ the body font's average character width. The font follows Dynamic Type, so this is 47 characters on an iPhone 17 Pro.
- Unit tests compare it with TextKit layouts of real paragraphs:

  | Case | Lands on the right screen line | Mean distance from the real cursor |
  |---|---|---|
  | Host about the keyboard's width | 95.3% | 2.9 characters |
  | Narrow host (Messages-like, 65% width) | 62% | 12.5 characters |
  | Lines ended with return only (the alternative) | 26.5% | 70 characters |

- The limits:
  - In narrow hosts a step can move about 1.5 lines.
  - The host's real font and width are unknown.
  - A host that cuts off a paragraph's start shifts the estimated breaks.

**Units: UTF-16.**
- `adjustTextPosition` counts UTF-16 units. Measured in the simulator: −8 over 8 emoji moved back 4.
- Columns are counted in `Character`s and converted when the offset is sent.
- The older horizontal two-thumb selection still counts characters, so a sideways selection across emoji can be off. That is a known follow-up.

**Hosts show only part of the text.**
- UIKit hosts show only the paragraphs around the cursor. At a paragraph's start, the text before the cursor can be just `"\n"`.
- `TrackpadTextMap` follows every move the keyboard sends, and merges the host's text only where it lines up with what it already knows.
- A step that reaches the edge of the known text finishes about 40 ms later (8 tries at most), once the host shows more.
- Going down past a paragraph's end takes one 1-character probe over the line break. That is the only move into unknown text.

**Gesture** (`TrackpadDragTracker`)
- One axis moves at a time. The axis is chosen per 12 pt of travel, and one direction has to beat the other by 1.5×.
- A line is 18 pt and a character 8.5 pt. Horizontal steps are unchanged, and a unit test pins them.
- Each step gives one haptic tick.

**Two-thumb selection** extends vertically too, within the text the host showed when the selection began.

## Tests

- **`AereKeyboardTests/TrackpadVerticalTests.swift`:** 37 tests covering the line math, emoji and UTF-16, truncated and lagging context, a host that shows one paragraph at a time, the drag axis, and the view model and selection.
- **Live UI tests:** `testLiveTrackpadMovesTheCursorBetweenLines` and `testLiveTrackpadVerticalCountsEmojiAsOneCharacter`. Key positions are measured for the iPhone 17 Pro and the closed Duo; other devices skip the tests.
- **Perf review (3fae2fd):**
  - A finger move costs 0.24 µs and allocates nothing.
  - A vertical step takes about 2 ms in Debug on a 1,000-character paragraph. It is O(paragraph length), so watch it on a device with very long paragraphs.

## Not yet verified

- The feel on a physical iPhone.
- Notes, Messages, Mail and web views. The context limits and UTF-16 units were measured only in the app's Try It field.
- The unfolded Duo.
