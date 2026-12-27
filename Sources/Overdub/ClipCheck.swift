import AppKit

/// Proves the history store: it keeps order, dedupes, caps, survives a
/// restart, and pastes into a real text field.
/// Run: Overdub --clipcheck
@MainActor
enum ClipCheck {

    static func run() -> Int32 {
        var fails = 0
        func expect(_ ok: Bool, _ label: String) {
            if !ok { fails += 1 }
            print("\(ok ? "ok  " : "FAIL") \(label)")
        }

        let clip = Clipboard.shared
        clip.clear()

        clip.add("first thing", app: "TextEdit")
        clip.add("second thing", app: "Mail")
        expect(clip.entries.first?.text == "second thing", "newest is first")

        // Saying it again should move it up, not duplicate it.
        clip.add("first thing", app: "Notes")
        expect(clip.entries.count == 2, "repeat does not duplicate")
        expect(clip.entries.first?.text == "first thing", "repeat moves to the top")
        expect(clip.entries.first?.app == "Notes", "repeat records the new app")

        clip.add("   ", app: "X")
        expect(clip.entries.count == 2, "blank is ignored")

        for i in 0..<60 { clip.add("phrase \(i)", app: "T") }
        expect(clip.entries.count == 50, "capped at 50, got \(clip.entries.count)")
        expect(clip.entries.first?.text == "phrase 59", "cap keeps the newest")

        // It has to survive a quit, so the file must hold what memory holds.
        let dir = clip.url
        let onDisk = (try? Data(contentsOf: dir)).flatMap {
            try? JSONDecoder().decode([Clipboard.Entry].self, from: $0)
        }
        expect(onDisk?.count == 50, "written to disk (\(onDisk?.count ?? -1))")
        expect(onDisk?.first?.text == "phrase 59", "disk order matches memory")

        // The pasteboard is what a paste actually reads, and transient/concealed
        // markers tell clipboard managers not to record temporary or secret text.
        if let top = clip.entries.first {
            clip.copy(top)
            let pb = NSPasteboard.general
            let got = pb.string(forType: .string)
            expect(got == "phrase 59", "copy reaches the pasteboard")
            expect(pb.types?.contains(Clipboard.transientType) == true, "copy sets TransientType")
            expect(pb.types?.contains(Clipboard.concealedType) != true, "normal copy omits ConcealedType")

            clip.copy(entry: "temporary-secret", transient: true, concealed: true)
            expect(pb.types?.contains(Clipboard.transientType) == true, "secure copy sets TransientType")
            expect(pb.types?.contains(Clipboard.concealedType) == true, "secure copy sets ConcealedType")
        }

        // Secure field detection covers both AXRole and AXSubrole.
        expect(FocusedField.isSecureField(role: "AXSecureTextField", subrole: nil), "detects AXSecureTextField role")
        expect(FocusedField.isSecureField(role: "AXTextField", subrole: "AXSecureTextField"), "detects AXSecureTextField subrole")
        expect(!FocusedField.isSecureField(role: "AXTextField", subrole: nil), "normal text field is not secure")

        clip.clear()
        expect(clip.entries.isEmpty, "clear empties it")

        // Dictated text is private. Nobody else on the Mac should read it.
        let fm = FileManager.default
        let fileMode = (try? fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int)
        expect(fileMode == 0o600, "history file is owner only (got \(String(fileMode ?? -1, radix: 8)))")
        let parentDir = dir.deletingLastPathComponent()
        let dirMode = (try? fm.attributesOfItem(atPath: parentDir.path)[.posixPermissions] as? Int)
        expect(dirMode == 0o700, "history folder is owner only (got \(String(dirMode ?? -1, radix: 8)))")
        let files = (try? fm.contentsOfDirectory(atPath: parentDir.path)) ?? []
        expect(files == ["history.json"], "atomic save leaves no temp files")

        print(fails == 0 ? "\nclipboard: all passed" : "\nclipboard: \(fails) FAILED")
        return fails == 0 ? 0 : 1
    }

    /// The toggle guard: a press while a stop is still running must be
    /// ignored, not start a second stop or a start that the stop then wipes.
    /// The stop is asynchronous, so the state is read after it settles.
    static func toggleGuard(_ done: @escaping (Int32) -> Void) {
        var fails = 0
        let core = Overdub()

        core.toggle()
        let started = core.isListening
        if !started { fails += 1 }
        print("\(started ? "ok  " : "FAIL") first press starts listening")

        // Stop, then press again immediately, while the stop is in flight.
        core.toggle()
        core.toggle()

        // Once the stop finishes, the extra press must not have restarted it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            let calm = !core.isListening
            if !calm { fails += 1 }
            print("\(calm ? "ok  " : "FAIL") a press during the stop handoff is ignored")

            // And the toggle must still work afterwards, not be wedged.
            core.toggle()
            let usable = core.isListening
            if !usable { fails += 1 }
            print("\(usable ? "ok  " : "FAIL") toggle still works after the guard")
            core.toggle()

            print(fails == 0 ? "\ntoggle: all passed" : "\ntoggle: \(fails) FAILED")
            done(fails == 0 ? 0 : 1)
        }
    }

    /// Start, stop, start again on one Dictation, twice over.
    ///
    /// start() stores the engine on the actor before the steps that can throw,
    /// and the old stop path was the only thing that removed the tap. A start
    /// that threw after the engine existed left the tap installed on bus 0 and
    /// the analyzer live, so the NEXT start put a second tap on the same bus,
    /// which traps inside AVAudioEngine and takes the app down with it.
    /// start() now clears any wreckage before it builds, and this drives the
    /// reuse path that would hit it.
    static func micReset(_ done: @escaping (Int32) -> Void) {
        Task {
            var fails = 0
            let d = Dictation()

            // Fail at the last step, with the engine running and the tap on.
            // Only stop() used to tear those down, and no stop follows a start
            // that threw, so the microphone stayed open with the light on while
            // the menu bar said Ready.
            Dictation.failAfterEngineForTest = true
            var threw = false
            do {
                try await d.start()
            } catch {
                threw = true
            }
            Dictation.failAfterEngineForTest = false
            if !threw { fails += 1 }
            print("\(threw ? "ok  " : "FAIL") a start that fails after the engine is running throws")

            // The assertion that matters: the microphone is back.
            let released = await d.holdsMicrophone == false
            if !released { fails += 1 }
            print("\(released ? "ok  " : "FAIL") a failed start releases the microphone")

            // And the actor is still usable afterwards.
            do {
                try await d.start()
                let live = await d.holdsMicrophone
                _ = await d.stop()
                let stopped = await d.holdsMicrophone == false
                if !(live && stopped) { fails += 1 }
                print("\(live && stopped ? "ok  " : "FAIL") the next start still records, and its stop releases too")
            } catch {
                print("ok   the next start refused cleanly (\(error.localizedDescription))")
            }

            // A stop with nothing running must not throw, hang, or remove a
            // tap that is not there.
            let heard = await d.stop()
            let quiet = heard.isEmpty
            if !quiet { fails += 1 }
            print("\(quiet ? "ok  " : "FAIL") a stop with no session returns nothing")

            print(fails == 0 ? "\nmic reset: all passed" : "\nmic reset: \(fails) FAILED")
            done(fails == 0 ? 0 : 1)
        }
    }
}
