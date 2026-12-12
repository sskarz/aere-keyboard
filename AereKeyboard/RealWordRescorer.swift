import Foundation

/// Context rescoring of correctly spelled words: a slip that lands on another vocabulary word ("give" → "five",
/// "link" → "kink", "now" → "mow"). The spelling check can't see these, so the decision is the noisy channel's
/// (Mays, Damerau & Mercer 1991): the typed word competes with its spatially close vocabulary neighbours, each scored
/// by how well the taps fit it and how likely the context makes it, and the typed word keeps a strong prior.
///
/// Two places use it (docs/research/real-word-correction.md):
/// - **The word being committed, left context only** (`TextPredictionEngine.realWordCorrection`): only with the
///   neural next-word model's distribution for this context (cached at the word boundary, so free here), mixed with
///   the 4-gram like the prediction bar. The n-gram alone is too weak a judge on the left side.
/// - **The previous word, once the next one is typed** (the joint decision, `retroactiveCorrection`): the right
///   word is the strong evidence ("five me" → "give me"). This file supplies its constants for a correctly spelled
///   earlier word.
///
/// Candidates are the decoder's bounded trie search (`AutocorrectDecoder.corrections`, at most
/// `candidateLimit`, edits up to `maxChannel`), run on the background worker as part of the word's analysis.
enum RealWordRescorer {
    nonisolated(unsafe) static var enabled = true
    /// Channel costs are scaled by this before they meet the language model (nats = weight · units / λ). Below 1
    /// the taps count a little less than in the non-word decision: a real word's taps already landed on keys, so
    /// the channel's evidence between two real readings is weaker than its evidence against a garbled one.
    nonisolated(unsafe) static var channelWeight = 0.7
    /// Largest edit considered from a correctly spelled word (channel units: one substitution, plus room for a seam tap).
    nonisolated(unsafe) static var maxChannel = 1.2
    /// Alternatives kept per word (the literal included).
    nonisolated(unsafe) static var candidateLimit = 8
    /// The word being committed: how much better (nats) the best alternative must score on its left context.
    nonisolated(unsafe) static var leftMarginNats = 5.0
    /// Extra margin for one- and two-letter words (often deliberate, and their neighbours are all common).
    nonisolated(unsafe) static var shortWordExtraNats = 0.0
    /// The earlier word in the joint decision (with its right neighbour): margin and age penalty in nats.
    nonisolated(unsafe) static var jointMarginNats = 2.0
    /// The earlier word's replacement needs an observed bigram with the word on its left as well.
    nonisolated(unsafe) static var jointNeedsLeftBigram = false

    /// One reading of the typed word: its id, its channel cost (units) and ln P(word | left context).
    struct Reading {
        let id: Int
        let display: String
        let channel: Double
        let logProb: Double
    }

    /// Nats by which `alt` beats `literal`: the channel difference (scaled) plus the language-model difference.
    static func gain(of alt: Reading, over literal: Reading) -> Double {
        let lambda = AutocorrectDecoder.lmWeight
        return channelWeight * (literal.channel - alt.channel) / lambda + (alt.logProb - literal.logProb)
    }

    /// The alternative to commit instead of the typed word, or nil to keep it. `literal` is the typed word's own
    /// reading (its channel is what its taps cost: a seam tap makes it nonzero).
    static func best(literal: Reading, alternatives: [Reading], typedLength: Int, marginNats: Double) -> Reading? {
        var best: (r: Reading, g: Double)?
        for alt in alternatives where alt.id != literal.id && alt.channel <= maxChannel {
            let g = gain(of: alt, over: literal)
            if best == nil || g > best!.g { best = (alt, g) }
        }
        guard let best else { return nil }
        let margin = marginNats + (typedLength <= 2 ? shortWordExtraNats : 0)
        return best.g >= margin ? best.r : nil
    }
}
