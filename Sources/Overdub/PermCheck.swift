import ApplicationServices
import AVFoundation

/// What a broken install looks like from the inside. This is the one
/// diagnostic worth shipping, because permission is the only thing that
/// stops Overdub working on someone else's Mac.
/// Run: Overdub --check
enum PermCheck {
    static func run() async -> Int32 {
        let trusted = AXIsProcessTrusted()
        print("accessibility  \(trusted ? "granted" : "MISSING")")

        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        print("microphone     \(mic ? "granted" : "MISSING")")

        // Nothing focused is normal when this runs from a terminal, so it is
        // reported as context, never as a fault.
        if let el = FocusedField.focusedElement(), FocusedField.read(el) != nil {
            print("focused field  \(FocusedField.frontAppName())")
        } else {
            print("focused field  none right now")
        }

        let ok = trusted && mic
        print(ok ? "\nready" : "\nturn Overdub on in System Settings, Privacy and Security")
        return ok ? 0 : 1
    }
}
