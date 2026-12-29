# Keyboard haptics under fast typing (Nov 2026)

Owner report (iPhone Duo, iPhone19,4, iOS 27.3): typing fast, the haptics go out and come back once typing slows down,
or never come back. The first fix (5efb014: generator pairs handing over every second, replaced on appear, host active
and mic changes) didn't change it.

## What UIKit does (read from UIKitCore 27.3)

Read with lldb from the iOS 27.3 simulator runtime's UIKitCore (the feedback code is the same on a device; only
`_isEnabled` differs) and checked against the device's UIKitCore in `~/Library/Developer/Xcode/iOS DeviceSupport/
iPhone19,4 27.3 (24C5049f)`.

- **One engine for the whole process.** Every `UIFeedbackGenerator` plays through `_UIFeedbackCoreHapticsEngine
  sharedEngine`, which owns one `CHHapticEngine`. Impacts also share one static last-play time
  (`__impactOccurredWithIntensity:atLocation:.__lastTime`; the minimum interval is 0, so it drops nothing). A second
  generator is a second client of the same engine, not a second engine: the pairs of 5efb014 couldn't isolate anything.
- **It stops between keys.** A play activates the generator, runs on the engine's queue once it is "running", and
  deactivates on the main queue right after. When the engine's last client leaves (after every key at typing speed),
  `_internal_deactivateEngineIfPossible` tears it down: state "deactivating", `notifyWhenPlayersFinished:`, then
  `stopWithCompletionHandler:` and state "inactive" without waiting for the stop. The next key starts it again
  (`startWithCompletionHandler:`). So at 12–20 keys a second the Core Haptics engine is stopped and started for almost
  every key.
- **A key in the gap starts nothing.** A start asked for while the previous stop is still on its way finds the engine
  running and succeeds at once; the stop then lands. UIKit now believes the engine runs and plays into a stopped one.
- **It only notices some stops.** `_internal_coreHapticsEngineStoppedForReason:` resets its state for reasons −1, 1, 2
  and 4 only (mask 0x2d); for 3 (idle timeout) and 5 (engine destroyed) it keeps playing into a stopped engine.
- **A generator with a play in flight never starts the engine.** `__activateWithStyle:forFeedback:completionBlock:`
  activates the engine only on the generator's 0 → 1; other plays wait for "running" (5efb014's finding).
- **Nothing reaches the app.** A lost or waiting play returns no error and calls nothing back, so the keyboard can't
  detect or repair any of it.

## The model test

`KeyboardHapticsFastTypingTests.testUIKitGeneratorsLoseHapticsWhenTypingFast` runs the keyboard's real
`KeyboardFeedbackEngine` on a model of that state machine (`ModelUIKitHapticEngine`) over a model haptic server with
asynchronous start and stop (`ModelHapticServer`), two-thumb typing for 20 s at 4, 12, 16 and 20 keys a second, stop
latencies of 10, 30 and 60 ms, and both answers to the one thing that can't be known off a device (whether
`notifyWhenPlayersFinished` fires on an engine that has already stopped). On main (bf61bed, the pairs) it asserted that
nothing is lost and failed:

| | 4 keys/s | 12 keys/s | 16 keys/s | 20 keys/s |
|---|---|---|---|---|
| fires when stopped, 60 ms stop | 0 lost | 0 | 0 | 25 of 400 |
| never fires, 10 ms stop | 0 | 0 | 318 of 320 | 354 of 400 |
| never fires, 30 ms stop | 0 | 0 | 192 of 320 | 0 |
| never fires, 60 ms stop | 0 | 186 of 242 | 275 of 320 | 378 of 400 |

1,728 keys lost in all, none at 4 keys a second: the owner's "fast typing" and "never comes back" (once UIKit is stuck
"deactivating" on a stopped engine, every key aborts the teardown and plays into it). The test now asserts that the
model does lose keys, as the record of why the keyboard moved off UIKit's generators.

## The fix

`CoreHapticsOutput`: the keyboard's own `CHHapticEngine` (`playsHapticsOnly`, `isAutoShutdownEnabled` off), one per
keyboard process, on its own serial queue (`userInteractive`). The touch path only enqueues the play.

- Started on each appearance and left running: nothing stops between keys. Stopped when the keyboard is hidden.
- A start never overlaps a stop in flight (it waits for the stop to land).
- An iOS stop (`stoppedHandler`, any reason), a haptic-server reset (`resetHandler`, players rebuilt) or a play that
  throws (the engine stopped without saying) marks it stopped; the next key restarts it and is played as soon as it
  runs (within 0.12 s, else dropped and counted).
- A start that doesn't complete in 0.5 s is abandoned for a new engine.
- Three failed starts in a row: UIKit's generators (the old code, pairs and all) until the next appearance. The
  simulator, with no haptics hardware, always uses them.
- Patterns: one transient per key at the strengths the keyboard gave UIKit (`impactOccurred(intensity:)`), with a
  sharpness for the tier's style (soft 0.2, light 0.5, rigid 0.85); the medium tier's tick is lighter and crisper. The
  feel is close to UIKit's but not identical (Apple's library patterns aren't readable off a device).

On the same models `KeyboardCoreHapticsTests` feels every key at every speed with one engine start, and comes back
after every stop reason, a silent stop, a reset and a hung start.

## Checking it on the phone (Debug build)

Type a fast burst for 30 s in Notes, hide the keyboard, then Aere › Developer › log: a `[Haptics]` line with
`backend=coreHaptics`, `requested` = `played` + `burst`, `chPlayed` close to `played`, and `chStops` / `chPlayErrors`
/ `chStartFailures` (each stop is also logged with its reason).

## The strength slider (2026-12-29)

Off, Light, Medium and Strong became one value from 0 to 1 (`HapticStrength`, stored as `keyboard.hapticStrength`), on a
slider with a mark at each old setting. A setting made before is read as its mark, and every haptic there has exactly the
intensity and sharpness it had (`HapticStrengthTests` holds the old table). Between the marks both run in a straight line;
below Light they go down to a tap that can just be felt, above Strong up to Core Haptics' maximum.

UIKit's fallback scales its impact generator. The selection and notification ones have no strength, so off their marks a
medium tick and a result are played on the impact generator too, with the pattern's own intensities.

The values below Light and at 100% were chosen on paper and have to be felt on a phone.
