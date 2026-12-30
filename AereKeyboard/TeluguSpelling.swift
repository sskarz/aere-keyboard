import Foundation

/// Telugu in English letters has no standard spelling: "chestunnav", "chesthunnav" and "chestunavu" are one word, all
/// right. This is what typing it needs beyond a word list (docs/research/telugu.md): whether two spellings are the same
/// word, and whether a word no list has looks Telugu.
enum TeluguSpelling {
    // MARK: One word, many spellings

    /// What a spelling sounds like, the same for every usual spelling of a word: "ch" with or without its h, th/t, dh/d,
    /// long vowels written once or twice, v/w, "ee" as i and "oo" as u, the "u" people leave off ("vastanu", "vastan").
    /// The twin of `sound_key` in tools/langdata_te.py (AereKeyboardTests/Fixtures/telugu-sound-keys.tsv checks both).
    static func soundKey(_ word: String) -> String {
        let s = word.lowercased().utf8.filter { $0 >= 0x61 && $0 <= 0x7A }
        let n = s.count
        var out: [UInt8] = []
        out.reserveCapacity(n)
        var i = 0
        while i < n {
            var c = s[i]
            let next: UInt8 = i + 1 < n ? s[i + 1] : 0
            if c == UInt8(ascii: "c"), next == UInt8(ascii: "h") {
                i += 2
                while i < n, s[i] == UInt8(ascii: "h") { i += 1 }
            } else if next == UInt8(ascii: "h"), "sbgkjtdp".utf8.contains(c) {
                i += 2
            } else {
                i += 1
                switch c {
                case UInt8(ascii: "w"): c = UInt8(ascii: "v")
                case UInt8(ascii: "z"): c = UInt8(ascii: "j")
                case UInt8(ascii: "q"): c = UInt8(ascii: "k")
                case UInt8(ascii: "e") where next == c:
                    i += 1
                    c = UInt8(ascii: "i")
                case UInt8(ascii: "o") where next == c:
                    i += 1
                    c = UInt8(ascii: "u")
                case UInt8(ascii: "y") where !"aeouy".utf8.contains(next) && out.last == UInt8(ascii: "a")
                    && s[i - 2] != UInt8(ascii: "y"):
                    c = UInt8(ascii: "i") // "ay" and "ayi" are "ai" ("ayindi", "aindi")
                default: break
                }
            }
            if out.last != c { out.append(c) }
        }
        if out.count > 2, out[0] == UInt8(ascii: "y"), "ei".utf8.contains(out[1]) {
            out.removeFirst() // "yela", "ela"
        } else if out.count > 2, out[0] == UInt8(ascii: "v"), "ou".utf8.contains(out[1]) {
            out.removeFirst() // "vokati", "okati"
        }
        if out.count > 4, out.last == UInt8(ascii: "u") { out.removeLast() }
        return String(decoding: out, as: UTF8.self)
    }

    /// `soundKey`, but with the words apart that only a doubled letter tells apart ("vadu" he, "vaddu" don't). For what the
    /// bar and swipes offer and for the user's own spellings. Other doubled letters are only spelling ("ipudu", "ippudu"),
    /// as are d and dh ("undi", "undhi").
    static func offerKey(_ word: String) -> String {
        let sound = soundKey(word)
        guard toldApartByDoubling.contains(sound) else { return sound }
        let letters = word.lowercased().utf8.filter { !"aeiouh".utf8.contains($0) }
        return withoutDoubles(word).filter { !"aeiouh".utf8.contains($0) }.count < letters.count ? sound + "+" : sound
    }

    /// The sounds of two everyday words that differ in a doubled consonant, from our own word list (tools/langdata):
    /// that/all, game/aunt, leg/eyes, fort/new, milk/teeth, finger/go, go/having gone, room/grass, fish/said, won't/cancel,
    /// but/melon, tap/lane, my/black, cow/become, this side/pancake, he/don't, its/it, a few/buy.
    private static let toldApartByDoubling: Set<String> = [
        "ani", "ata", "kalu", "kota", "palu", "velu", "vela", "gadi", "cepa", "radu", "gani", "gali", "nala", "avu", "atu", "vadu",
        "dani", "koni"
    ]

