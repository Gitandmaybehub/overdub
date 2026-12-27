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
        let (lead, trail) = ctx.replaced.isEmpty
            ? insertSpace(ctx)
            : edgeSpace(of: ctx.replaced)

        let cased = applyCase(to: body, ctx: ctx, lead: lead, trail: trail, isProperNoun: isProperNoun)
        return lead + cased + tail + trail
    }

    /// A plain insertion has no highlight to copy spacing from, so it looks at
    /// its neighbours. Dictating twice in a row put the caret straight after
    /// the first period, and the second phrase landed welded onto it
    /// ("store.I'll be back"). Same at a word on the right ("tastydonut").
    private static func insertSpace(_ ctx: EditContext) -> (String, String) {
        let closers: Set<Character> = [".", ",", ";", ":", "!", "?", "\u{2026}",
                                       ")", "]", "}", "\u{201D}", "\u{2019}"]
        var lead = ""
        if let last = ctx.before.last,
           last.isLetter || last.isNumber || closers.contains(last) { lead = " " }
        var trail = ""
        if let next = ctx.after.first, next.isLetter || next.isNumber { trail = " " }
        return (lead, trail)
    }

    // MARK: - trailing punctuation

    /// A replacement copies the shape of the words it replaces. That single
    /// rule kills the stray period, because the word cake never had one.
    private static func punctuation(for spoken: String, ctx: EditContext) -> String {
        if !ctx.replaced.isEmpty {
            let old = ctx.replaced.trimmingCharacters(in: .whitespacesAndNewlines)
            return String(old.reversed().prefix { terminators.contains($0) || $0 == "," }.reversed())
        }
        // Plain insertion: keep spoken punctuation only at the end of the text
        // or, for a sentence, at the end of a line. Replying above a quoted
        // email, or above a signature, has text further down, and the period
        // used to be dropped. A lone word on its own line is a list item, not
        // a sentence, so it keeps the old rule and gets no stray period.
        // Only blank lines below still counts as the end of the text: a Notes
        // or TextEdit document often ends in a newline, and a one word reply
        // there ("Thanks.") lost its period to the list rule.
        let tail = String(spoken.reversed().prefix { terminators.contains($0) || $0 == "," }.reversed())
        if ctx.after.allSatisfy(\.isWhitespace) { return tail }
        let rest = ctx.after.drop { $0.isWhitespace && !$0.isNewline }
        let words = spoken.split(whereSeparator: { $0.isWhitespace }).count
        if rest.first?.isNewline == true, words > 1 || ctx.before.reversed()
            .prefix(while: { !$0.isNewline }).contains(where: { !$0.isWhitespace }) { return tail }
        return ""
    }

    // MARK: - capitalisation

    private static func applyCase(to body: String,
                                  ctx: EditContext, lead: String, trail: String,
                                  isProperNoun: (String, String) -> Bool) -> String {

        // Shouting stays shouting.
        let old = ctx.replaced.trimmingCharacters(in: .whitespacesAndNewlines)
        if old.count > 1, old == old.uppercased(), old.contains(where: \.isLetter) {
            return body.uppercased()
        }

        guard let first = firstWord(of: body) else { return body }

        if startsSentence(ctx.before) { return uppercasingFirst(body) }
        if ["i", "i'm", "i'll", "i've", "i'd"].contains(first.lowercased().replacingOccurrences(of: "’", with: "'")) {
            return uppercasingFirst(body)
        }

        // An acronym the recogniser already shouted, like FBI or NASA.
        if first.count > 1, first == first.uppercased(), first.allSatisfy(\.isLetter) { return body }

        if ProperNoun.startsWithName(body, in: ctx, lead: lead, trail: trail) { return body }
        if isProperNoun(first, ctx.before + body + ctx.after) { return uppercasingFirst(body) }

        return lowercasingFirst(body)
    }

    /// True when the caret sits at the start of a new sentence.
    static func startsSentence(_ before: String) -> Bool {
        var t = before
        while let last = t.last, last.isWhitespace || openers.contains(last) {
            // A new line starts fresh text, as after "Hi Sarah," in an email.
            // Trimming it away left the comma as the last mark, so the next
            // paragraph came out lowercase.
            if last.isNewline { return true }
            t.removeLast()
        }
        guard let last = t.last else { return true }        // start of the field
        return terminators.contains(last) || last == ":"
    }

    // MARK: - small helpers

    /// The first word without the punctuation stuck to it. "I," and "NASA,"
    /// used to fail the pronoun and acronym rules because of their comma,
    /// and came out as "i," and "nASA,".
    private static func firstWord(of s: String) -> String? {
        s.split(whereSeparator: { $0.isWhitespace }).first
            .map { String($0).trimmingCharacters(in: .punctuationCharacters) }
    }

    private static func uppercasingFirst(_ s: String) -> String {
        guard let i = s.firstIndex(where: { !openers.contains($0) }) else { return s }
        return String(s[..<i]) + String(s[i]).uppercased() + s[s.index(after: i)...]
    }

    private static func lowercasingFirst(_ s: String) -> String {
        guard let i = s.firstIndex(where: { !openers.contains($0) }) else { return s }
        return String(s[..<i]) + String(s[i]).lowercased() + s[s.index(after: i)...]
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
    /// Centralizes the rule for "which word do we judge" in one place.
    static func properNounCandidate(in shaped: String, before: String) -> String? {
        guard !startsSentence(before) else { return nil }
        let words = shaped.split(whereSeparator: { $0.isWhitespace })
        guard words.count == 1, let raw = words.first.map(String.init) else { return nil }

        let word = raw.trimmingCharacters(in: CharacterSet.punctuationCharacters)
        guard let f = word.first, f.isLowercase else { return nil }
        return word
    }
}
