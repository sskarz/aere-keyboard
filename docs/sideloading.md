# Installing Aere Keyboard from an .ipa

**Most people should install Aere from [the App Store](https://apps.apple.com/us/app/aere-keyboard/id6838060251).** It updates itself there and needs nothing below.

The `.ipa` is for people who install apps with their own Apple account. It's the same app, for iPhones with iOS 18 or later. It holds no certificate, team or profile: the tool you use signs it with your account.

## Install

1. Download `Aere-Keyboard-<version>.ipa` from the [Releases page](https://github.com/sskarz/aere-keyboard/releases). To check the download, compare `shasum -a 256 <file>` with the `.sha256` file next to it.
2. Open it in a tool that signs and installs apps with your Apple account, such as [AltStore](https://altstore.io) or [SideStore](https://sidestore.io).
3. **If the tool asks about app extensions, keep them.** The keyboard is one. Without it there is only the settings app.
4. If the tool asks about **App Groups**, leave them on. Your settings, the downloaded speech model and unfinished dictations reach the keyboard through one. Aere finds the new name your tool gives the group.
5. Open Aere and follow the setup: it adds the keyboard and turns on Allow Full Access.

With a Mac and Xcode you can also [build it yourself](../README.md#build-it-yourself).

## Good to know

- **Free Apple accounts:** the app works for 7 days, then the tool has to sign it again. It uses 3 App IDs (the app, the keyboard, the Control Center button) of the 10 a free account gets each week, and one of the 3 places AltStore gives a free account for active apps.
- **Updates** aren't automatic. Install the newer `.ipa` over the old one.
- **Next to the App Store version** it's a separate copy, with its own settings, its own keyboard in the list and its own speech model download. With both installed, one app's setup page can show its keyboard as added because it heard from the other's.
- **Use your own Apple account, not a signing service.** Other apps signed with the same certificate may be able to read what Aere shares with its keyboard, including kept dictations.
- **Not tested:** we haven't tried this file on a real iPhone, or with each of these tools. If something doesn't work, please [open an issue](https://github.com/sskarz/aere-keyboard/issues) and name the tool.

## Make the file

`scripts/ipa.sh` builds it on a Mac with Xcode, without an Apple account, and checks that nothing private is inside. `scripts/ipa.sh --check <file.ipa>` checks a finished file. [`.github/workflows/ipa.yml`](../.github/workflows/ipa.yml) runs the same script on GitHub and can prepare a draft release.
