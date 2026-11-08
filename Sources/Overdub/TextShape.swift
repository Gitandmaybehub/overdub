import Foundation

/// What the caret is sitting in when dictation fires.
/// The replaced field is the highlighted text, empty for a plain insertion.
struct EditContext {
    var before: String
    var after: String
    var replaced: String = ""
}

enum TextShape {

    static let terminators: Set<Character> = [".", "!", "?", "\u{2026}"]
    private static let openers: Set<Character> = ["\"", "'", "(", "[", "{", "\u{201C}", "\u{2018}"]

    /// Rewrites what the recogniser heard so it fits where it lands.
    /// isProperNoun is the only slow path, so it is called at most once,
    /// and only when the rules cannot decide on their own.
    static func fit(spoken: String,
                    in ctx: EditContext,
                    isProperNoun: (String, String) -> Bool = { _, _ in false }) -> String {

        let core = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { return "" }

        // Split the heard text into body and whatever punctuation trails it.
        let body = String(core.reversed().drop { terminators.contains($0) || $0 == "," }.reversed())
        guard !body.isEmpty else { return core }

        let tail = punctuation(for: core, ctx: ctx)
        let cased = applyCase(to: body, ctx: ctx, isProperNoun: isProperNoun)
        let (lead, trail) = edgeSpace(of: ctx.replaced)

        return lead + cased + tail + trail
    }

    // MARK: - trailing punctuation

    /// A replacement copies the shape of the words it replaces. That single
    /// rule kills the stray period, because the word cake never had one.
    private static func punctuation(for spoken: String, ctx: EditContext) -> String {
        if !ctx.replaced.isEmpty {
            let old = ctx.replaced.trimmingCharacters(in: .whitespacesAndNewlines)
            return String(old.reversed().prefix { terminators.contains($0) || $0 == "," }.reversed())
        }
        // Plain insertion: keep spoken punctuation only at the very end of the text.
        if ctx.after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(spoken.reversed().prefix { terminators.contains($0) || $0 == "," }.reversed())
        }
        return ""
    }

    // MARK: - capitalisation

    private static func applyCase(to body: String,
                                  ctx: EditContext,
                                  isProperNoun: (String, String) -> Bool) -> String {

        // Shouting stays shouting.
        let old = ctx.replaced.trimmingCharacters(in: .whitespacesAndNewlines)
        if old.count > 1, old == old.uppercased(), old.contains(where: \.isLetter) {
            return body.uppercased()
        }

        guard let first = firstWord(of: body) else { return body }

        if startsSentence(ctx.before) { return uppercasingFirst(body) }
        if ["i", "i'm", "i'll", "i've", "i'd"].contains(first.lowercased()) {
            return uppercasingFirst(body)
        }

        // An acronym the recogniser already shouted, like FBI or NASA.
        if first.count > 1, first == first.uppercased(), first.allSatisfy(\.isLetter) { return body }

        if isProperNoun(first, ctx.before + body + ctx.after) { return uppercasingFirst(body) }

        return lowercasingFirst(body)
    }

    /// True when the caret sits at the start of a new sentence.
    static func startsSentence(_ before: String) -> Bool {
        var t = before
        while let last = t.last, last.isWhitespace || openers.contains(last) { t.removeLast() }
        guard let last = t.last else { return true }        // start of the field
        return terminators.contains(last) || last == ":"
    }

    // MARK: - small helpers

    private static func firstWord(of s: String) -> String? {
        s.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
    }

    private static func uppercasingFirst(_ s: String) -> String {
        guard let f = s.first else { return s }
        return String(f).uppercased() + s.dropFirst()
    }

    private static func lowercasingFirst(_ s: String) -> String {
        guard let f = s.first else { return s }
        return String(f).lowercased() + s.dropFirst()
    }

    /// Keeps the spaces that were part of the highlight, so a double click
    /// that grabbed a leading space does not weld two words together.
    private static func edgeSpace(of replaced: String) -> (String, String) {
        guard !replaced.isEmpty else { return ("", "") }
        let lead = String(replaced.prefix { $0.isWhitespace })
        if lead.count == replaced.count { return (lead, "") }
        let trail = String(replaced.reversed().prefix { $0.isWhitespace }.reversed())
        return (lead, trail)
    }

    /// The single word worth asking the model about, stripped of punctuation.
    /// Nil when the answer cannot change the outcome: multiple words, an
    /// existing capital, or a position that is capitalised anyway.
    /// The app and the live check both route through this, so the rule for
    /// "which word do we judge" lives in exactly one place.
    static func properNounCandidate(in shaped: String, before: String) -> String? {
        guard !startsSentence(before) else { return nil }
        let words = shaped.split(whereSeparator: { $0.isWhitespace })
        guard words.count == 1, let raw = words.first.map(String.init) else { return nil }

        let word = raw.trimmingCharacters(in: CharacterSet.punctuationCharacters)
        guard let f = word.first, f.isLowercase else { return nil }
        return word
    }
}
