import Foundation

/// Settings › Dictation › Voice: live words in the field, voice commands, edit by voice, formatting, open mic. Each
/// is on unless the person turns it off (App Group, read by the keyboard when it needs it).
public extension AppGroupConfig {
    private enum VoiceKeys {
        static let liveText = "voice.liveTextInField"
        static let commands = "voice.commandsEnabled"
        static let edit = "voice.editByVoice"
        static let formatting = "voice.formatNumbersListsEmails"
        static let openMic = "voice.openMicDoubleTap"
    }

    private static func flag(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }

    /// "Show words in the text box while I speak": the live caption goes into the field as marked text.
    static var voiceLiveTextEnabled: Bool {
        get { flag(VoiceKeys.liveText) }
        set { defaults.set(newValue, forKey: VoiceKeys.liveText) }
    }

    /// "delete that", "clear", "undo", "send", "stop" said on their own.
    static var voiceCommandsEnabled: Bool {
        get { flag(VoiceKeys.commands) }
        set { defaults.set(newValue, forKey: VoiceKeys.commands) }
    }

    /// "change Saturday to Sunday", "make it shorter" after a dictation or over a selection.
    static var voiceEditEnabled: Bool {
        get { flag(VoiceKeys.edit) }
        set { defaults.set(newValue, forKey: VoiceKeys.edit) }
    }

    /// Numbers as digits, spoken lists as lines, spoken email addresses.
    static var voiceFormattingEnabled: Bool {
        get { flag(VoiceKeys.formatting) }
        set { defaults.set(newValue, forKey: VoiceKeys.formatting) }
    }

    /// Double-tap the mic for open mic (no silence stop; "stop" ends it).
    static var voiceOpenMicEnabled: Bool {
        get { flag(VoiceKeys.openMic) }
        set { defaults.set(newValue, forKey: VoiceKeys.openMic) }
    }
}
