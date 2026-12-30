import SwiftUI
import UIKit

struct AboutView: View {
    @Environment(AppModel.self) private var model
    @State private var developerToast: String?

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        StyledPage(title: Page.about.title) {
            HeroHeader(title: AppBrand.appName, subtitle: AppBrand.tagline, symbol: "keyboard.fill", artHeight: 150,
                       illustration: .welcome)

            StyledSection(footer: developerToast, seed: "about.version") {
                HStack {
                    Text("Version").font(.body).foregroundStyle(.ink)
                    Spacer()
                    Text(version).font(.body).foregroundStyle(.inkSecondary)
                }
                .rowPadding()
                .contentShape(Rectangle())
                #if DEBUG
                // Debug builds only: App Store builds have no Developer menu (guideline 2.5.19).
                .onLongPressGesture(minimumDuration: 1.0) { toggleDeveloperMenu() }
                #endif
                .accessibilityElement(children: .combine)
                #if DEBUG
                .accessibilityAction(named: model.settings.developerMenuUnlocked ? "Hide Developer Menu" : "Show Developer Menu") {
                    toggleDeveloperMenu()
                }
                #endif
                .accessibilityIdentifier("about.version")

                NavigationLink {
                    PrivacyView()
                } label: {
                    NavRowLabel(title: "Privacy", systemImage: "hand.raised.fill")
                }
                .styledRowButton()
                .accessibilityIdentifier("about.privacy")

                Link(destination: AppBrand.privacyPolicyURL) {
                    NavRowLabel(title: "Privacy Policy", systemImage: "doc.text.magnifyingglass")
                }
                .styledRowButton()
                .accessibilityIdentifier("about.privacyPolicy")

                Link(destination: AppBrand.sourceCodeURL) {
                    NavRowLabel(title: "Aere is open source", systemImage: "chevron.left.forwardslash.chevron.right",
                                 subtitle: "GPL-3.0 · View the code on GitHub")
                }
                .styledRowButton()
                .accessibilityIdentifier("about.sourceCode")

                NavigationLink {
                    AcknowledgementsView()
                } label: {
                    NavRowLabel(title: "Acknowledgements", systemImage: "doc.text")
                }
                .styledRowButton()
                .accessibilityIdentifier("about.acknowledgements")
            }
        }
    }

    private func toggleDeveloperMenu() {
        model.settings.developerMenuUnlocked.toggle()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        developerToast = model.settings.developerMenuUnlocked
            ? "Developer menu is on. It's at the bottom of the home screen."
            : "Developer menu is hidden."
    }
}

struct PrivacyView: View {
    private struct Item: Identifiable {
        var symbol: String
        var title: String
        var detail: String
        var id: String { title }
    }

