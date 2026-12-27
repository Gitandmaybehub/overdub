import Foundation

/// ponytail: assert-based self check, no test framework.
/// Run with: swift run Overdub --selfcheck
enum SelfCheck {

    static func run() -> Int32 {
        var failures = 0
        func expect(_ got: String, _ want: String, _ label: String) {
            let ok = got == want
            if !ok { failures += 1 }
            print("\(ok ? "ok  " : "FAIL") \(label)")
            if !ok { print("       got  \"\(got)\"\n       want \"\(want)\"") }
        }

        // The bug that started this. The recogniser returns "Donut." and it must land as "donut".
        expect(TextShape.fit(spoken: "Donut.",
                             in: EditContext(before: "Im doing great and I want a ",
                                             after: " really badly right now",
                                             replaced: "cake")),
               "donut", "replace mid sentence, drop caps and period")

        // Same edit, recogniser shouted and added an exclamation mark.
        expect(TextShape.fit(spoken: "Donut!",
                             in: EditContext(before: "Im doing great and I want a ",
                                             after: " really badly right now",
                                             replaced: "cake")),
               "donut", "replace mid sentence, drop exclamation")

        // Start of a sentence keeps its capital.
        expect(TextShape.fit(spoken: "donut",
                             in: EditContext(before: "I am hungry. ",
                                             after: " sounds good",
                                             replaced: "cake")),
               "Donut", "sentence start keeps capital")

        // Replacing the last word keeps the period that was already there.
        expect(TextShape.fit(spoken: "Donut.",
                             in: EditContext(before: "All I want is a ",
                                             after: "",
                                             replaced: "cake.")),
               "donut.", "keeps the period it replaced")

        // Empty field, plain dictation, punctuation survives.
        expect(TextShape.fit(spoken: "hello there.",
                             in: EditContext(before: "", after: "")),
               "Hello there.", "empty field capitalises and keeps period")

        // Insert mid sentence: no capital, no period.
        expect(TextShape.fit(spoken: "Really tasty.",
                             in: EditContext(before: "I want a ", after: " donut")),
               "really tasty", "mid sentence insert stays bare")

        // Pronoun I is always capital.
        expect(TextShape.fit(spoken: "i",
                             in: EditContext(before: "and then ", after: " left", replaced: "he")),
               "I", "pronoun I stays capital")

        // Acronyms survive.
        expect(TextShape.fit(spoken: "NASA",
                             in: EditContext(before: "he works at ", after: " now", replaced: "google")),
               "NASA", "acronym is left alone")

        // ALL CAPS highlight means the user wants caps back.
        expect(TextShape.fit(spoken: "Donut.",
                             in: EditContext(before: "I want ", after: " now", replaced: "CAKE")),
               "DONUT", "all caps selection stays all caps")

        // The double click that grabs a trailing space must not weld words.
        expect(TextShape.fit(spoken: "Donut.",
                             in: EditContext(before: "I want a ",
                                             after: "really badly",
                                             replaced: "cake ")),
               "donut ", "preserves the trailing space in the highlight")

        // Proper nouns still get their capital, via the injected checker.
        expect(TextShape.fit(spoken: "paris",
                             in: EditContext(before: "we flew to ", after: " last spring", replaced: "rome"),
                             isProperNoun: { w, _ in w.lowercased() == "paris" }),
               "Paris", "proper noun gets its capital")

        // A question mark in the middle is still noise.
        expect(TextShape.fit(spoken: "Donut?",
                             in: EditContext(before: "I want a ", after: " badly", replaced: "cake")),
               "donut", "drops a stray question mark")

        // Dictating twice in a row: the caret sits right after the period.
        expect(TextShape.fit(spoken: "I'll be back.",
                             in: EditContext(before: "I'm going to the store.", after: "")),
               " I'll be back.", "second phrase gets a space after the first")

        // No space on either side of the caret, words on both sides.
        expect(TextShape.fit(spoken: "Really tasty.",
                             in: EditContext(before: "I want a", after: "donut")),
               " really tasty ", "insert between two words keeps them apart")

        // A new paragraph after a greeting starts with a capital.
        expect(TextShape.fit(spoken: "thanks for the update.",
                             in: EditContext(before: "Hi Sarah,\n\n", after: "")),
               "Thanks for the update.", "new line after a greeting starts with a capital")

        // The end of a line keeps its period, even with text further down.
        expect(TextShape.fit(spoken: "Sounds good, see you Friday.",
                             in: EditContext(before: "", after: "\n\nOn Dec 10, Sarah wrote:")),
               "Sounds good, see you Friday.", "end of a line keeps its period above more text")

        // A lone word on its own line inside a list gets no stray period.
        expect(TextShape.fit(spoken: "Bread.",
                             in: EditContext(before: "eggs\n", after: "\nmilk")),
               "Bread", "lone word on a line inside a list gets no period")

        // A field that ends in a newline (common in Notes and TextEdit) is
        // still the end of the text, so a one word sentence keeps its period.
        expect(TextShape.fit(spoken: "Thanks.",
                             in: EditContext(before: "Great work. ", after: "\n")),
               "Thanks.", "one word at the end before a final newline keeps its period")
        expect(TextShape.fit(spoken: "Yes.",
                             in: EditContext(before: "", after: "\n\n")),
               "Yes.", "one word in a field of blank lines keeps its period")

        // A comma after the first word must not break the pronoun or acronym rules.
        expect(TextShape.fit(spoken: "I, for one, agree.",
                             in: EditContext(before: "and ", after: " with that")),
               "I, for one, agree", "pronoun I with a comma stays capital")
        expect(TextShape.fit(spoken: "NASA, SpaceX and Boeing.",
                             in: EditContext(before: "he applied to ", after: " last year")),
               "NASA, SpaceX and Boeing", "acronym with a comma is left alone")

        expect(TextShape.fit(spoken: "I’ll be there.", in: EditContext(before: "and ", after: " soon")),
               "I’ll be there", "curly contractions keep the pronoun capital")
        expect(TextShape.fit(spoken: "Why?", in: EditContext(before: "Got it. ", after: "\n\nSent from my Mac")),
               "Why?", "one word question on an existing line keeps its question mark")
        expect(TextShape.fit(spoken: "Thanks.", in: EditContext(before: "Sounds good, ", after: "\nOn Friday")),
               "thanks.", "last word above a quoted reply keeps its period")
        expect(TextShape.fit(spoken: "“Donut”", in: EditContext(before: "say ", after: " now")),
               "“donut”", "case starts inside opening quotes")

        for ctx in [EditContext(before: "we flew to", after: " last spring"),
                    EditContext(before: "we flew to ", after: "last spring", replaced: "paris ")] {
            let shaped = TextShape.fit(spoken: "Rome.", in: ctx)
            expect(ProperNoun.around(shaped, before: ctx.before, after: ctx.after),
                   "we flew to rome last spring", "name check keeps spacing around the edit")
        }

        expect(String(ProperNoun.taggerSaysName("mark", sentence: "Mark told me to mark the box", at: 16)),
               "false", "a name elsewhere does not capitalize a verb")

        for name in ["John Smith", "New York", "San Francisco", "Central Park"] {
            expect(TextShape.fit(spoken: name + ".", in: EditContext(before: "we saw ", after: " last spring")),
                   name, "preserves the first capital in \(name)")
        }
        expect(TextShape.fit(spoken: "Really Tasty.", in: EditContext(before: "a ", after: " snack")),
               "really Tasty", "two capitals alone do not prove a name")

        let unicode = String(repeating: "a", count: 19) + "\u{1D11E}music"
        expect(FocusedField.unicodeChunks(unicode).map { String(decoding: $0, as: UTF16.self) }.joined(),
               unicode, "typing keeps a supplementary character intact at a chunk boundary")

        // A long document must not reach the name check whole. The model
        // refuses anything past its window, and the cap cannot cut that short.
        let longBefore = String(repeating: "lots of earlier text. ", count: 4000) + "we flew to "
        let near = ProperNoun.around("rome", before: longBefore, after: " last spring. " + longBefore)
        expect(near.count <= 404 && near.contains("we flew to rome last spring") ? "short" : "\(near.count) chars",
               "short", "name check sees the nearby words, not the whole field")

        // The name check's time cap must hold even when the model ignores
        // being cancelled, or the paste waits for it. A 0.2s cap on work that
        // takes 1.5s and cannot be cancelled has to come back well before 1.5s.
        let capped = timed {
            await ProperNoun.withTimeout(seconds: 0.2) {
                await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { c.resume(returning: true) }
                }
            }
        }
        expect(capped.value == nil && capped.seconds < 0.8 ? "capped" : "waited \(String(format: "%.2f", capped.seconds))s",
               "capped", "name check time cap holds when the model ignores cancel")
        let quick = timed { await ProperNoun.withTimeout(seconds: 1.5) { true } }
        expect(quick.value == true && quick.seconds < 0.5 ? "answered" : "lost the answer",
               "answered", "name check keeps a fast answer from the model")

        print(failures == 0 ? "\nall checks passed" : "\n\(failures) FAILED")
        return failures == 0 ? 0 : 1
    }

    /// Runs async work to completion from this synchronous check and times it.
    private static func timed(_ work: @Sendable @escaping () async -> Bool?) -> (value: Bool?, seconds: Double) {
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        let t0 = Date()
        Task.detached {
            box.value = await work()
            done.signal()
        }
        done.wait()
        return (box.value, Date().timeIntervalSince(t0))
    }
}

/// Carries one answer out of a detached task. Written once, read after the
/// semaphore, so there is no overlap.
private final class ResultBox: @unchecked Sendable { var value: Bool? }
