import AppKit
import CoreAudio

/// Proves the history store: it keeps order, dedupes, caps, writes to disk,
/// copies to a private pasteboard, and checks file permissions without
/// touching the real history.
/// Run: Overdub --clipcheck
@MainActor
enum ClipCheck {

    static func run() -> Int32 {
        var fails = 0
        func expect(_ ok: Bool, _ label: String) {
            if !ok { fails += 1 }
            print("\(ok ? "ok  " : "FAIL") \(label)")
        }

        // Never the shared store: clear() below would wipe the real history.
        // A temp folder and a private pasteboard keep the user's data and
        // clipboard exactly as they were.
        let real = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Overdub/history.json")
        // The bytes, not the date: a missing file compares nil to nil and a
        // date can repeat. Missing before and missing after is still a pass,
        // because the check must not create the user's history either.
        let realBefore = try? Data(contentsOf: real)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OverdubClipCheck-\(UUID().uuidString)", isDirectory: true)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let clip = Clipboard(folder: root.appendingPathComponent("Overdub", isDirectory: true),
                             board: board)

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
            let got = board.string(forType: .string)
            expect(got == "phrase 59", "copy reaches the pasteboard")
            expect(board.types?.contains(Clipboard.transientType) == true, "copy sets TransientType")
            expect(board.types?.contains(Clipboard.concealedType) != true, "normal copy omits ConcealedType")

            clip.copy(entry: "temporary-secret", transient: true, concealed: true)
            expect(board.types?.contains(Clipboard.transientType) == true, "secure copy sets TransientType")
            expect(board.types?.contains(Clipboard.concealedType) == true, "secure copy sets ConcealedType")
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

        // The check must leave the real history alone.
        let realAfter = try? Data(contentsOf: real)
        expect(realBefore == realAfter,
               "real dictation history is untouched\(realBefore == nil ? " (there is no history file)" : "")")

        print(fails == 0 ? "\nclipboard: all passed" : "\nclipboard: \(fails) FAILED")
        return fails == 0 ? 0 : 1
    }

    /// The toggle guard: a press while a stop is still running must be
    /// ignored, not start a second stop or a start that the stop then wipes.
    /// The stop is asynchronous, so the state is read after it settles.
    static func toggleGuard(_ done: @escaping (Int32) -> Void) {
        var fails = 0
        let core = Overdub(headlessToggleCheck: true)

        core.toggle()
        let started = core.isListening
        if !started { fails += 1 }
        print("\(started ? "ok  " : "FAIL") first press starts listening")

        // Stop, then press again immediately, while the stop is in flight.
        core.toggle()
        core.toggle()

        // Once the stop finishes, the extra press must not have restarted it.
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            let calm = await core.settledForToggleCheck()
            if !calm { fails += 1 }
            print("\(calm ? "ok  " : "FAIL") a press during the stop handoff is ignored")

            // And the toggle must still work afterwards, not be wedged.
            core.toggle()
            let restarted = core.isListening
            core.toggle()
            try? await Task.sleep(for: .milliseconds(500))
            let settled = await core.settledForToggleCheck()
            let usable = restarted && settled
            if !usable { fails += 1 }
            print("\(usable ? "ok  " : "FAIL") toggle still works after the guard")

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
            } catch Dictation.Failure.locale("forced late failure") {
                threw = true
            } catch {
                print("Unexpected start error: \(error.localizedDescription)")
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
                fails += 1
                print("FAIL the next start refused (\(error.localizedDescription))")
            }

            // A stop that lands while a start is still waiting must win. The
            // start used to carry on afterwards and open the microphone with
            // nobody left to close it.
            // The pause lets the start reach its first wait (the permission
            // request) before the stop arrives, which is the real shape: a
            // second press while macOS is still asking about the microphone.
            let racing = Task { try? await d.start() }
            try? await Task.sleep(for: .milliseconds(3))
            _ = await d.stop()
            _ = await racing.value
            try? await Task.sleep(for: .milliseconds(300))
            let closed = await d.holdsMicrophone == false
            if !closed { fails += 1 }
            print("\(closed ? "ok  " : "FAIL") a stop during start leaves the microphone closed")

            // The same stop, landing in the second half of start, after the
            // analyzer starts and just before the engine does. The start used
            // to go on and switch the input on after the stop had returned
            // (the light flashed after the user stopped). holdsMicrophone
            // cannot see that engine, the stop already dropped it from the
            // actor, so CoreAudio reports every on or off of the input device.
            if inputDeviceRunning() == true {
                fails += 1
                print("FAIL cannot verify a late stop while the input is busy")
            } else {
                let watch = DeviceWatch()
                Dictation.whileStartingForTest = {
                    _ = await d.stop()
                    watch.arm()
                }
                try? await d.start()
                Dictation.whileStartingForTest = nil
                try? await Task.sleep(for: .milliseconds(300))
                let flips = watch.finish()
                let late = flips == 0 && inputDeviceRunning() == false
                if !late { fails += 1 }
                print("\(late ? "ok  " : "FAIL") a late stop during start never switches the input on (\(flips) changes)")
            }

            // Stop, then a new start, both while the first start is still
            // waiting, and then the first start fails. Its error cleanup must
            // not tear down the newer session the user is talking into.
            Dictation.whileStartingForTest = {
                Dictation.whileStartingForTest = nil
                _ = await d.stop()
                try await d.start()
                throw Dictation.Failure.locale("forced failure of a start that was already stopped")
            }
            try? await d.start()
            Dictation.whileStartingForTest = nil
            let kept = await d.holdsMicrophone
            _ = await d.stop()
            let keptClosed = await d.holdsMicrophone == false
            if !(kept && keptClosed) { fails += 1 }
            print("\(kept && keptClosed ? "ok  " : "FAIL") an old start failing late leaves the newer session running")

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

    /// The input --miccheck listens on: the forced --device when given, else
    /// the default input. Nil when CoreAudio cannot say.
    nonisolated fileprivate static func inputDevice() -> AudioDeviceID? {
        if let d = Dictation.forcedInputDeviceID { return d }
        var dev: AudioDeviceID = 0
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &addr, 0, nil, &size, &dev) == noErr else { return nil }
        return dev
    }

    nonisolated fileprivate static var runningAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    /// Whether any process has the input device running, straight from
    /// CoreAudio. Nil when the device cannot be read.
    private static func inputDeviceRunning() -> Bool? {
        guard let dev = inputDevice() else { return nil }
        var addr = runningAddress
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &running) == noErr else { return nil }
        return running != 0
    }
}

/// Counts every on or off of the input device after arm(), even one too
/// short to catch by reading the state afterwards.
private final class DeviceWatch: @unchecked Sendable {
    private let queue = DispatchQueue(label: "overdub.miccheck.watch")
    private let device = ClipCheck.inputDevice()
    private var armed = false
    private var flips = 0
    private var listener: AudioObjectPropertyListenerBlock?

    init() {
        guard let dev = device else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.armed else { return }
            self.flips += 1
        }
        var addr = ClipCheck.runningAddress
        if AudioObjectAddPropertyListenerBlock(dev, &addr, queue, block) == noErr { listener = block }
    }

    func arm() { queue.sync { armed = true } }

    func finish() -> Int {
        if let dev = device, let block = listener {
            var addr = ClipCheck.runningAddress
            AudioObjectRemovePropertyListenerBlock(dev, &addr, queue, block)
        }
        return queue.sync { armed && listener != nil ? flips : -1 }
    }
}
