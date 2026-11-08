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

        print(failures == 0 ? "\nall checks passed" : "\n\(failures) FAILED")
        return failures == 0 ? 0 : 1
    }
}
