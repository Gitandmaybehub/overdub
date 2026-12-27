import Foundation
import ApplicationServices
import AppKit

/// Reads and writes the text field the user is actually typing in.
/// This is the "vision": before, after, and the highlighted words.
enum FocusedField {

    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    static var hasPermission: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt once. Returns true when already granted.
    /// ponytail: the key is a documented constant string, which sidesteps the
    /// non-Sendable global that Swift 6 rejects.
    @discardableResult
    static func requestPermission() -> Bool {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    /// The system wide focused element is the obvious route, but macOS blocks
    /// that query for some processes even when Accessibility is granted
    /// (error -25204), while the same read through the owning application
    /// succeeds. Try the direct route, then fall back to the front app.
    static func focusedElement() -> AXUIElement? {
        var f: CFTypeRef?
        let sys = AXUIElementCreateSystemWide()
        if AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &f) == .success,
           let raw = f {
            return (raw as! AXUIElement)
        }

        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)

        var focused: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
           let raw = focused {
            return (raw as! AXUIElement)
        }

        // Last resort: walk the focused window for the first text area.
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success,
              let w = win else { return nil }
        return firstTextArea(w as! AXUIElement)
    }

    static func firstTextArea(_ el: AXUIElement, depth: Int = 0) -> AXUIElement? {
        if depth > 12 { return nil }
        if let r = attr(el, kAXRoleAttribute) as? String,
           r == kAXTextAreaRole || r == kAXTextFieldRole { return el }
        guard let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for k in kids { if let f = firstTextArea(k, depth: depth + 1) { return f } }
        return nil
    }

    /// True when the element is a password or other secure input field.
    /// Checks both role and subrole because macOS exposes NSSecureTextField
    /// with role AXTextField and subrole AXSecureTextField, while some apps
    /// report AXSecureTextField directly as the role.
    static func isSecureField(role: String?, subrole: String?) -> Bool {
        role == kAXSecureTextFieldSubrole || subrole == kAXSecureTextFieldSubrole
    }

    static func isSecureField(_ el: AXUIElement) -> Bool {
        isSecureField(
            role: attr(el, kAXRoleAttribute) as? String,
            subrole: attr(el, kAXSubroleAttribute) as? String
        )
    }

    /// The text around the caret. Nil when the field is a secure input or will
    /// not talk to us, which is the signal to fall back to plain typing.
    static func read(_ el: AXUIElement) -> EditContext? {
        if isSecureField(el) { return nil }
        guard let full = attr(el, kAXValueAttribute) as? String else { return nil }
        guard let rangeVal = attr(el, kAXSelectedTextRangeAttribute) else { return nil }

        var r = CFRange()
        guard AXValueGetValue(rangeVal as! AXValue, .cfRange, &r) else { return nil }

        let ns = full as NSString
        guard r.location >= 0, r.location + r.length <= ns.length else { return nil }

        return EditContext(
            before: ns.substring(to: r.location),
            after: ns.substring(from: r.location + r.length),
            replaced: r.length > 0 ? ns.substring(with: NSRange(location: r.location, length: r.length)) : ""
        )
    }

    /// Replaces the selection in place. Falls back to synthetic typing when
    /// the app exposes no writable value, which is common in Electron apps.
    static func write(_ text: String, to el: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        AXUIElementIsAttributeSettable(el, kAXSelectedTextAttribute as CFString, &settable)
        if settable.boolValue,
           AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, text as CFTypeRef) == .success {
            return true
        }
        return typeText(text)
    }

    /// ponytail: one CGEvent per chunk, not per character. Unicode safe.
    static func typeText(_ text: String) -> Bool {
        guard let src = CGEventSource(stateID: .combinedSessionState) else { return false }
        for chunk in Array(text.utf16).chunked(into: 20) {
            guard let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) else { return false }
            var buf = chunk
            down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: &buf)
            up.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: &buf)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            usleep(1200)
        }
        return true
    }

    static func frontAppName() -> String {
        NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown"
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
