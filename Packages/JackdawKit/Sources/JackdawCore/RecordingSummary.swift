import Foundation
import NaturalLanguage

/// A short summary and action items generated from a recording's transcript on the device.
///
/// Derived twice over (from a machine transcript, by a machine), so it is never signed and is
/// never shown as part of the recording. The person can edit it; `edited` says so.
public struct GeneratedSummary: Codable, Hashable, Sendable {
    public enum Method: String, Codable, Sendable {
        /// Written by Apple's on-device language model (Apple Intelligence).
        case onDeviceModel
        /// Sentences picked from the transcript by `ExtractiveSummarizer`.
        case keySentences
    }

    public var summary: String
    public var actionItems: [String]
    public var method: Method
    public var createdAt: Date
    /// The recording the transcript came from, as in `Transcript.sourceSHA256`.
    public var sourceSHA256: String
    /// The person changed the generated text.
    public var edited: Bool

    public init(summary: String, actionItems: [String], method: Method, createdAt: Date, sourceSHA256: String, edited: Bool = false) {
        self.summary = summary
        self.actionItems = actionItems
        self.method = method
        self.createdAt = createdAt
        self.sourceSHA256 = sourceSHA256
        self.edited = edited
    }

    /// How it was made, in plain words, for the label beside it.
    public var methodDescription: String {
        switch method {
        case .onDeviceModel: "Written by Apple Intelligence on this iPhone"
        case .keySentences: "Key sentences picked on this iPhone"
        }
    }
}

/// The summary used where Apple's on-device model is not available: the transcript's own
/// sentences, never new words. Key sentences are the ones whose content words recur most;
/// action items are sentences with a date or time, an obligation ("need to", "must") or a
/// sentence that starts with an action verb. The cue words are English; dates and times are
/// found in any language the system's date detector reads.
public enum ExtractiveSummarizer {
    public struct Result: Equatable, Sendable {
        public var keySentences: [String]
        public var actionItems: [String]

        public init(keySentences: [String], actionItems: [String]) {
            self.keySentences = keySentences
            self.actionItems = actionItems
        }
    }

    public static func summarize(_ text: String, maxSentences: Int = 3, maxActionItems: Int = 5) -> Result {
        let all = sentences(in: text)
        guard !all.isEmpty else { return Result(keySentences: [], actionItems: []) }
        return Result(keySentences: keySentences(all, count: maxSentences),
                      actionItems: Array(all.filter(isActionItem).prefix(maxActionItems)))
    }

    static func sentences(in text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex)
            .map { text[$0].trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// The `count` highest-scoring sentences, in the order they were spoken.
    static func keySentences(_ sentences: [String], count: Int) -> [String] {
        guard sentences.count > count else { return sentences }
        let words = sentences.map(contentWords)
        var frequency: [String: Int] = [:]
        for list in words { for word in Set(list) { frequency[word, default: 0] += 1 } }
        let top = Double(frequency.values.max() ?? 1)
        let scores = words.map { list -> Double in
            guard !list.isEmpty else { return 0 }
            let total = list.reduce(0) { $0 + Double(frequency[$1] ?? 0) / top }
            // Square root: a long sentence earns a little for its length, not all of it.
            return total / Double(list.count).squareRoot()
        }
        let chosen = scores.indices
            .sorted { scores[$0] != scores[$1] ? scores[$0] > scores[$1] : $0 < $1 }
            .prefix(count)
            .sorted()
        return chosen.map { sentences[$0] }
    }

    /// Lowercased nouns, verbs and adjectives (any word of four letters or more where the
    /// language has no tagger), without the commonest English function words.
    static func contentWords(_ sentence: String) -> [String] {
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = sentence
        var words: [String] = []
        tagger.enumerateTags(in: sentence.startIndex..<sentence.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitPunctuation, .omitWhitespace, .omitOther]) { tag, range in
            let word = sentence[range].lowercased()
            guard !stopWords.contains(word) else { return true }
            switch tag {
            case .noun?, .verb?, .adjective?: words.append(word)
            case nil, .otherWord?: if word.count >= 4 { words.append(word) }
            default: break
            }
            return true
        }
        return words
    }

    static func isActionItem(_ sentence: String) -> Bool {
        let range = NSRange(sentence.startIndex..., in: sentence)
        if obligation.firstMatch(in: sentence, range: range) != nil { return true }
        if let first = sentence.split(whereSeparator: { !$0.isLetter && $0 != "'" }).first,
           actionVerbs.contains(first.lowercased()) { return true }
        return dateDetector?.firstMatch(in: sentence, range: range) != nil
    }

    private static let obligation = try! NSRegularExpression(  // swiftlint:disable:this force_try
        pattern: #"\b(need|needs|have|has|got) to\b|\bmust\b|\bshould\b|\bremember to\b|\bmake sure\b|\bdon['’]t forget\b|\blet['’]s\b|\bfollow up\b|\bdeadline\b|\b(i|we|you|they|he|she)(['’]ll| will)\b|\bplease\b|\baction item"#,
        options: [.caseInsensitive]
    )

    private static let dateDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)

    private static let actionVerbs: Set<String> = [
        "call", "email", "send", "schedule", "book", "check", "confirm", "pay", "sign", "submit", "bring", "ask",
        "tell", "write", "buy", "fix", "review", "prepare", "contact", "remind", "arrange", "cancel", "renew",
        "return", "collect", "file", "text", "phone", "meet", "find", "get", "take", "print", "share", "update"
    ]

    private static let stopWords: Set<String> = [
        "the", "a", "an", "and", "or", "but", "is", "are", "was", "were", "be", "been", "being", "have", "has",
        "had", "do", "does", "did", "will", "would", "could", "should", "can", "may", "might", "must", "shall",
        "it", "its", "this", "that", "these", "those", "there", "here", "then", "than", "so", "just", "very",
        "really", "also", "about", "what", "which", "who", "when", "where", "how", "why", "yes", "yeah", "okay",
        "know", "think", "thing", "things", "said", "says", "say", "going", "get", "got", "like", "well", "right"
    ]
}
