import SwiftUI

/// Smart chips in the suggestion bar (emoji, calculator & units, clipboard) and "My Info", the user's own
/// details offered as one-tap chips in email / phone / address fields. Stored on this iPhone only.
struct SmartSuggestionsView: View {
    @State private var info: MyInfo = AppGroupConfig.myInfo
    @State private var emojiOn = AppGroupConfig.emojiSuggestionsEnabled
    @State private var calculatorOn = AppGroupConfig.calculatorChipEnabled
    @State private var clipboardOn = AppGroupConfig.clipboardChipEnabled
    @State private var clipboardHistoryOn = AppGroupConfig.clipboardHistoryEnabled
    @State private var clipboardCaptureOn = AppGroupConfig.clipboardCaptureEnabled
    @State private var asksToSaveCopies = false
    @State private var showsClipboardShortcut = false
    @State private var proofreadOn = AppGroupConfig.proofreadEnabled
    @State private var scanTextOn = AppGroupConfig.scanTextEnabled

    var body: some View {
        StyledPage(title: Page.smart.title) {
            StyledSection(title: "In the Suggestion Bar",
                          footer: "Clipboard needs Full Access. Aere checks what kind of thing you copied (a code, a link, a phone number) without reading it. For a 📋 chip it reads the text only when you tap, and iOS may ask you first.") {
                StyledToggleRow(title: "Emoji Suggestions",
                                subtitle: "Offers 🍕 after “pizza”, ❤️ after “love”.",
                                isOn: $emojiOn, identifier: "toggle.emojiSuggestions")
                if emojiOn { EmojiMeaningToggleRow() } // ContextSmartsToggleRows.swift
                StyledToggleRow(title: "Calculator & Units",
                                subtitle: "“12*7.5” offers = 90. “5 km” offers ≈ 3.1 mi.",
                                isOn: $calculatorOn, identifier: "toggle.calculatorChip")
                StyledToggleRow(title: "Paste What You Copied",
                                subtitle: "For two minutes after you copy, offers 📋 Paste, plus just the phone number, email, link or address in it.",
                                isOn: $clipboardOn, identifier: "toggle.clipboardChip")
            }

            StyledSection(title: "Clipboard",
                          footer: "Clips stay on this iPhone. Save What You Copy leaves out what looks like a password, but can miss one.") {
                StyledToggleRow(title: "Clipboard",
                                subtitle: "Keeps what you copy with Aere's Copy or Cut for an hour, and clips you pin.",
                                isOn: $clipboardHistoryOn, identifier: "toggle.clipboardHistory")
                if clipboardHistoryOn { clipboardRows }
            }

            StyledSection(title: "Tools in the ••• Menu",
                          footer: "Fix and Writing Tools use Apple Intelligence on this iPhone, only when you tap, and you can undo every change. Scan Text needs no access to your photos: you pick one photo, and it's read on this iPhone.") {
                StyledToggleRow(title: "Fix & Writing Tools",
                                subtitle: "After a sentence that looks wrong, offers Fix. Writing Tools can proofread, shorten, or make text friendlier or more professional.",
                                isOn: $proofreadOn, identifier: "toggle.proofread")
                StyledToggleRow(title: "Scan Text",
                                subtitle: "Pick a photo or screenshot, then tap the lines to type them.",
                                isOn: $scanTextOn, identifier: "toggle.scanText")
            }

            StyledSection(title: "My Info",
                          footer: "Shown as chips in email, phone and address fields, after “@” for your email domain, and after “my email is”, “my number is” or “my address is”. Saved on this iPhone only.") {
                infoField("Name", text: $info.name, type: .name, id: "myInfo.name")
                infoField("Email", text: binding(\.emails, 0), type: .emailAddress, keyboard: .emailAddress, id: "myInfo.email1")
                infoField("Second Email", text: binding(\.emails, 1), type: .emailAddress, keyboard: .emailAddress, id: "myInfo.email2")
                infoField("Phone", text: binding(\.phones, 0), type: .telephoneNumber, keyboard: .phonePad, id: "myInfo.phone")
                infoField("Address", text: $info.address, type: .fullStreetAddress, id: "myInfo.address")
            }
        }
        .onChange(of: info) { _, new in AppGroupConfig.myInfo = new }
        .onChange(of: emojiOn) { _, new in AppGroupConfig.emojiSuggestionsEnabled = new }
        .onChange(of: calculatorOn) { _, new in AppGroupConfig.calculatorChipEnabled = new }
        .onChange(of: clipboardOn) { _, new in AppGroupConfig.clipboardChipEnabled = new }
        .onChange(of: clipboardHistoryOn) { _, new in
            AppGroupConfig.clipboardHistoryEnabled = new // off also clears it
            if !new { clipboardCaptureOn = false }
        }
        .onChange(of: clipboardCaptureOn) { _, new in AppGroupConfig.clipboardCaptureEnabled = new }
        .alert("Save What You Copy?", isPresented: $asksToSaveCopies) {
            Button("Turn On") { clipboardCaptureOn = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Whenever its keyboard is open, Aere saves the text you last copied, from any app, on this iPhone for an hour. It leaves out what looks like a password, but can miss one. Anyone using your unlocked iPhone can see it in Clipboard.")
        }
        .sheet(isPresented: $showsClipboardShortcut) { ClipboardShortcutSheet() }
        .onChange(of: proofreadOn) { _, new in AppGroupConfig.proofreadEnabled = new }
        .onChange(of: scanTextOn) { _, new in AppGroupConfig.scanTextEnabled = new }
    }

    /// Under the Clipboard toggle, while it is on.
    @ViewBuilder private var clipboardRows: some View {
        // Turning it on asks first; until "Turn On" the toggle stays off.
        StyledToggleRow(title: "Save What You Copy", subtitle: "Keeps text from any app for an hour.",
                        isOn: Binding(get: { clipboardCaptureOn },
                                      set: { if $0 { asksToSaveCopies = true } else { clipboardCaptureOn = false } }),
                        identifier: "toggle.clipboardCapture")
        if clipboardCaptureOn {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } label: {
                NavRowLabel(title: "Allow Paste in Settings", systemImage: "gearshape",
                            subtitle: "Until then, iOS asks at every copy.")
            }
            .styledRowButton()
            .accessibilityIdentifier("clipboard.pasteSettings")
        }
        Button {
            showsClipboardShortcut = true
        } label: {
            NavRowLabel(title: "Save with the Action Button", systemImage: "button.horizontal.top.press")
        }
        .styledRowButton()
        .accessibilityIdentifier("clipboard.shortcutSetup")
    }

    /// One entry of a list field (emails / phones), growing the list as needed.
    private func binding(_ path: WritableKeyPath<MyInfo, [String]>, _ index: Int) -> Binding<String> {
        Binding(
            get: { index < info[keyPath: path].count ? info[keyPath: path][index] : "" },
            set: { value in
                var list = info[keyPath: path]
                while list.count <= index { list.append("") }
                list[index] = value
                while let last = list.last, last.isEmpty { list.removeLast() }
                info[keyPath: path] = list
            }
        )
    }

    private func infoField(_ title: String, text: Binding<String>, type: UITextContentType,
                           keyboard: UIKeyboardType = .default, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.inkSecondary)
            TextField(title, text: text, axis: type == .fullStreetAddress ? .vertical : .horizontal)
                .textContentType(type)
                .keyboardType(keyboard)
                .textInputAutocapitalization(type == .emailAddress ? .never : .words)
                .autocorrectionDisabled()
                .font(.body)
                .foregroundStyle(.ink)
        }
        .rowPadding()
        .accessibilityIdentifier(id)
    }
}
