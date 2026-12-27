import Foundation
import AppKit

// Unbuffered, so a hang still shows what ran.
setvbuf(stdout, nil, _IONBF, 0)

if CommandLine.arguments.contains("--selfcheck") {
    exit(SelfCheck.run())
}

if CommandLine.arguments.contains("--check") {
    Task { exit(await PermCheck.run()) }
    CFRunLoopRun()
}

if CommandLine.arguments.contains("--clipcheck") {
    exit(MainActor.assumeIsolated { ClipCheck.run() })
}

if CommandLine.arguments.contains("--togglecheck") {
    guard let dev = requestedDevice(CommandLine.arguments) else { print("Missing loopback --device"); exit(2) }
    Dictation.forcedInputDeviceID = dev
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    MainActor.assumeIsolated {
        ClipCheck.toggleGuard { code in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { exit(code) }
        }
    }
    app.run()
}

func requestedDevice(_ args: [String]) -> UInt32? {
    guard let i = args.firstIndex(of: "--device") else { return nil }
    guard i + 1 < args.count, let id = UInt32(args[i + 1]), id != 0 else {
        print("Invalid input device")
        exit(2)
    }
    return id
}

if CommandLine.arguments.contains("--miccheck") {
    Dictation.forcedInputDeviceID = requestedDevice(CommandLine.arguments)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    MainActor.assumeIsolated {
        ClipCheck.micReset { code in exit(code) }
    }
    app.run()
}

if CommandLine.arguments.contains("--flowcheck") {
    let args = CommandLine.arguments
    // A flag given last, with no value after it, used to crash on the index.
    let audio = args.firstIndex(of: "--audio").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "/tmp/od_test.aiff"
    guard let dev = requestedDevice(args) else { print("Missing loopback --device"); exit(2) }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { exit(await FlowCheck.run(audio: audio, device: dev)) }
    app.run()
}

if CommandLine.arguments.contains("--barcheck") {
    let app = NSApplication.shared
    MainActor.assumeIsolated { BarCheck.run() }
    app.run()
}

let app = NSApplication.shared
let delegate = MenuBar()
app.delegate = delegate
app.run()
