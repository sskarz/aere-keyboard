import Foundation

// Spoken punctuation in Spanish, French, German and Portuguese for `SpokenSymbols` ("coma", "punto", "virgule",
// "Komma", "vírgula", "nueva línea", …). The words and the guards that keep "el punto de vista" or "le point" prose are
// ported from Hex (anomalyco/hex, MIT: `ios/HEXShared/Formatting/SpokenPunctuation.swift`'s tables; see
// THIRD_PARTY_NOTICES.md). English keeps its own tables exactly as they were (`Vocabulary.english` is built from the
// statics in SpokenSymbols.swift). Emoji names stay English only.

extension SpokenSymbols {
    /// One language's spoken punctuation and the context words that keep a command word prose.
    struct Vocabulary {
        let code: String
        let commands: [Command]
        let faceCommands: [Command]
        let emojiTriggers: Set<String>
        /// Words before a command word that make it a noun ("el punto", "la virgule").
        let determiners: Set<String>
        let qualifiers: [String: Set<String>]
        /// Words after a command word that make it a noun ("punto de vista", "point de vue").
        let continuations: Set<String>
        /// Prefixes of the next word that do the same ("d'", French's "point d'eau").
        let continuationPrefixes: [String]
        let dashMotion: Set<String>
        let functionWords: Set<String>
        /// Phrases that close a quote: a toggling "quote" word opens only when one of them follows.
        let closingQuotePhrases: [[String]]
        let toggleQuotes: Set<[String]>
        /// Commands that end a sentence only before a clause start ("punto", "point", "Punkt", "ponto").
        let strict: Set<[String]>
        let starters: Set<String>
        let starterPrefixes: [String]
        let capitalizesSentences: Bool
        let capitalMidCommandIsName: Bool
        /// Opening and closing marks besides English's ( [ “ " ) ] that take no space inside.
        let extraOpeners: String
        let extraClosers: String
        let triggerWords: Set<String>

        var isEnglish: Bool { code == "en" }

        /// Curly apostrophes as straight ones ("d’interrogation").
        func normalized(_ word: String) -> String { word.replacingOccurrences(of: "’", with: "'") }

        static func forLanguage(_ code: String?) -> Vocabulary {
            switch code.flatMap({ Locale(identifier: $0).language.languageCode?.identifier }) {
            case "es": return spanish
            case "fr": return french
            case "de": return german
            case "pt": return portuguese
            default: return english
            }
        }

        static let english = Vocabulary(
            code: "en", commands: SpokenSymbols.commands, faceCommands: SpokenSymbols.faceCommands,
            emojiTriggers: SpokenSymbols.emojiTriggers, determiners: SpokenSymbols.determiners,
            qualifiers: SpokenSymbols.qualifiers, continuations: SpokenSymbols.continuations, continuationPrefixes: [],
            dashMotion: SpokenSymbols.dashMotion, functionWords: SpokenSymbols.functionWords,
            closingQuotePhrases: [["unquote"], ["close", "quote"], ["end", "quote"]], toggleQuotes: [["quote"]],
            strict: [], starters: [], starterPrefixes: [], capitalizesSentences: true, capitalMidCommandIsName: true,
            extraOpeners: "", extraClosers: "", triggerWords: SpokenSymbols.triggerWords
        )

