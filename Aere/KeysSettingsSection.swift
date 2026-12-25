import SwiftUI

// MARK: - keys: settings rows for the keyboard-side touches (Layout page)

/// "Typing Tools" on the Layout page: slide to type, delete-swipe, symbols on letters, :emoji shortcodes and one-handed mode.
/// The keyboard re-reads these each time it appears.
struct KeysSettingsSection: View {
    @State private var slideToType = AppGroupConfig.slideToTypeEnabled
    @State private var deleteSwipe = AppGroupConfig.deleteSwipeEnabled
    @State private var symbolHints = AppGroupConfig.symbolHintsEnabled
    @State private var shortcodes = AppGroupConfig.emojiShortcodesEnabled
    @State private var oneHanded = AppGroupConfig.oneHandedSide

    var body: some View {
        StyledSection(title: "Typing Tools",
                      footer: "Tap ••• in the suggestion bar for the editing keys, one-handed mode and Incognito. Incognito stops Aere learning or keeping what you type until you turn it off, or the keyboard has been away for 10 minutes.") {
            StyledToggleRow(title: "Slide to Type",
                            subtitle: "Swipe from letter to letter without lifting to type a word.",
                            isOn: $slideToType, identifier: "toggle.slideToType")
            StyledToggleRow(title: "Slide to Delete Words",
                            subtitle: "Touch and hold delete, then slide left. Each key width takes one more word. Lift to delete, or tap Restore.",
                            isOn: $deleteSwipe, identifier: "toggle.deleteSwipe")
            StyledToggleRow(title: "Symbols on Letters",
                            subtitle: "Shows a small symbol on each letter (a @, s #, d $). Touch and hold the letter to type it.",
                            isOn: $symbolHints, identifier: "toggle.symbolHints")
            StyledToggleRow(title: "Emoji Shortcodes",
                            subtitle: "Type a colon and a word, like :pizza, then tap an emoji in the suggestion bar.",
                            isOn: $shortcodes, identifier: "toggle.emojiShortcodes")
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("One-Handed Keyboard").font(.body.weight(.semibold)).foregroundStyle(.ink)
                    Text("Moves the keys towards one thumb. Not used when iPhone Duo is unfolded.")
                        .font(.subheadline).foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Picker("One-Handed Keyboard", selection: $oneHanded) {
                    ForEach(OneHandedSide.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .accessibilityIdentifier("picker.oneHanded")
            }
            .rowPadding()
        }
        .onChange(of: slideToType) { _, new in AppGroupConfig.slideToTypeEnabled = new }
        .onChange(of: deleteSwipe) { _, new in AppGroupConfig.deleteSwipeEnabled = new }
        .onChange(of: symbolHints) { _, new in AppGroupConfig.symbolHintsEnabled = new }
        .onChange(of: shortcodes) { _, new in AppGroupConfig.emojiShortcodesEnabled = new }
        .onChange(of: oneHanded) { _, new in AppGroupConfig.oneHandedSide = new }
    }
}