    private let items: [Item] = [
        Item(symbol: "keyboard", title: "What you type",
             detail: "What you type in other apps stays on your iPhone. The keyboard goes online for one thing only: cleaning up dictations with your own key, if you turn that on. Then text you try in Dictation Cleanup's Try It goes to that company too."),
        Item(symbol: "mic.fill", title: "Dictation",
             detail: "Speech is turned into text on your iPhone, and the audio never leaves it. By default the text doesn't either. While you dictate, the audio is also written to a temporary file, so nothing is lost if the phone locks. It's deleted when you finish or cancel, and it's never part of a backup."),
        Item(symbol: "key.fill", title: "Cleanup with your own key",
             detail: "Off unless you turn it on in Dictation Cleanup. Then the words you dictate, text you try in Try It and your style instruction go to the company you chose (Groq, Cerebras or OpenRouter), under your account and its terms, straight from your iPhone and never to us. Your My Words replacements and spellings are already in that text, and so are names spelled the way they stand in the text box. Your voice isn't sent, and nothing is from Incognito, password, code or card fields. The key is kept in this iPhone's Keychain. Remove it there before you delete \(AppBrand.appName): iOS can keep a key after its app is gone. \(AppBrand.appName) deletes such a key when you install it again and open it."),
        Item(symbol: "square.grid.2x2", title: "Style for each app",
             detail: "If you set up the automation, Shortcuts tells \(AppBrand.appName) the name of the app you open. Names, their styles and when this last ran stay on this iPhone, and you can delete the names in Dictation Cleanup. Incognito adds none."),
        Item(symbol: "arrow.down.circle", title: "Parakeet speech model",
             detail: "On iPhones that can run it, the app downloads Parakeet's files (464 MB, or 483 MB for the multilingual model once you add another language that Aere can dictate) from Hugging Face once, unless you choose Apple in Dictation. Nothing you say or type is sent; the model runs in the keyboard, on your iPhone."),
        Item(symbol: "lock.open.fill", title: "Full Access",
             detail: "iOS asks for Full Access before a keyboard can use the microphone or share settings with its app. \(AppBrand.appName) uses it only for dictation, the clipboard, Apple Intelligence (cleanup, Fix, Writing Tools), cleanup with your own key if you turn it on, and to read the settings you choose here."),
        Item(symbol: "text.book.closed", title: "What's stored",
             detail: "Words the keyboard learns from you, word fixes, pairs of words you typed one after the other, how you spell words in Telugu, and where your taps land on the keys, as averages. They make corrections and suggestions fit you. Nothing is learned in password, code or card fields, as far as iOS tells the keyboard what a field is for, or in Incognito. Reset it all in Typing."),
        Item(symbol: "doc.on.clipboard", title: "Clipboard",
             detail: "With Full Access, the keyboard checks what kind of thing you copied without reading it, and reads it when you tap a 📋 chip or Paste. The ••• Clipboard keeps text you copy with Aere's Copy or Cut, save with the Save Clipboard shortcut, or pin, on this iPhone only. Clips you don't pin last an hour and aren't in backups. Pinned ones can be. Anyone using your unlocked iPhone can see them. Turn Clipboard off in Smart Suggestions to delete them all."),
        Item(symbol: "doc.on.clipboard", title: "Save What You Copy",
             detail: "Off unless you turn it on in Smart Suggestions. While the keyboard is open, it reads each new copy, from any app, and keeps the text in Clipboard. It skips password, code and card fields that Aere can recognise, and Incognito. Most password fields use Apple's keyboard, so Aere can't tell that you used a password there and may keep it if it's still on the clipboard. It leaves out what looks like a password, but misses some. If you copy passwords, leave this off."),
        Item(symbol: AereFixMark.symbolName, title: "Fix, Writing Tools and Scan Text",
             detail: "Fix and Writing Tools send the sentence or selection to Apple Intelligence on your iPhone, only when you tap. Scan Text reads only the photo you pick, on your iPhone; Aere can't see the rest of your library and doesn't keep the photo."),
        Item(symbol: "character.book.closed", title: "My Words and learned fixes",
             detail: "The words and replacements you add, and the word fixes Aere learns when you change a dictated word twice the same way. Only the changed words are kept, never the dictation. See or delete them in Dictation › What Aere Learned."),
        Item(symbol: "person.crop.circle", title: "Contact names",
             detail: "iOS gives every keyboard the names in your Contacts and your Text Replacements. \(AppBrand.appName) uses that list only in memory, on your iPhone, to suggest and correct those words, to type them when you swipe, and to spell them in dictation. It doesn't ask for access to your Contacts and doesn't copy or store the list."),
        Item(symbol: "arrow.uturn.backward.circle", title: "Interrupted dictations",
             detail: "If the keyboard is stopped while you dictate (the phone locks, you switch apps), the recording is kept on this iPhone until it's turned into text, and you can paste the text for 15 minutes. Both are deleted when you paste or discard it, or the next time the keyboard opens after that. Never kept from password, code or card fields or in Incognito."),
        Item(symbol: "text.magnifyingglass", title: "Words from the text box",
             detail: "When you start dictating, names and terms around the cursor help speech spell them. They're read once, on this iPhone, and not kept. Never in password fields or Incognito; turn it off in Dictation."),
        Item(symbol: "clock.arrow.circlepath", title: "Dictation history",
             detail: "Your last 20 dictations and the last text from Dictate Anywhere, for 7 days, so you can use them again. On unless you turn it off in Dictation › Dictation History, which deletes it. Never kept from password, code or card fields or in Incognito."),
    ] + Self.debugItems