        /// A language's table: phrases with their symbol and placement, longest first.
        init(code: String, phrases: [(String, String, Placement)], strict: [String], toggle: [String] = [],
             closers: [String] = [], determiners: [String], continuations: [String], continuationPrefixes: [String] = [],
             functionWords: [String], starters: [String], starterPrefixes: [String] = [],
             capitalizesSentences: Bool = true, extraOpeners: String, extraClosers: String) {
            func words(_ phrase: String) -> [String] { phrase.lowercased().split(separator: " ").map(String.init) }
            let commands = phrases.map { Command(words: words($0.0), symbol: $0.1, placement: $0.2) }
                .sorted { $0.words.count > $1.words.count }
            self.init(code: code, commands: commands, faceCommands: [], emojiTriggers: [],
                      determiners: Set(determiners), qualifiers: [:], continuations: Set(continuations),
                      continuationPrefixes: continuationPrefixes, dashMotion: [], functionWords: Set(functionWords),
                      closingQuotePhrases: closers.map(words), toggleQuotes: Set(toggle.map(words)),
                      strict: Set(strict.map(words)), starters: Set(starters), starterPrefixes: starterPrefixes,
                      capitalizesSentences: capitalizesSentences, capitalMidCommandIsName: capitalizesSentences,
                      extraOpeners: extraOpeners, extraClosers: extraClosers,
                      triggerWords: Set(commands.flatMap(\.words)))
        }

        init(code: String, commands: [Command], faceCommands: [Command], emojiTriggers: Set<String>,
             determiners: Set<String>, qualifiers: [String: Set<String>], continuations: Set<String>,
             continuationPrefixes: [String], dashMotion: Set<String>, functionWords: Set<String>,
             closingQuotePhrases: [[String]], toggleQuotes: Set<[String]>, strict: Set<[String]>, starters: Set<String>,
             starterPrefixes: [String], capitalizesSentences: Bool, capitalMidCommandIsName: Bool,
             extraOpeners: String, extraClosers: String, triggerWords: Set<String>) {
            self.code = code
            self.commands = commands
            self.faceCommands = faceCommands
            self.emojiTriggers = emojiTriggers
            self.determiners = determiners
            self.qualifiers = qualifiers
            self.continuations = continuations
            self.continuationPrefixes = continuationPrefixes
            self.dashMotion = dashMotion
            self.functionWords = functionWords
            self.closingQuotePhrases = closingQuotePhrases
            self.toggleQuotes = toggleQuotes
            self.strict = strict
            self.starters = starters
            self.starterPrefixes = starterPrefixes
            self.capitalizesSentences = capitalizesSentences
            self.capitalMidCommandIsName = capitalMidCommandIsName
            self.extraOpeners = extraOpeners
            self.extraClosers = extraClosers
            self.triggerWords = triggerWords
        }

        // MARK: Spanish

