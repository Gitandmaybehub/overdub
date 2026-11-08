# Overdub

![Overdub speech bar](docs/screenshot.png)

Dictation that reads the room. Highlight a word, say the new one, and it lands
in the right case with no stray period.

## The problem

Every dictation engine treats one spoken word as a whole sentence. Proof from
Apple's own recogniser on this Mac:

| you say | recogniser returns |
|---|---|
| "I want a donut really badly" | I want a donut really badly. |
| "donut" on its own | **Donut.** |

So replacing "cake" in *I want a cake really badly* gives you
*I want a **Donut.** really badly*. The engine never saw the sentence.

## The fix

Overdub reads the text around the caret through the Accessibility API before it
writes. It knows what came before, what comes after, and what you highlighted,
then reshapes the words to fit.

Rules first, and they settle almost every case in under a millisecond:

- A replacement copies the punctuation of the words it replaced. "cake" had no
  period, so "donut" gets none.
- Mid sentence stays lowercase. After a period it capitalises.
- ALL CAPS in, ALL CAPS out. Acronyms and the pronoun I are left alone.
- The spaces your double click grabbed are preserved.

Only one question needs judgment: is this word a name? "a flight to rome" and
"a flight to Paris" look identical to a rule. That question goes to a two stage
check, cheapest first:

1. **NLTagger**, built into macOS since 10.14. About 10ms.
2. **Apple's on-device model** through FoundationModels. About 800ms, and only
   when stage 1 is unsure. Capped at 1.5s so a slow answer never blocks a paste.

## Why no downloaded model

Both the speech recogniser and the language model ship inside macOS 26. Nothing
to download, nothing to bundle, nothing to run in the background. A Qwen or
Whisper build would mean a multi-gigabyte download per user and a server
process babysitting the menu bar. This is a 270 KB binary.

Everything runs on the Mac. No account, no API key, no network.

## Install

Needs macOS 26 or later, because the speech recogniser and the on-device model come with it.

    ./build-app.sh

Puts Overdub.app in ~/Applications. Launch it, grant Accessibility and
Microphone when asked. It lives in the menu bar with no window and no dock icon.

Press **right Option** to start talking, press it again to stop.

## Checks

    swift build
    .build/debug/Overdub --selfcheck     # 12 shaping rules, no permissions needed
    .build/debug/Overdub --check         # is Accessibility and Microphone allowed
    .build/debug/Overdub --clipcheck     # dictation history: order, duplicates, restart, paste
    .build/debug/Overdub --togglecheck   # a second press while stopping is ignored
    .build/debug/Overdub --miccheck      # the microphone restarts cleanly
    .build/debug/Overdub --barcheck      # shows the speech bar with sample words, no talking
    .build/debug/Overdub --flowcheck --audio FILE   # real audio through the whole flow into TextEdit

flowcheck needs TextEdit open with a document, and a silent loopback audio
device set in OVERDUB_TEST_SINK so the test never plays out loud.

## Layout

| file | job |
|---|---|
| TextShape.swift | the rules. Pure functions, no I/O, all 12 checks hit this |
| FocusedField.swift | reads and writes the focused text field over Accessibility |
| Dictation.swift | mic in, text out, via SpeechAnalyzer |
| ProperNoun.swift | the two stage name check |
| Overdub.swift | ties them together |
| Hotkey.swift | right Option listener |
| MenuBar.swift | the menu bar item |

## Known limits

- Apps that expose no Accessibility text fall back to plain typing, so the
  context is empty and shaping is limited. Most native apps and browsers are fine.
- English only for now. SpeechTranscriber supports 30 locales, the shaping rules
  are written for English.
- The right Option hotkey is not configurable yet.

## License

MIT
