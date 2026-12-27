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

    /// Inspect only the edited token. A different occurrence can be a name
    /// even when this one is a verb, as in "Mark told me to mark the box".
    static func taggerSaysName(_ word: String, sentence: String, at offset: Int) -> Bool {
        guard !common.contains(word.lowercased()), offset < sentence.count else { return false }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = sentence
        let index = sentence.index(sentence.startIndex, offsetBy: offset)
        let (tag, range) = tagger.tag(at: index, unit: .word, scheme: .nameType)
        guard let tag, sentence[range].lowercased() == word.lowercased() else { return false }
        return [.personalName, .placeName, .organizationName].contains(tag)
    }

    /// Preserve an already capitalized phrase only if the first two words
    /// are tagged together, not merely because the second is a name.
    static func startsWithName(_ body: String, in ctx: EditContext, lead: String, trail: String) -> Bool {
        guard body.first?.isUppercase == true else { return false }
        let words = body.split(maxSplits: 2, whereSeparator: { $0.isWhitespace })
        guard words.count >= 2, words[1].first?.isUppercase == true else { return false }
        let prefix = String(body.prefix(200))
        let left = String(ctx.before.suffix(200)) + lead
        let sentence = left + prefix + trail + ctx.after.prefix(200)
        let start = sentence.index(sentence.startIndex, offsetBy: left.count)
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = sentence
        var named = false
        tagger.enumerateTags(in: start..<sentence.endIndex, unit: .word, scheme: .nameType,
                             options: [.joinNames]) { tag, range in
            if let tag, [.personalName, .placeName, .organizationName].contains(tag),
               range.lowerBound == start, sentence[range].count > words[0].count + 1 { named = true }
            return false
        }
        return named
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

    /// The words around the caret, not the whole field. Sending the whole
    /// field broke both stages on a long document: past about 16k characters
    /// the model refuses the prompt (4096 token window), so a name there was
    /// never capitalised, and building that prompt ignores cancellation, so
    /// the 1.5s cap did not hold and the paste waited 2 to 4 seconds.
    static func around(_ word: String, before: String, after: String, reach: Int = 200) -> String {
        String(before.suffix(reach)) + word + String(after.prefix(reach))
    }

    /// Both stages. Budgeted so a hung model never blocks the paste.
    static func check(_ word: String, shaped: String, in ctx: EditContext) async -> Bool {
        let sentence = around(shaped, before: ctx.before, after: ctx.after)
        guard let range = shaped.range(of: word) else { return false }
        let offset = ctx.before.suffix(200).count + shaped[..<range.lowerBound].count
        if taggerSaysName(word, sentence: sentence, at: offset) { return true }
        if common.contains(word.lowercased()) { return false }
        return await withTimeout(seconds: 1.5) { await modelSaysName(word, sentence: sentence) } ?? false
    }

    /// First of the work or the deadline. A task group cannot do this: it
    /// waits for every child before it returns, so a model call that ignores
    /// cancellation held the paste until it finished, past the cap. The work
    /// runs in its own task here, and whichever side finishes first answers.
    static func withTimeout<T: Sendable>(seconds: Double,
                                         _ work: @Sendable @escaping () async -> T) async -> T? {
        let race = FirstAnswer<T>()
        return await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
            race.wait(c)
            let job = Task { await work() }
            let timer = Task {
                try? await Task.sleep(for: .seconds(seconds))
                if race.answer(nil) { job.cancel() }
            }
            Task { if race.answer(await job.value) { timer.cancel() } }
        }
    }
}

/// Resumes one continuation exactly once, with whichever answer arrives first.
private final class FirstAnswer<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<T?, Never>?

    func wait(_ c: CheckedContinuation<T?, Never>) {
        lock.withLock { waiting = c }
    }

    /// True when this answer was the first and was delivered.
    @discardableResult
    func answer(_ value: T?) -> Bool {
        let c: CheckedContinuation<T?, Never>? = lock.withLock {
            defer { waiting = nil }
            return waiting
        }
        c?.resume(returning: value)
        return c != nil
    }
}
