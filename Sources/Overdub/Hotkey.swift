import Foundation
import AppKit

/// Two shortcuts on one event tap:
/// right Option taps to start and stop dictation,
/// Command Shift V opens the dictation history.
@MainActor
enum Hotkey {

    private static var tap: CFMachPort?
    private static var handler: (() -> Void)?
    private static var historyHandler: (() -> Void)?
    private nonisolated(unsafe) static var lastFire: CFAbsoluteTime = 0

    static func listen(dictate: @escaping () -> Void,
                       history: @escaping () -> Void) -> Bool {
        handler = dictate
        historyHandler = history
        let mask = (1 << CGEventType.flagsChanged.rawValue)
                 | (1 << CGEventType.keyDown.rawValue)

        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                        place: .headInsertEventTap,
                                        options: .listenOnly,
                                        eventsOfInterest: CGEventMask(mask),
                                        callback: { _, type, event, _ in
                                            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                                                DispatchQueue.main.async {
                                                    if let tap = Hotkey.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                                                }
                                            } else {
                                                Hotkey.handle(event)
                                            }
                                            return Unmanaged.passUnretained(event)
                                        },
                                        userInfo: nil) else { return false }
        tap = t
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    /// Handles Command Shift V and right Option. flagsChanged fires on both
    /// press and release, so right Option is debounced with a 0.4s window
    /// instead of inspecting modifier state bits.
    private nonisolated static func handle(_ event: CGEvent) {
        let code = event.getIntegerValueField(.keyboardEventKeycode)

        // Command Shift V opens the history. V is keycode 9.
        if event.type == .keyDown, code == 9 {
            let f = event.flags
            let modifiers: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]
            if f.intersection(modifiers) == [.maskCommand, .maskShift],
               event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { historyHandler?() }
                }
            }
            return
        }

        guard event.type == .flagsChanged, code == 61 else { return }
        // flagsChanged fires on press and again on release, and the two are
        // not reliably distinguishable by flag bits across keyboards. A tap
        // is a pair of events milliseconds apart, so treat the pair as one
        // press and ignore anything inside the debounce window.
        // ponytail: time based, not state based, because the state bit lied.
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastFire > 0.4 else { return }
        lastFire = now
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler?() }
        }
    }
}
