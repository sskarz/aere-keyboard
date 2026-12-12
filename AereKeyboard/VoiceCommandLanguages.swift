import Foundation

// Voice commands in Spanish, French, German and Portuguese: the core set (delete that, delete the last word, clear,
// clear all, undo, stop, send) said on its own, as `VoiceCommandParser` hears English ("borra eso", "efface ça",
// "lösch das", "apaga isso"). New line and new paragraph are spoken symbols (`SpokenSymbols.Vocabulary`). In another
// language the English phrases still work too ("send" is no Spanish word); the language's own win a clash. English
// alone uses `VoiceCommand.phrases` exactly as before.

extension VoiceCommand {
    /// The phrases for the language dictation is in now (`DictationLanguageRouter`).
    static var activePhrases: [String: VoiceCommand] { phrases(for: DictationLanguageRouter.currentCode) }

    static var activeLongestPhrase: Int { longestPhrase(for: DictationLanguageRouter.currentCode) }

    static func phrases(for code: String) -> [String: VoiceCommand] {
        switch code {
        case "es": return spanishAndEnglish
        case "fr": return frenchAndEnglish
        case "de": return germanAndEnglish
        case "pt": return portugueseAndEnglish
        default: return phrases
        }
    }

    static func longestPhrase(for code: String) -> Int {
        code == "en" ? longestPhrase : phrases(for: code).keys.map { $0.split(separator: " ").count }.max() ?? 1
    }

    /// Normalized as `VoiceCommandParser.normalized` does (lower case, letters and apostrophes, single spaces).
    static let spanish: [String: VoiceCommand] = [
        "borra eso": .deleteThat, "borrar eso": .deleteThat, "borra esto": .deleteThat, "elimina eso": .deleteThat,
        "bórralo": .deleteThat,
        "borra la última palabra": .deleteWord, "borrar la última palabra": .deleteWord, "borrar palabra": .deleteWord,
        "borra palabra": .deleteWord,
        "borra la frase": .clear, "borra la última frase": .clear, "borrar frase": .clear,
        "borra todo": .clearAll, "borrar todo": .clearAll, "elimina todo": .clearAll,
        "deshacer": .undo, "deshaz eso": .undo, "deshaz": .undo,
        "para": .stop, "parar": .stop, "detener": .stop, "detén el dictado": .stop, "deja de escuchar": .stop,
        "enviar": .send, "envía": .send, "envíalo": .send, "manda": .send, "mándalo": .send, "enviar mensaje": .send,
        "envía el mensaje": .send,
    ]

    static let french: [String: VoiceCommand] = [
        "efface ça": .deleteThat, "supprime ça": .deleteThat, "efface cela": .deleteThat, "efface ceci": .deleteThat,
        "efface le dernier mot": .deleteWord, "supprime le dernier mot": .deleteWord, "efface le mot": .deleteWord,
        "efface la phrase": .clear, "efface la dernière phrase": .clear, "supprime la phrase": .clear,
        "efface tout": .clearAll, "supprime tout": .clearAll, "tout effacer": .clearAll,
        "annule": .undo, "annuler": .undo, "annule ça": .undo,
        "arrête": .stop, "arrête la dictée": .stop, "arrête d'écouter": .stop, "stop": .stop,
        "envoie": .send, "envoyer": .send, "envoie le": .send, "envoie le message": .send, "envoyer le message": .send,
    ]

    static let german: [String: VoiceCommand] = [
        "lösch das": .deleteThat, "lösche das": .deleteThat, "das löschen": .deleteThat, "weg damit": .deleteThat,
        "letztes wort löschen": .deleteWord, "lösch das letzte wort": .deleteWord, "lösche das letzte wort": .deleteWord,
        "satz löschen": .clear, "letzten satz löschen": .clear, "lösch den satz": .clear,
        "alles löschen": .clearAll, "lösch alles": .clearAll, "lösche alles": .clearAll,
        "rückgängig": .undo, "rückgängig machen": .undo,
        "stopp": .stop, "stop": .stop, "diktat beenden": .stop, "hör auf": .stop,
        "senden": .send, "abschicken": .send, "schick ab": .send, "schick es ab": .send, "nachricht senden": .send,
        "absenden": .send,
    ]

    static let portuguese: [String: VoiceCommand] = [
        "apaga isso": .deleteThat, "apagar isso": .deleteThat, "apague isso": .deleteThat, "exclui isso": .deleteThat,
        "apaga a última palavra": .deleteWord, "apagar a última palavra": .deleteWord, "apagar palavra": .deleteWord,
        "apaga a frase": .clear, "apagar a frase": .clear, "apaga a última frase": .clear,
        "apaga tudo": .clearAll, "apagar tudo": .clearAll, "limpar tudo": .clearAll,
        "desfazer": .undo, "desfaz": .undo, "desfaz isso": .undo,
        "parar": .stop, "pare": .stop, "parar ditado": .stop, "para de ouvir": .stop,
        "enviar": .send, "envia": .send, "manda": .send, "enviar mensagem": .send, "manda a mensagem": .send,
    ]

    private static let spanishAndEnglish = phrases.merging(spanish) { _, own in own }
    private static let frenchAndEnglish = phrases.merging(french) { _, own in own }
    private static let germanAndEnglish = phrases.merging(german) { _, own in own }
    private static let portugueseAndEnglish = phrases.merging(portuguese) { _, own in own }
}
