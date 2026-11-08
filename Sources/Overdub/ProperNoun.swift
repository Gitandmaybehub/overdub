import Foundation
import NaturalLanguage
import FoundationModels

/// Decides if a word deserves a capital when the plain rules cannot tell.
/// Two stages, cheapest first:
///   1. NLTagger, built into macOS, about 10ms, catches obvious names.
///   2. Apple's on-device model, about 800ms, catches the rest.
/// Stage 2 only runs when stage 1 says no, so the common path stays instant.
enum ProperNoun {

    /// Words a recogniser hears constantly that are never proper nouns.
    /// Skipping the model for these keeps the fast path fast.
    private static let common: Set<String> = [
        "a", "an", "the", "and", "or", "but", "if", "so", "to", "of", "in", "on",
        "at", "for", "with", "from", "by", "is", "was", "are", "were", "be",
        "yes", "no", "not", "this", "that", "it", "he", "she", "they", "we", "you",
        "donut", "cake", "coffee", "phone", "car", "dog", "cat", "house", "work",
        "today", "tomorrow", "now", "here", "there", "good", "bad", "great"
    ]

    /// Fast, offline, zero download.
    static func taggerSaysName(_ word: String, sentence: String) -> Bool {
        if common.contains(word.lowercased()) { return false }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = sentence
        var hit = false
        tagger.enumerateTags(in: sentence.startIndex..<sentence.endIndex,
                             unit: .word, scheme: .nameType,
                             options: [.omitPunctuation, .omitWhitespace, .joinNames]) { tag, range in
            if String(sentence[range]).lowercased() == word.lowercased(),
               let t = tag, [.personalName, .placeName, .organizationName].contains(t) {
                hit = true
                return false
            }
            return true
        }
        return hit
    }

    /// Slow path. Only called when the tagger is unsure and the word is unusual.
    static func modelSaysName(_ word: String, sentence: String) async -> Bool {
        guard case .available = SystemLanguageModel.default.availability else { return false }
        let session = LanguageModelSession(instructions:
            "You judge capitalisation for a dictation tool. Answer with exactly one word: yes or no.")
        let prompt = """
        Sentence: \(sentence)
        Is the word "\(word)" a proper noun that must be capitalised in the middle of this sentence?
        """
        guard let reply = try? await session.respond(to: prompt) else { return false }
        return String(reply.content).lowercased().hasPrefix("y")
    }

    /// Both stages. Budgeted so a hung model never blocks the paste.
    static func check(_ word: String, sentence: String) async -> Bool {
        if taggerSaysName(word, sentence: sentence) { return true }
        if common.contains(word.lowercased()) { return false }
        return await withTimeout(seconds: 1.5) { await modelSaysName(word, sentence: sentence) } ?? false
    }

    private static func withTimeout<T: Sendable>(seconds: Double,
                                                 _ work: @Sendable @escaping () async -> T) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
