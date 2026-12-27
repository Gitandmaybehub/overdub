import Foundation
import AppKit

/// The whole product in one flow:
/// read the field, listen, shape what was heard to fit, write it back.
@MainActor
final class Overdub {

    private let dictation = Dictation()
    private var pendingStart: Task<Void, Never>?
    private var listening = false
    private var target: AXUIElement?
    private var targetIsSecure = false
    private var context: EditContext?
    private let bar: SpeechBar?
    private let testClipboard: Clipboard?
    private var clipboard: Clipboard { testClipboard ?? .shared }

    init(testClipboard: Clipboard? = nil, headlessToggleCheck: Bool = false) {
        self.testClipboard = testClipboard
        bar = headlessToggleCheck ? nil : SpeechBar()
    }

    func settledForToggleCheck() async -> Bool {
        await pendingStart?.value
        let running = await dictation.holdsMicrophone
        return !listening && !stopping && !running
    }
    private var sourceApp = ""
    /// Each press gets a number. A stop that finishes after the next press
    /// must not write text or hide the bar that belongs to the new session.
    private var session = 0
    var onState: ((String) -> Void)?

    /// True from the moment stop begins until it finishes. listening goes
    /// false immediately, so without this a second press during the await
    /// starts another stop, or a start that the first stop then overwrites.
    private var stopping = false

    /// The bar handlers never change, so they are wired once rather than on
    /// every press. observe() assigns rather than appends, so this was not a
    /// leak, just repeated work on the hot path.
    private var observersWired = false

    var isListening: Bool { listening }

    func toggle() {
        guard !stopping else { return }        // a press during the handoff
        if listening {
            stopping = true
            pendingStart?.cancel()
            Task {
                await stop()
                stopping = false
            }
        } else {
            start()
        }
    }

    /// Snapshot the field first. The user may click elsewhere while talking,
    /// so the text edited is the text that had focus when the key was pressed.
    private func start() {
        // Permission is checked here, not at launch, because macOS grants it
        // while the app is already running. AXIsProcessTrusted can report true
        // while reads still fail, so the real test is reaching an element.
        target = bar == nil ? nil : FocusedField.focusedElement()
        if bar != nil, target == nil, !FocusedField.hasPermission {
            FocusedField.requestPermission()
            onState?("Turn on Overdub in Accessibility")
            return
        }
        targetIsSecure = target.map { FocusedField.isSecureField($0) } ?? false
        context = targetIsSecure ? nil : target.flatMap { FocusedField.read($0) }
        listening = true
        session += 1
        onState?("Listening")
        sourceApp = bar == nil ? "" : FocusedField.frontAppName()

        bar?.show()
        bar?.state(.listening)
        bar?.caption("")

        let mine = session
        pendingStart = Task {
            if !observersWired {
                observersWired = true
                await dictationObservers()
            }
            guard mine == session, listening, !stopping, !Task.isCancelled else { return }
            do { try await dictation.start() }
            catch {
                guard mine == session, !stopping, !Task.isCancelled else { return }
                listening = false
                self.bar?.hide()
                onState?(error.localizedDescription)
            }
        }
    }

    /// Pipes microphone level and partial words into the floating bar.
    private func dictationObservers() async {
        await dictation.observe(
            level: { [weak self] l in
                Task { @MainActor in self?.bar?.level(l) }
            },
            partial: { [weak self] text in
                Task { @MainActor in
                    guard let self else { return }
                    self.bar?.caption(self.targetIsSecure ? "" : text)
                }
            })
    }

    private func stop() async {
        listening = false
        let mine = session
        // The field and context belong to this session. Reading them after an
        // await is a race, because a new press overwrites them.
        let field = target
        let isSecure = targetIsSecure
            || (field.map { FocusedField.isSecureField($0) } ?? false)
            || (field == nil && (FocusedField.focusedElement().map { FocusedField.isSecureField($0) } ?? false))
        let ctx = context ?? EditContext(before: "", after: "")
        let app = sourceApp
        target = nil
        targetIsSecure = false
        context = nil
        onState?("Thinking")
        bar?.state(.thinking)
        let heard = await dictation.stop()
        guard mine == session else { return }        // a newer press owns the bar
        guard bar != nil, !heard.isEmpty else {
            bar?.hide()
            onState?("Ready")
            return
        }

        let shaped = await shape(heard, ctx)
        // shape() can wait on the on device model, so check again. Without
        // this, words from the old session land in the new field.
        guard mine == session else { return }

        // If the words cannot be placed they must not vanish silently. The
        // clipboard keeps them either way, so say so and leave them pasteable.
        let placed = field.map { FocusedField.write(shaped, to: $0) } ?? false
        if placed {
            onState?("Ready")
        } else {
            clipboard.copy(entry: shaped, transient: true, concealed: isSecure)
            onState?("Copied, paste with Command V")
        }

        // Keep it, so the same phrase can be pasted again without saying it.
        // Never write text dictated into a password or secure field to history.json.
        if !isSecure {
            clipboard.add(shaped, app: app)
        }

        guard placed else { bar?.hide(); return }

        // A short green beat confirms the words landed, then the bar leaves.
        bar?.state(.placed)
        bar?.caption(isSecure ? "" : shaped)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, mine == self.session else { return }
            self.bar?.hide()
        }
    }

    /// Rules first. The model is only consulted for the one hard question,
    /// and only when the rules cannot answer it.
    private func shape(_ heard: String, _ ctx: EditContext) async -> String {
        let quick = TextShape.fit(spoken: heard, in: ctx)

        // Only a lone lowercase word in mid sentence can be a missed proper noun.
        guard let word = TextShape.properNounCandidate(in: quick, before: ctx.before) else { return quick }

        if await ProperNoun.check(word, shaped: quick, in: ctx) {
            return TextShape.fit(spoken: heard, in: ctx, isProperNoun: { _, _ in true })
        }
        return quick
    }
}