        static let spanish = Vocabulary(
            code: "es",
            phrases: [
                ("nuevo párrafo", "\n\n", .lineBreak), ("punto y aparte", ".\n\n", .lineBreak),
                ("nueva línea", "\n", .lineBreak), ("salto de línea", "\n", .lineBreak),
                ("punto y coma", ";", .closing), ("punto y seguido", ".", .closing), ("punto final", ".", .closing),
                ("punto", ".", .closing), ("coma", ",", .closing), ("dos puntos", ":", .closing),
                ("abrir signo de interrogación", "¿", .opening), ("abre signo de interrogación", "¿", .opening),
                ("abrir interrogación", "¿", .opening),
                ("cerrar signo de interrogación", "?", .closing), ("cierra signo de interrogación", "?", .closing),
                ("cerrar interrogación", "?", .closing), ("signo de interrogación", "?", .closing),
                ("signo de pregunta", "?", .closing),
                ("abrir signo de exclamación", "¡", .opening), ("abre signo de exclamación", "¡", .opening),
                ("abrir exclamación", "¡", .opening),
                ("cerrar signo de exclamación", "!", .closing), ("cierra signo de exclamación", "!", .closing),
                ("cerrar exclamación", "!", .closing), ("signo de exclamación", "!", .closing),
                ("signo de admiración", "!", .closing),
                ("abrir comillas", "“", .opening), ("abre comillas", "“", .opening),
                ("cerrar comillas", "”", .closing), ("cierra comillas", "”", .closing), ("comillas", "“", .opening),
                ("abrir paréntesis", "(", .opening), ("abre paréntesis", "(", .opening),
                ("cerrar paréntesis", ")", .closing), ("cierra paréntesis", ")", .closing),
                ("puntos suspensivos", "…", .closing), ("guion", "-", .joining), ("arroba", "@", .joining),
                ("punto com", ".com", .joining), ("hashtag", "#", .prefix),
            ],
            strict: ["punto"], toggle: ["comillas"], closers: ["cerrar comillas", "cierra comillas"],
            determiners: [
                "el", "la", "los", "las", "un", "una", "unos", "unas", "este", "esta", "ese", "esa", "aquel", "aquella",
                "mi", "mis", "tu", "tus", "su", "sus", "nuestro", "nuestra", "cada", "otro", "otra", "ningún", "ninguna",
                "algún", "alguna", "del", "al", "de", "buen", "gran", "mismo", "misma", "primer", "último", "tercer",
                "cuyo", "cuya", "a", "en", "con", "por", "para", "sin", "entre", "sobre", "hasta", "desde",
            ],
            continuations: [
                "de", "del", "es", "era", "fue", "son", "está", "estaba", "para", "en", "que", "medio", "muerto",
                "fuerte", "débil", "clave", "crítico", "cardinal", "cardinales", "culminante", "neutro", "exacto",
            ],
            functionWords: ["es", "y", "o", "de", "el", "la", "en", "a", "que"],
            starters: [
                "yo", "tú", "ella", "nosotros", "nosotras", "ellos", "ellas", "usted", "ustedes", "y", "pero", "o",
                "entonces", "porque", "también", "gracias", "por", "nos", "te", "me", "se", "que", "qué", "como",
                "cómo", "cuando", "donde", "hola", "sí", "si", "no", "vale", "bueno", "oye", "saludos", "espero", "ya",
                "pues", "luego", "después", "tengo", "estoy", "voy", "vamos", "llego", "quiero", "besos", "abrazos",
                "hasta", "adiós", "chao", "mira", "claro",
            ],
            extraOpeners: "¿¡“", extraClosers: "”"
        )

        // MARK: French

        static let french = Vocabulary(
            code: "fr",
            phrases: [
                ("nouveau paragraphe", "\n\n", .lineBreak), ("nouvelle ligne", "\n", .lineBreak),
                ("à la ligne", "\n", .lineBreak), ("retour à la ligne", "\n", .lineBreak),
                ("point à la ligne", ".\n", .lineBreak),
                ("point virgule", ";", .closing), ("point-virgule", ";", .closing),
                ("point d'interrogation", "?", .closing), ("point d'exclamation", "!", .closing),
                ("points de suspension", "…", .closing), ("point final", ".", .closing), ("point", ".", .closing),
                ("virgule", ",", .closing), ("deux points", ":", .closing), ("deux-points", ":", .closing),
                ("ouvrir les guillemets", "«", .opening), ("ouvrez les guillemets", "«", .opening),
                ("ouvrir guillemets", "«", .opening), ("ouvrez guillemets", "«", .opening),
                ("fermer les guillemets", "»", .closing), ("fermez les guillemets", "»", .closing),
                ("fermer guillemets", "»", .closing), ("fermez guillemets", "»", .closing),
                ("fin des guillemets", "»", .closing), ("guillemets", "«", .opening),
                ("ouvrir la parenthèse", "(", .opening), ("ouvrez la parenthèse", "(", .opening),
                ("ouvrir parenthèse", "(", .opening), ("ouvrez parenthèse", "(", .opening),
                ("fermer la parenthèse", ")", .closing), ("fermez la parenthèse", ")", .closing),
                ("fermer parenthèse", ")", .closing), ("fermez parenthèse", ")", .closing),
                ("tiret", "–", .spaced), ("trait d'union", "-", .joining), ("arobase", "@", .joining),
                ("point com", ".com", .joining), ("hashtag", "#", .prefix),
            ],
            strict: ["point"], toggle: ["guillemets"],
            closers: ["fermer les guillemets", "fermez les guillemets", "fermer guillemets", "fermez guillemets",
                      "fin des guillemets"],
            determiners: [
                "le", "la", "les", "l'", "un", "une", "des", "du", "de", "d'", "ce", "cet", "cette", "ces", "mon", "ma",
                "mes", "ton", "ta", "tes", "son", "sa", "ses", "notre", "nos", "votre", "vos", "leur", "leurs", "aucun",
                "aucune", "chaque", "quel", "quelle", "quelque", "au", "aux", "bon", "mauvais", "dernier", "premier",
                "seul", "petit", "grand", "gros", "même", "d'un", "d'une", "qu'un", "qu'une", "l'un", "à", "en", "sur",
                "par", "pour", "avec", "sans", "dans", "entre", "vers", "chez", "ne", "n'",
            ],
            continuations: [
                "de", "du", "des", "est", "était", "sont", "important", "importante", "essentiel", "principal",
                "central", "faible", "fort", "commun", "précis", "crucial", "culminant", "clé", "mort", "noir", "chaud",
                "flottante", "décimale",
            ],
            continuationPrefixes: ["d'", "d’"],
            functionWords: ["est", "et", "ou", "de", "le", "la", "les", "à", "en", "que"],
            starters: [
                "je", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles", "ce", "ça", "et", "mais", "ou", "donc",
                "alors", "puis", "parce", "merci", "bonjour", "bonsoir", "salut", "coucou", "oui", "non", "à",
                "bisous", "bises", "si", "quand", "comment", "pourquoi", "où", "qui", "que", "voilà", "ok",
                "cordialement", "bonne", "bonnes", "d'accord", "désolé", "désolée",
            ],
            starterPrefixes: ["j'", "c'", "qu'", "n'", "s'", "m'", "t'", "j’", "c’", "qu’", "n’", "s’", "m’", "t’"],
            extraOpeners: "«", extraClosers: "»"
        )