    /// Whether `a` and `b` are the same word, spelled the same or not.
    static func isSameWord(_ a: String, _ b: String) -> Bool {
        a.lowercased() == b.lowercased() || soundKey(a) == soundKey(b)
    }

    /// Whether `candidate` may be only another spelling (or ending) of what was typed, so it is never put in its place:
    /// the same word, or one whose sound has one vowel more or less after the first letter ("bayaluderava",
    /// "bayalderava"; "chesthunava", "chesthunav"), another vowel in the ending, which is grammar ("perigindo?", "perigindi";
    /// "manchode", "manchide"), or whose letters differ only in being doubled ("theeskunnadu", "theskunnadu").
    /// Never two words: "nenurepu" is "nenu repu" without its space. Nor when the typed letters are no way to write
    /// Telugu: "wathc" sounds like "watch" only on paper.
    static func mayBeSpelling(_ typed: String, of candidate: String, letters: TeluguLetters?) -> Bool {
        if candidate.contains(" ") || letters?.isUnlikely(typed) == true { return false }
        if isSameWord(typed, candidate) || withoutDoubles(typed) == withoutDoubles(candidate) { return true }
        var short = Array(soundKey(typed).utf8), long = Array(soundKey(candidate).utf8)
        if short.count > long.count { swap(&short, &long) }
        let vowels = "aeiou".utf8
        let at = zip(short, long).prefix { $0 == $1 }.count
        if short.count == long.count {
            return at >= max(2, long.count - 3) && at < long.count && vowels.contains(short[at]) && vowels.contains(long[at])
                && short[(at + 1)...].elementsEqual(long[(at + 1)...])
        }
        guard long.count == short.count + 1, !short.isEmpty else { return false }
        // In a run of one letter any of them may be the extra one, but a sound key has no such runs.
        return at > 0 && vowels.contains(long[at]) && short[at...].elementsEqual(long[(at + 1)...])
    }

    private static func withoutDoubles(_ word: String) -> [UInt8] {
        word.lowercased().utf8.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    /// Whether one missing, extra, wrong or swapped letter makes `typed` out of `word`.
    static func isOneSlip(_ typed: String, of word: String) -> Bool {
        let a = Array(typed.lowercased()), b = Array(word.lowercased())
        guard a != b, abs(a.count - b.count) <= 1 else { return false }
        let start = zip(a, b).prefix { $0 == $1 }.count
        let end = min(zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count, min(a.count, b.count) - start)
        let x = a[start..<(a.count - end)], y = b[start..<(b.count - end)]
        return x.count <= 1 && y.count <= 1 || x.count == 2 && y.count == 2 && x.elementsEqual(y.reversed())
    }

    // MARK: Endings written on the word

    /// Case endings people write on the word or after it ("officeki", "office ki").
    private static let caseEndings: Set<String> = ["ki", "ku", "lo", "loo", "ni", "nu", "tho", "thoo", "la", "ga", "gaa"]

    /// The word a case ending is written on: "office" of "officeki". Not "to" ("with"): "wantto" lacks a space.
    static func stem(of word: String) -> String? {
        let lower = word.lowercased()
        for length in [4, 3, 2] where lower.count >= length + 3 && caseEndings.contains(String(lower.suffix(length))) {
            return String(lower.dropLast(length))
        }
        return nil
    }

    /// Whether `reading` only cuts a case ending off its word ("office ki" for "officeki").
    static func cutsEnding(_ reading: String, orTo: Bool = true) -> Bool {
        let parts = reading.lowercased().split(separator: " ")
        guard parts.count == 2 else { return false }
        return caseEndings.contains(String(parts[1])) || orTo && ["to", "too"].contains(parts[1])
    }

    // MARK: Words no list has

    /// Cost (the decoder's units) of leaving a word that no list has as typed: `base` + `letterShare` of what its letters
    /// cost as Telugu. A likely Telugu word is cheap to keep, so only a clearly better reading changes it; a slip of the
    /// finger ("wathc") has unlikely letters and is corrected as before.
    static func literalCost(of word: String, letters: TeluguLetters) -> Double? {
        letters.nats(word).map { letterShare * AutocorrectDecoder.lmWeight * $0 + base }
    }

    nonisolated(unsafe) static var letterShare = 0.6
    nonisolated(unsafe) static var base = 0.84

    // MARK: Endings

    /// The other endings of a "you" form, on the letters as typed: "chesthunav" gives "chesthunava" (asking) and
    /// "chesthunaru" (politely, or several people). Lists rarely have these in everyone's spelling. Empty for anything
    /// else, names in "-av" included ("Pranav", "Arnav").
    static func otherEndings(of word: String) -> [String] {
        let lower = word.lowercased()
        guard lower.count >= 5, let ending = ["avu", "av"].first(where: { lower.hasSuffix($0) }) else { return [] }
        let stem = lower.dropLast(ending.count)
        var consonants = stem
        while consonants.last == "a" { consonants.removeLast() } // "chesthunnaav"
        let isVerb = ["un", "in", "nn", "t", "th", "s", "sh"].contains { consonants.hasSuffix($0) }
        return isVerb ? [String(stem) + "ava", String(stem) + "aru"] : []
    }
}

/// The letters of Telugu words in English spelling: a letter-trigram table (`te_Latn.letters`, 20 KB, memory-mapped,
/// built by tools/build_telugu_letters.py).
final class TeluguLetters: @unchecked Sendable {
    private static let headerBytes = 16
    private static let symbols = 27 // the word boundary, then a-z
    private let data: NSData
    private let table: UnsafePointer<UInt8>
    private let scale: Double

