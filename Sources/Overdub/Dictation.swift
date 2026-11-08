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
    private var collected = ""
    private var converter: AVAudioConverter?
    /// finalizeAndFinishThroughEndOfInput never returns on an analyzer that was
    /// never started, and a start that throws leaves exactly that. Without this
    /// flag the cleanup path hangs instead of handing the microphone back.
    private var analyzerStarted = false

    /// Live feedback for the on screen bar. Called on the main actor.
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
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Failure.noMic }
        // A start that threw half way left the microphone open: the engine
        // kept running with a tap on it, and the analyzer stayed live, because
        // only stop() ever tore those down and no stop follows a failed start.
        // Overdub.start() catches the error and hides the bar, so the user sees
        // "Ready" while the mic light stays on until the app quits. Clear any
        // wreckage before building the next session.
        //
        // It is not a crash: every start builds its own AVAudioEngine, and two
        // engines have separate inputNodes, so a stranded tap cannot collide
        // with the next one. Checked on this Mac, two engines, two taps, no trap.
        await reset()
        collected = ""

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
        Task { [weak self] in
            do {
                for try await result in t.results {
                    let text = String(result.text.characters)
                    if result.isFinal {
                        await self?.append(text)
                        await self?.emitPartial()
                    } else {
                        await self?.emitPartial(volatile: text)
                    }
                }
            } catch {
                FileHandle.standardError.write("results stream error: \(error)\n".data(using: .utf8)!)
            }
        }

        let e = AVAudioEngine()
        engine = e
        let input = e.inputNode
        if let dev = Self.forcedInputDeviceID {
            try? input.auAudioUnit.setDeviceID(dev)
        }
        let hwFormat = input.outputFormat(forBus: 0)

        // Anything that throws from here on has already stored engine and
        // stream on the actor, so it has to hand the microphone back rather
        // than leave a half built session for the next press to trip over.
        do {
            try await finishStart(e, input, t, a, hwFormat, cont, inputStream, want)
        } catch {
            await reset()
            throw error
        }
    }

    /// The half of start() that can fail once the engine exists.
    private func finishStart(_ e: AVAudioEngine,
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
        // prepareToAnalyze only warms the model. Without start() the analyzer
        // accepts audio and produces nothing.
        try await a.start(inputSequence: inputStream)
        analyzerStarted = true
        e.prepare()
        try e.start()
        // Last, so the failure lands with the engine running and the tap on.
        if Self.failAfterEngineForTest { throw Failure.locale("forced late failure") }
    }

    /// Puts the microphone back and drops every part of a session, whether it
    /// finished building or died half way. Safe to call when there is nothing
    /// to tear down, which is what makes it usable from both start and stop.
    private func reset() async {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        stream?.finish()
        stream = nil
        // Only an analyzer that actually started can be finalised. On the
        // half built path it is dropped instead, which releases it.
        if analyzerStarted {
            try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        }
        analyzerStarted = false
        analyzer = nil
        transcriber = nil
        converter = nil
    }

    /// Stops the mic, waits for the last words, returns everything heard.
    func stop() async -> String {
        await reset()
        return collected.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func append(_ s: String) { collected += s }

    /// Sends the words so far to the bar. A volatile phrase is appended to
    /// what is already settled, so the caption reads as one sentence.
    private func emitPartial(volatile: String = "") {
        guard let sink = onPartial else { return }
        let joined = (collected + volatile).trimmingCharacters(in: .whitespacesAndNewlines)
        sink(joined)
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
