import Foundation
import Speech
import AVFoundation
import CoreAudio

/// Mic in, text out. Apple's on-device recogniser, no network, no download
/// beyond the language asset macOS fetches once.
actor Dictation {

    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var stream: AsyncStream<AnalyzerInput>.Continuation?
    private var engine: AVAudioEngine?
    private var results: Task<String, Never>?
    private var converter: AVAudioConverter?
    /// finalizeAndFinishThroughEndOfInput never returns on an analyzer that was
    /// never started, and a start that throws leaves exactly that. Without this
    /// flag the cleanup path hangs instead of handing the microphone back.
    private var analyzerStarted = false
    /// Bumped by every start and stop. A start that was waiting (on the mic
    /// permission prompt, or on the teardown of the last session) when a stop
    /// came in must not go on to open the microphone afterwards: that stop
    /// already returned, so nothing would ever close it again.
    private var generation = 0

    /// Live feedback for the on screen bar. Not called on the main actor
    /// (onLevel runs on the audio tap thread, onPartial on this actor);
    /// callers hop to the main actor themselves.
    /// onLevel carries microphone peak 0 to 1, onPartial the words so far.
    private var onLevel: (@Sendable (Float) -> Void)?
    private var onPartial: (@Sendable (String) -> Void)?

    func observe(level: @escaping @Sendable (Float) -> Void,
                 partial: @escaping @Sendable (String) -> Void) {
        onLevel = level
        onPartial = partial
    }

    /// Test hook: force a specific input device. Used to feed clean audio
    /// through the real mic path instead of relying on speaker bleed.
    nonisolated(unsafe) static var forcedInputDeviceID: AudioDeviceID?

    /// Test hook: fail at the very last step, after the engine is running and
    /// the tap is installed. That is the real shape of a late failure and the
    /// state that used to strand an open microphone. --miccheck uses it.
    nonisolated(unsafe) static var failAfterEngineForTest = false

    /// Test hook: runs inside start's last wait, after the analyzer starts
    /// and before the engine does. --miccheck lands a stop here, the window
    /// a short sleep cannot hit reliably.
    nonisolated(unsafe) static var whileStartingForTest: (@Sendable () async throws -> Void)?

    /// True while this actor holds a running audio engine. --miccheck reads it
    /// to prove a failed start hands the microphone back instead of leaving it
    /// open with the light on.
    var holdsMicrophone: Bool { engine?.isRunning ?? false }

    enum Failure: Error, LocalizedError {
        case noMic, locale(String)
        var errorDescription: String? {
            switch self {
            case .noMic: return "No microphone access."
            case .locale(let l): return "Speech model for \(l) is not installed."
            }
        }
    }

    /// Downloads the language asset if macOS does not have it yet.
    static func prepare(locale: Locale = .current) async throws {
        let want = Locale(identifier: locale.identifier(.bcp47))
        let installed = await SpeechTranscriber.installedLocales
        if installed.contains(where: { $0.identifier(.bcp47) == want.identifier(.bcp47) }) { return }

        let supported = await SpeechTranscriber.supportedLocales
        guard supported.contains(where: { $0.identifier(.bcp47) == want.identifier(.bcp47) }) else {
            throw Failure.locale(want.identifier(.bcp47))
        }
        let t = SpeechTranscriber(locale: want, preset: .progressiveTranscription)
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [t]) {
            try await req.downloadAndInstall()
        }
    }

    func start(locale: Locale = .current) async throws {
        guard !Task.isCancelled else { return }
        generation += 1
        let mine = generation
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Failure.noMic }
        guard mine == generation else { return }     // stopped while waiting
        // A start that threw half way left the microphone open: the engine
        // kept running with a tap on it, and the analyzer stayed live, because
        // only stop() ever tore those down and no stop follows a failed start.
        // Overdub.start() catches the error and hides the bar, so the user sees
        // "Ready" while the mic light stays on until the app quits. Clear any
        // wreckage before building the next session.
        //
        // It is not a crash: every start builds its own AVAudioEngine, and two
        // engines have separate inputNodes, so a stranded tap cannot collide
        // with the next one (verified with two engines and two taps).
        await reset()
        guard mine == generation else { return }     // stopped while waiting

        let want = Locale(identifier: locale.identifier(.bcp47))
        let t = SpeechTranscriber(locale: want, preset: .progressiveTranscription)
        transcriber = t

        let (inputStream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        stream = cont

        // Build the analyzer without a sequence, then hand the stream to
        // start(). Passing it to both init and start attaches two readers to
        // one AsyncStream, which traps inside analyzeSequence.
        let a = SpeechAnalyzer(modules: [t])
        analyzer = a

        // Volatile results arrive while the user is still talking, final ones
        // when a phrase settles. The bar shows both so it never looks stuck.
        // Keep final words local to this reader. A stop drains its own
        // reader even if another session starts before finalization ends.
        results = Task { [weak self] in
            var collected = ""
            do {
                for try await result in t.results {
                    guard !Task.isCancelled else { break }
                    let text = String(result.text.characters)
                    if result.isFinal { collected += text }
                    let caption = result.isFinal ? collected : collected + text
                    await self?.emitPartial(caption, session: mine)
                }
            } catch {
                if !Task.isCancelled {
                    FileHandle.standardError.write(Data("results stream error: \(error)\n".utf8))
                }
            }
            return collected.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let e = AVAudioEngine()
        engine = e
        let input = e.inputNode
        // Anything that throws from here on has already stored engine and
        // stream on the actor, so it has to hand the microphone back rather
        // than leave a half built session for the next press to trip over.
        do {
            if let dev = Self.forcedInputDeviceID {
                try input.auAudioUnit.setDeviceID(dev)
                guard input.auAudioUnit.deviceID == dev else { throw Failure.noMic }
            }
            let hwFormat = input.outputFormat(forBus: 0)
            try await finishStart(mine, e, input, t, a, hwFormat, cont, inputStream, want)
        } catch {
            // A start that was stopped while it waited no longer owns the
            // actor's session: the stop already cleaned up, and a newer start
            // may be live. Resetting here tore that one down mid sentence.
            guard mine == generation else { return }
            await reset()
            throw error
        }
    }

    /// The half of start() that can fail once the engine exists.
    /// A stop that lands during any wait in here has already run reset() and
    /// returned. Going on used to switch the input on after it, so the mic
    /// light came on after the user had stopped. Each wait is followed by a
    /// check, and a stale start drops its local engine instead.
    private func finishStart(_ mine: Int,
                             _ e: AVAudioEngine,
                             _ input: AVAudioInputNode,
                             _ t: SpeechTranscriber,
                             _ a: SpeechAnalyzer,
                             _ hwFormat: AVAudioFormat,
                             _ cont: AsyncStream<AnalyzerInput>.Continuation,
                             _ inputStream: AsyncStream<AnalyzerInput>,
                             _ want: Locale) async throws {
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else {
            throw Failure.locale(want.identifier(.bcp47))
        }
        guard mine == generation else { return }     // stopped while waiting
        let conv = AVAudioConverter(from: hwFormat, to: analyzerFormat)
        converter = conv

        // The tap runs on a realtime audio thread. Capture plain values only,
        // never the actor, so there is nothing to await here.
        let levelSink = onLevel
        input.installTap(onBus: 0, bufferSize: 4096, format: hwFormat) { buffer, _ in
            if let sink = levelSink { sink(Self.peak(of: buffer)) }
            guard let converted = Self.convert(buffer, using: conv, to: analyzerFormat) else {
                return
            }
            cont.yield(AnalyzerInput(buffer: converted))
        }

        try await a.prepareToAnalyze(in: analyzerFormat)
        guard mine == generation else { return }     // stopped while waiting
        // prepareToAnalyze only warms the model. Without start() the analyzer
        // accepts audio and produces nothing.
        try await a.start(inputSequence: inputStream)
        if let hook = Self.whileStartingForTest { try await hook() }
        guard mine == generation else { return }     // stopped while waiting
        analyzerStarted = true
        e.prepare()
        try e.start()
        // Last, so the failure lands with the engine running and the tap on.
        if Self.failAfterEngineForTest { throw Failure.locale("forced late failure") }
    }

    /// Puts the microphone back and drops every part of a session, whether it
    /// finished building or died half way. Safe to call when there is nothing
    /// to tear down, which is what makes it usable from both start and stop.
    @discardableResult
    private func reset() async -> String {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        stream?.finish()
        stream = nil
        let finishing = analyzerStarted ? analyzer : nil
        let reader = results
        results = nil
        analyzerStarted = false
        analyzer = nil
        transcriber = nil
        converter = nil
        guard let finishing else { reader?.cancel(); return "" }
        do { try await finishing.finalizeAndFinishThroughEndOfInput() }
        catch { reader?.cancel() }
        return await reader?.value ?? ""
    }

    func stop() async -> String {
        generation += 1
        return await reset()
    }

    private func emitPartial(_ caption: String, session: Int) {
        guard session == generation else { return }
        onPartial?(caption.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Loudest sample in a buffer, which is what the waveform reacts to.
    private nonisolated static func peak(of buffer: AVAudioPCMBuffer) -> Float {
        guard let ch = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        var peak: Float = 0
        let n = Int(buffer.frameLength)
        for i in stride(from: 0, to: n, by: 8) { peak = max(peak, abs(ch[0][i])) }
        // Speech sits low in a linear scale, so lift it for the display only.
        return min(1, peak * 3.2)
    }

    private nonisolated static func convert(_ buffer: AVAudioPCMBuffer,
                                using converter: AVAudioConverter?,
                                to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let cap = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 1024)
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return nil }
        var done = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if done { status.pointee = .noDataNow; return nil }
            done = true
            status.pointee = .haveData
            return buffer
        }
        return err == nil ? out : nil
    }
}
