import UIKit

// Clipboard v2 (docs/research/capabilities/00-master-list.md A7): a chip for any fresh copy, chips for the phone
// number / email / link / address inside it, and a small clipboard panel. The panel's clips are in
// Shared/ClipboardHistoryStore.swift. Nothing here reads the pasteboard: the controller detects (without reading), the
// view model reads when a chip is tapped, and ClipboardCapture.swift reads new copies if the user turned that on.

// MARK: - Parts of a copy

/// A part of copied text that gets its own chip ("📞 Number" next to "📋 Paste").
enum ClipPart: String, Codable, CaseIterable, Equatable, Sendable {
    case link, phone, email, address

    var title: String {
        switch self {
        case .link: return "Link"
        case .phone: return "Number"
        case .email: return "Email"
        case .address: return "Address"
        }
    }

    var systemImage: String {
        switch self {
        case .link: return "link"
        case .phone: return "phone"
        case .email: return "envelope"
        case .address: return "mappin.and.ellipse"
        }
    }

    /// The best part to offer when several were found (one part chip at most).
    static func preferred(_ parts: Set<ClipPart>) -> ClipPart? {
        [.link, .phone, .email, .address].first { parts.contains($0) }
    }

    /// The part inside `text`, found after the user tapped its chip (the text has been read by then).
    static func extract(_ part: ClipPart, from text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        func detect(_ type: NSTextCheckingResult.CheckingType) -> [NSTextCheckingResult] {
            guard let detector = try? NSDataDetector(types: type.rawValue) else { return [] }
            return detector.matches(in: text, options: [], range: range)
        }
        func string(_ match: NSTextCheckingResult) -> String? {
            Range(match.range, in: text).map { String(text[$0]).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        switch part {
        case .link:
            return detect(.link).first { ($0.url?.scheme ?? "") != "mailto" }.flatMap(string)
        case .phone:
            return detect(.phoneNumber).first.flatMap(string)
        case .address:
            return detect(.address).first.flatMap(string)
        case .email:
            let pattern = #"[A-Z0-9a-z._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#
            return text.range(of: pattern, options: .regularExpression).map { String(text[$0]) }
        }
    }
}

// MARK: - Fresh-copy chip label

enum ClipboardChipLabel {
    /// "📋 Paste", or the start of the text when Aere knows it (it copied it itself, or it is a pinned clip).
    static func pasteTitle(preview: String?) -> String {
        guard let preview, !preview.isEmpty else { return "Paste" }
        return short(preview)
    }

    /// The first ~20 characters on one line ("Meet at the café on…").
    static func short(_ text: String, limit: Int = 20) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
