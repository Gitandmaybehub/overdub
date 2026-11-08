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
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    MainActor.assumeIsolated {
        ClipCheck.toggleGuard { code in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { exit(code) }
        }
    }
    app.run()
}

if CommandLine.arguments.contains("--miccheck") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    MainActor.assumeIsolated {
        ClipCheck.micReset { code in exit(code) }
    }
    app.run()
}

if CommandLine.arguments.contains("--flowcheck") {
    let args = CommandLine.arguments
    let audio = args.firstIndex(of: "--audio").map { args[$0 + 1] } ?? "/tmp/od_test.aiff"
    let dev = args.firstIndex(of: "--device").flatMap { UInt32(args[$0 + 1]) }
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