    init?(url: URL) {
        guard let data = try? NSData(contentsOf: url, options: .alwaysMapped),
              data.length == Self.headerBytes + Self.symbols * Self.symbols * Self.symbols else { return nil }
        let bytes = data.bytes
        func field(_ i: Int) -> UInt32 { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)) }
        guard field(0) == 0x5254_4C54 /* "TLTR" */, field(1) == 1, field(2) > 0 else { return nil }
        self.data = data
        table = (bytes + Self.headerBytes).assumingMemoryBound(to: UInt8.self)
        scale = Double(field(2))
    }

    static func bundled() -> TeluguLetters? {
        for bundle in [Bundle(for: TeluguLetters.self), Bundle.main] {
            if let url = bundle.url(forResource: "te_Latn", withExtension: "letters"), let letters = TeluguLetters(url: url) {
                return letters
            }
        }
        return nil
    }

    /// −ln P(the word's letters) as a Telugu word; nil for a word with anything but a-z.
    func nats(_ word: String) -> Double? {
        var a = 0, b = 0, sum = 0, count = 0
        for byte in word.utf8 {
            let c: Int
            switch byte {
            case 0x61...0x7A: c = Int(byte) - 0x60
            case 0x41...0x5A: c = Int(byte) - 0x40
            default: return nil
            }
            sum += Int(table[(a * Self.symbols + b) * Self.symbols + c])
            (a, b, count) = (b, c, count + 1)
        }
        guard count > 0 else { return nil }
        return Double(sum + Int(table[(a * Self.symbols + b) * Self.symbols])) / scale
    }

    /// Nats a letter may cost in a word that looks Telugu: two thirds of the Telugu words our list lacks are under it, and
    /// about one English slip in a hundred.
    static let teluguNatsPerLetter = 2.3

    /// Nats a letter costs in a word no one writes in Telugu: of our unlisted spellings with a listed twin 6 in 115 are over
    /// it, and "wathc" is at 6.8.
    static let unlikelyNatsPerLetter = 3.2

    func isUnlikely(_ word: String) -> Bool {
        guard word.utf8.count >= 4, let nats = nats(word) else { return false } // three letters say too little ("nen")
        return nats / Double(word.utf8.count + 1) > Self.unlikelyNatsPerLetter
    }

    /// Whether a word that no list has looks Telugu ("chesthunnava", not "wathc"). Too little to go on under 4 letters.
    func looksTelugu(_ word: String) -> Bool {
        guard word.utf8.count >= 4, let nats = nats(word) else { return false }
        return nats / Double(word.utf8.count + 1) < Self.teluguNatsPerLetter
    }
}
