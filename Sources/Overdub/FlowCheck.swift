import AppKit
import ApplicationServices

/// Drives the shipping Overdub flow with real audio: bar appears, words are
/// heard, text is shaped and written into TextEdit, history records it.
/// Run: Overdub --flowcheck --device N
@MainActor
enum FlowCheck {

    private static let attr = FocusedField.attr

    /// Plays the clip into a loopback device instead of the speakers, so a
    /// test is silent whatever the user's default output happens to be.
    /// ffmpeg numbers audiotoolbox sinks its own way, which does not match
    /// CoreAudio order, and it cannot list them, so the index is given.
    /// OVERDUB_TEST_SINK sets it. Without it the clip is not played at all,
    /// because a test must never make noise on someone's machine.
    private static func play(_ audio: String) {
        guard let sink = ProcessInfo.processInfo.environment["OVERDUB_TEST_SINK"] else {
            print("   set OVERDUB_TEST_SINK to a silent ffmpeg audiotoolbox index")
            print("   (find it with the loopback probe)")
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["ffmpeg", "-hide_banner", "-loglevel", "error",
                       "-i", audio, "-f", "audiotoolbox", sink]
        try? p.run()
        p.waitUntilExit()
    }

    static func run(audio: String, device: UInt32?) async -> Int32 {
        guard AXIsProcessTrusted() else { print("FAIL: no Accessibility"); return 1 }
        guard let app = NSRunningApplication
                .runningApplications(withBundleIdentifier: "com.apple.TextEdit").first,
              let win = (attr(AXUIElementCreateApplication(app.processIdentifier),
                              kAXWindowsAttribute) as? [AXUIElement])?.first,
              let field = FocusedField.firstTextArea(win) else {
            print("FAIL: TextEdit not ready"); return 1
        }

        // Set up the exact bug: "cake" highlighted mid sentence.
        let sentence = "Im doing great and I want a cake really badly right now"
        _ = AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, sentence as CFTypeRef)
        var r = CFRange(location: 28, length: 4)
        guard let axr = AXValueCreate(.cfRange, &r) else { return 1 }
        guard AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, axr) == .success,
              FocusedField.read(field)?.replaced == "cake" else { print("FAIL: selection"); return 1 }
        app.activate()
        try? await Task.sleep(for: .milliseconds(400))

        if let d = device { Dictation.forcedInputDeviceID = d }

        // Repeating a phrase moves it to the top instead of duplicating, so
        // count is the wrong signal. Check that the newest entry is this run.
        let startedAt = Date()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: folder)
        }
        let clip = Clipboard(folder: folder, board: board)
        let core = Overdub(testClipboard: clip)
        core.onState = { print("   state: \($0)") }

        core.toggle()                                  // start listening
        // The analyzer needs a moment before it will hear anything, and
        // ffmpeg starts instantly where afplay used to dawdle.
        try? await Task.sleep(for: .milliseconds(1800))

        guard core.isListening else { print("FAIL: input did not start"); return 1 }
        let bars = barOnScreen()
        print("bar visible while listening = \(bars)")

        // Play the phrase into the loopback device, never the speakers.
        // afplay always uses the default output, so a test would be audible
        // whenever the default is not the loopback cable.
        play(audio)
        try? await Task.sleep(for: .milliseconds(1200))

        core.toggle()                                  // stop
        try? await Task.sleep(for: .seconds(4))

        let got = attr(field, kAXValueAttribute) as? String ?? "nil"
        // The recogniser is not under test here, the shaping is. Whatever it
        // heard must land lowercase, with no stray period, between the words
        // that were already there.
        let head = "Im doing great and I want a "
        let tail = " really badly right now"
        let ok = got.hasPrefix(head) && got.hasSuffix(tail)
            && !got.dropFirst(head.count).hasPrefix(".")
        let word = ok
            ? String(got.dropFirst(head.count).dropLast(tail.count))
            : ""
        // A multi word clip is a valid insert, so only the first character
        // and the trailing punctuation are the shaping contract.
        let shaped = ok && got != sentence && word.first?.isLowercase == true && !word.hasSuffix(".")
        print("\(shaped ? "ok" : "FAIL") replacement landed shaped, not capitalised or punctuated")
        print("   \(got)")
        if !shaped { print("   the replaced word was \"\(word)\"") }

        let top = clip.entries.first
        let logged = (top?.at ?? .distantPast) >= startedAt && top?.text == word && !word.isEmpty
        print("\(logged ? "ok" : "FAIL") history recorded this run")
        if let t = top {
            print("   newest: \"\(t.text)\" from \(t.app), \(String(format: "%.1f", t.at.timeIntervalSince(startedAt)))s into the run")
        }

        let gone = !barOnScreen()
        print("\(gone ? "ok" : "FAIL") bar dismissed after placing")

        return (shaped && logged && gone && bars) ? 0 : 1
    }

    /// Asks the window server whether this process has a floating panel up.
    private static func barOnScreen() -> Bool {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        return list.contains { w in
            (w[kCGWindowOwnerPID as String] as? Int32) == me
                && ((w[kCGWindowLayer as String] as? Int) ?? 0) > 0
        }
    }
}