    // The Developer menu and its touch trace exist in Debug builds only (guideline 2.5.19).
    #if DEBUG
    private static let debugItems: [Item] = [
        Item(symbol: "waveform.path.ecg", title: "Diagnostics",
             detail: "The optional touch trace in the Developer menu records keystrokes and inserted text on this iPhone until you clear it. It's off unless you turn it on."),
    ]
    #else
    private static let debugItems: [Item] = []
    #endif

    var body: some View {
        StyledPage(title: "Privacy") {
            StyledSection(title: "Privacy") {
                ForEach(items) { item in
                    HStack(alignment: .top, spacing: 12) {
                        IconTile(systemName: item.symbol)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.body.weight(.semibold)).foregroundStyle(.ink)
                            Text(item.detail).font(.subheadline).foregroundStyle(.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .rowPadding()
                    .accessibilityElement(children: .combine)
                }
            }
            StyledSection(seed: "about.links") {
                Link(destination: AppBrand.privacyPolicyURL) {
                    NavRowLabel(title: "Privacy Policy", systemImage: "doc.text.magnifyingglass",
                                subtitle: "aere.sanskar.dev/privacy")
                }
                .styledRowButton()
                .accessibilityIdentifier("privacy.policyLink")
            }
        }
    }
}

/// One source per row, each opening its full licence text from the bundled THIRD_PARTY_NOTICES.md.
struct AcknowledgementsView: View {
    struct Notice: Identifiable, Hashable {
        var title: String
        var body: String
        var id: String { title }
    }

    static let notices: [Notice] = {
        guard let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text)
    }()

    /// Splits the Markdown at `##` / `###` headings; each heading becomes a row.
    static func parse(_ markdown: String) -> [Notice] {
        var notices: [Notice] = []
        var title: String?
        var lines: [String] = []
        func flush() {
            if let title {
                let body = lines.joined(separator: "\n")
                    .replacingOccurrences(of: "```", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                notices.append(Notice(title: title, body: body))
            }
            lines = []
        }
        for line in markdown.components(separatedBy: .newlines) {
            if line.hasPrefix("## ") || line.hasPrefix("### ") {
                flush()
                title = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: "`", with: "")
            } else if title != nil {
                lines.append(line)
            }
        }
        flush()
        return notices
    }

    var body: some View {
        StyledPage(title: "Acknowledgements") {
            StyledSection(title: "Data Sources",
                          footer: "\(AppBrand.appName) bundles emoji and word-list data from these sources.") {
                if Self.notices.isEmpty {
                    Text("See THIRD_PARTY_NOTICES.md.").font(.body).foregroundStyle(.inkSecondary).rowPadding()
                }
                ForEach(Self.notices) { notice in
                    NavigationLink {
                        LicenseTextView(notice: notice)
                    } label: {
                        HStack {
                            Text(notice.title).font(.body).foregroundStyle(.ink)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 8)
                            RowChevron()
                        }
                        .rowPadding()
                    }
                    .styledRowButton()
                }
            }
        }
    }
}

struct LicenseTextView: View {
    var notice: AcknowledgementsView.Notice

    var body: some View {
        StyledPage(title: notice.title) {
            StyledSection(title: notice.title) {
                Text(notice.body)
                    .font(.caption)
                    .foregroundStyle(.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .rowPadding()
            }
        }
    }
}