        // MARK: German

        static let german = Vocabulary(
            code: "de",
            phrases: [
                ("neuer absatz", "\n\n", .lineBreak), ("neue zeile", "\n", .lineBreak), ("zeilenumbruch", "\n", .lineBreak),
                ("komma", ",", .closing), ("punkt", ".", .closing), ("fragezeichen", "?", .closing),
                ("ausrufezeichen", "!", .closing), ("ausrufungszeichen", "!", .closing),
                ("doppelpunkt", ":", .closing), ("semikolon", ";", .closing), ("strichpunkt", ";", .closing),
                ("auslassungspunkte", "…", .closing), ("punkt punkt punkt", "…", .closing),
                ("anführungszeichen unten", "„", .opening), ("anführungszeichen auf", "„", .opening),
                ("anführungszeichen oben", "“", .closing), ("anführungszeichen zu", "“", .closing),
                ("abführungszeichen", "“", .closing), ("anführungszeichen", "„", .opening),
                ("klammer auf", "(", .opening), ("öffnende klammer", "(", .opening),
                ("klammer zu", ")", .closing), ("schließende klammer", ")", .closing),
                ("gedankenstrich", "–", .spaced), ("bindestrich", "-", .joining),
                ("at-zeichen", "@", .joining), ("at zeichen", "@", .joining), ("klammeraffe", "@", .joining),
                ("hashtag", "#", .prefix),
            ],
            strict: ["punkt"], toggle: ["anführungszeichen"],
            closers: ["anführungszeichen oben", "anführungszeichen zu", "abführungszeichen"],
            determiners: [
                "der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "einer", "eines", "kein",
                "keine", "keinen", "keinem", "keiner", "mein", "meine", "meinen", "meinem", "meiner", "dein", "deine",
                "deinen", "sein", "seine", "seinen", "seinem", "ihr", "ihre", "ihren", "ihrem", "unser", "unsere",
                "unseren", "euer", "eure", "dieser", "diese", "dieses", "diesen", "diesem", "jeder", "jede", "jedes",
                "jeden", "welcher", "welche", "welches", "zum", "zur", "im", "am", "um", "beim", "vom", "ins", "ans",
                "springende", "mit", "ohne", "für", "auf", "an", "in", "nach", "vor", "bei", "von", "zu", "aus",
            ],
            continuations: [
                "ist", "war", "sind", "waren", "hat", "hatte", "für", "der", "des", "von", "auf", "eins", "zwei", "drei",
                "vier", "fünf", "sechs", "sieben", "acht", "neun", "zehn", "elf", "zwölf", "uhr",
            ],
            functionWords: ["ist", "und", "oder", "der", "die", "das", "in", "zu"],
            starters: [
                "ich", "du", "er", "sie", "es", "wir", "ihr", "und", "aber", "oder", "dann", "also", "denn", "weil",
                "danke", "bitte", "hallo", "hi", "hey", "ja", "nein", "bis", "viele", "liebe", "lieber", "gruß",
                "grüße", "wie", "was", "wann", "wo", "warum", "wer", "wenn", "dass", "ok", "okay", "mal", "sorry",
                "tschüss", "schöne", "schönen", "mach", "machs",
            ],
            capitalizesSentences: false, extraOpeners: "„", extraClosers: "“"
        )

