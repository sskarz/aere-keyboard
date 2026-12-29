# A cleanup style for each app (2026-12-29)

A user asked for Casual in Messages and Professional in Mail, without picking it each time.

iOS doesn't tell a keyboard which app it is in, and there is no public way to find out. The person's own Shortcuts automation
can: it runs when chosen apps open and close, takes the result of **Get Current App**, and hands it to Aere's action
**Use Style for App**.

Code: `Shared/AppStyles.swift` (the list and the current app), `Aere/UseStyleForAppIntent.swift` (the action),
`Aere/AppStylesSettingsView.swift` (the page), `Aere/AppStylesGuide.swift` (the setup's steps and rules),
`Aere/AppStylesGuideArt.swift` (its pictures), `Aere/AppStylesGuideWindow.swift` (the card and the floating window),
`DictationStyleChoice.current` in `KeyboardBarFeatures.swift`. Tests: `AppStylesTests.swift`, `AppStylesGuideTests.swift`.

**Status: written and parsed. Not yet built, tested or run on an iPhone.**

## Rules

- **Which style:** the current app's own, else the usual one. Decided in one place, `DictationStyleChoice.current`, which the
  cleaner, the tray and Dictate Anywhere all use. Read at the start of each dictation and when the tray changes.
- **Which app:** the one the action named last, for at most 2 hours. An empty name means none (the Home Screen).
- **Aere itself** is one of the automation's apps, so that coming back from the setup runs the action. It counts as no app and
  is never on the list.
- **A pick in the tray** while the app is known is kept for that app and leaves the usual style alone. The bar says "Casual in
  Messages" for 2.5 s. With no known app a pick changes the usual style, exactly as before.
- **Incognito** adds and changes nothing. An app that isn't on the list counts as none. An app with a style still gets it, but
  a pick then lasts for that dictation only.
- **The list** holds up to 60 apps. When it is full, the ones without a style that weren't used longest go. Apps with a style stay.
- **Two processes write:** the action (which app, when) and the keyboard's tray or the app's page (the style). Every app has a key
  for each of the two, and neither writer writes the other's key, so a pick can't be lost.
- Names stay in the App Group. They are never logged and never sent, also not to a cleanup provider.

## Setting it up

The page shows a card that goes through the steps, and **Set Up in Shortcuts**. The button lifts the card into a floating
window (Picture in Picture), then opens Shortcuts, so the steps stay in view there. Every word is in one table,
`AppStylesGuide.steps(for:)`: correct labels there.

| iPhone | The button opens | Steps |
| --- | --- | --- |
| iOS 27 and later, with our link | the iCloud link to the ready-made shortcut "Aere Styles" | Tap Add Shortcut. Tap > and turn on Automation. Tap + and pick your apps. |
| iOS 27 and later, no link yet | `shortcuts://` | New shortcut. Edit, Automation, App. Pick the apps and Aere, Opened or Closed. Get Current App. Use Style for App with Current App in it. |
| iOS 18.2 to 26 | `shortcuts://` | Automation, +, App. Pick the apps and Aere. Is Opened, Is Closed, Run Immediately. New blank automation with Get Current App. Use Style for App with Current App in it. |
| before iOS 18.2 | nothing | There is no Get Current App: the page says that it needs iOS 18.2. |

- **iOS 27 has no Automation tab.** An automation is a trigger at the top of a shortcut, and a shared shortcut brings its
  trigger along, switched off. Found on the web on 2026-12-29, not tried on a device.
- **The link doesn't exist yet:** `AppStylesGuide.readyMadeLink` is nil. The shortcut has to be made and shared from an iPhone
  with an Apple account: trigger App, Opened or Closed, with Aere chosen; Get Current App; Use Style for App. Its name must be
  exactly "Aere Styles".
- **Change Apps** opens `shortcuts://open-shortcut?name=Aere%20Styles` (documented by Apple) for people who were sent to the
  link. A shortcut made by hand has a name we don't know, so then only the Shortcuts app opens.

### "On"

The action keeps the time of its last run. "On" means only that it ran once: iOS doesn't say whether an automation still exists
or is switched on. It therefore stays "On" also when the person deletes the automation.

### The floating window

- `AVPictureInPictureController` with an `AVSampleBufferDisplayLayer`. The pictures are drawn with Core Graphics, because an app
  can't use the GPU in the background, and only when something changes (at most 15 a second).
- It starts only from the tap. Shortcuts opens once the window is there, or without it when iOS says no or takes longer than 3 s.
- The steps go on every 4 s and start again after the last. We can't see what the person has done, and nothing claims so. Pause
  holds a step and shows its whole picture. The skip buttons go one step, whatever number of seconds iOS prints on them. They
  are there because the time range has an end; iOS treats one without an end as live.
- When the action runs, the window shows a red check and "It's on" for 2.5 s and closes.
- The audio session is `.playback` with `.mixWithOthers`, only while the window is up, so music goes on. It never starts while
  Dictate Anywhere records, and a recording that starts closes it. Both change the session on the same queue, in order.
- With Reduce Motion the pictures stand still and only change from step to step.
- Nothing of it is in the keyboard, and nothing of it exists before the tap or after it closes.

## Not verified on a real iPhone

- The whole floating window. **Picture in Picture doesn't run in the iPhone simulator:** there the button opens Shortcuts
  without it. To check on an iPhone: that it starts with a session that mixes (Apple doesn't say that it must not), that the
  pictures go on in the background although we play no sound, that the skip buttons show, and light and dark.
- The steps on iOS 27 and their labels, and that a shared shortcut keeps Aere as its chosen app.
- That coming back to Aere runs the action, so that the check appears.
- What Get Current App returns when Is Closed runs: the app being closed, the next one, or nothing.
- What happens when the phone is locked and unlocked inside an app.
- Split screen on the iPhone Duo: two apps are open, and it isn't known which one is named.
- The exact wording and order of the steps in Shortcuts, and whether Current App goes into the text field as its name.
- How long after opening an app the action runs. A dictation started at once may still get the style from before.

People also report problems in iOS 26.6: automations for opened apps that stop working after a restart, and Is Closed running
when Control Center is pulled down. Pulling down Control Center can therefore clear the app until the next time it is opened.

A missed or odd run usually means the usual style. The one other case is a missed Is Closed followed by an app without an
automation: that app gets the last app's style until the 2 hours are over. The tray always shows the style in use.
