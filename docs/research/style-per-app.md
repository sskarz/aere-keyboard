# A cleanup style for each app (2026-12-29)

A user asked for Casual in Messages and Professional in Mail, without picking it each time.

iOS doesn't tell a keyboard which app it is in, and there is no public way to find out. The person's own Shortcuts automation
can: it runs when chosen apps open and close, takes the result of **Get Current App**, and hands it to Aere's action
**Use Style for App**.

Code: `Shared/AppStyles.swift` (the list and the current app), `Aere/UseStyleForAppIntent.swift` (the action),
`Aere/AppStylesSettingsView.swift` (the page), `DictationStyleChoice.current` in `KeyboardBarFeatures.swift`. Tests:
`AppStylesTests.swift`.

**Status: written and parsed. Not yet built, tested or run on an iPhone.**

## Rules

- **Which style:** the current app's own, else the usual one. Decided in one place, `DictationStyleChoice.current`, which the
  cleaner, the tray and Dictate Anywhere all use. Read at the start of each dictation and when the tray changes.
- **Which app:** the one the action named last, for at most 2 hours. An empty name means none (the Home Screen).
- **A pick in the tray** while the app is known is kept for that app and leaves the usual style alone. The bar says "Casual in
  Messages" for 2.5 s. With no known app a pick changes the usual style, exactly as before.
- **Incognito** adds and changes nothing. An app that isn't on the list counts as none. An app with a style still gets it, but
  a pick then lasts for that dictation only.
- **The list** holds up to 60 apps. When it is full, the ones without a style that weren't used longest go. Apps with a style stay.
- **Two processes write:** the action (which app, when) and the keyboard's tray or the app's page (the style). Every app has a key
  for each of the two, and neither writer writes the other's key, so a pick can't be lost.
- Names stay in the App Group. They are never logged and never sent, also not to a cleanup provider.

## Setting it up (the steps on the page)

1. In Shortcuts, open Automation, tap + and choose App.
2. Choose your apps, tick both Is Opened and Is Closed, and choose Run Immediately.
3. Make a new blank automation and add Get Current App.
4. Add Aere's Use Style for App, and put Current App in its field.

Apple documents `shortcuts://` to open the app, but no address for the Automation tab, so the button opens the app.

## Not verified on a real iPhone

- What Get Current App returns when Is Closed runs: the app being closed, the next one, or nothing.
- What happens when the phone is locked and unlocked inside an app.
- Split screen on the iPhone Duo: two apps are open, and it isn't known which one is named.
- The exact wording and order of the steps in Shortcuts, and whether Current App goes into the text field as its name.
- How long after opening an app the action runs. A dictation started at once may still get the style from before.

People also report problems in iOS 26.6: automations for opened apps that stop working after a restart, and Is Closed running
when Control Center is pulled down. Pulling down Control Center can therefore clear the app until the next time it is opened.

A missed or odd run usually means the usual style. The one other case is a missed Is Closed followed by an app without an
automation: that app gets the last app's style until the 2 hours are over. The tray always shows the style in use.