        // MARK: Portuguese

        static let portuguese = Vocabulary(
            code: "pt",
            phrases: [
                ("novo parágrafo", "\n\n", .lineBreak), ("nova linha", "\n", .lineBreak),
                ("ponto parágrafo", ".\n\n", .lineBreak),
                ("ponto e vírgula", ";", .closing), ("ponto de interrogação", "?", .closing),
                ("ponto de exclamação", "!", .closing), ("ponto final", ".", .closing), ("ponto", ".", .closing),
                ("vírgula", ",", .closing), ("dois pontos", ":", .closing), ("reticências", "…", .closing),
                ("abre aspas", "“", .opening), ("abrir aspas", "“", .opening),
                ("fecha aspas", "”", .closing), ("fechar aspas", "”", .closing), ("aspas", "“", .opening),
                ("abre parênteses", "(", .opening), ("abrir parênteses", "(", .opening),
                ("fecha parênteses", ")", .closing), ("fechar parênteses", ")", .closing),
                ("travessão", "—", .joining), ("hífen", "-", .joining), ("arroba", "@", .joining),
                ("ponto com", ".com", .joining), ("hashtag", "#", .prefix),
            ],
            strict: ["ponto"], toggle: ["aspas"], closers: ["fecha aspas", "fechar aspas"],
            determiners: [
                "o", "a", "os", "as", "um", "uma", "uns", "umas", "este", "esta", "esse", "essa", "aquele", "aquela",
                "meu", "minha", "teu", "tua", "seu", "sua", "nosso", "nossa", "cada", "outro", "outra", "nenhum",
                "nenhuma", "algum", "alguma", "do", "da", "no", "na", "ao", "de", "em", "com", "por", "para", "sem",
                "bom", "mesmo", "mesma", "primeiro", "último",
            ],
            continuations: [
                "de", "do", "da", "é", "era", "foi", "são", "está", "estava", "para", "em", "que", "morto", "fraco",
                "forte", "crítico", "cardeal", "cardeais", "culminante", "neutro", "exato",
            ],
            functionWords: ["é", "e", "ou", "de", "o", "a", "em", "que"],
            starters: [
                "eu", "tu", "você", "vocês", "ele", "ela", "nós", "eles", "elas", "e", "mas", "ou", "então", "porque",
                "também", "obrigado", "obrigada", "por", "nos", "te", "me", "se", "que", "como", "quando", "onde",
                "olá", "oi", "sim", "não", "bom", "boa", "beijos", "abraços", "até", "tchau", "vamos", "vou", "estou",
                "tenho", "quero", "chego", "olha", "claro", "espero",
            ],
            extraOpeners: "“", extraClosers: "”"
        )
    }
}
