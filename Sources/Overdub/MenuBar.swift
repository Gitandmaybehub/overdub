import AppKit

/// A menu bar dot and nothing else. No window, no dock icon, no onboarding.
@MainActor
final class MenuBar: NSObject, NSApplicationDelegate {

    private var item: NSStatusItem!
    private let core = Overdub()

    private var statusMenu: NSMenu!
    private var stateItem: NSMenuItem!
    private let history = ClipboardPanel()

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // An icon plus a word. A bare circle is invisible in a crowded menu bar.
        item.button?.image = NSImage(systemSymbolName: "mic.fill",
                                     accessibilityDescription: "Overdub")
        item.button?.imagePosition = .imageLeading
        item.behavior = []                     // never auto hide
        item.isVisible = true

        statusMenu = NSMenu()
        stateItem = statusMenu.addItem(withTitle: "Ready", action: nil, keyEquivalent: "")
        statusMenu.addItem(.separator())
        statusMenu.addItem(withTitle: "Start or stop: right Option",
                           action: nil, keyEquivalent: "")
        statusMenu.addItem(withTitle: "Or click here to start",
                           action: #selector(toggleFromMenu), keyEquivalent: "")
            .target = self
        statusMenu.addItem(.separator())
        let hist = statusMenu.addItem(withTitle: "Dictation history",
                                      action: #selector(openHistory), keyEquivalent: "v")
        hist.keyEquivalentModifierMask = [.command, .shift]
        hist.target = self
        statusMenu.addItem(.separator())
        statusMenu.addItem(withTitle: "Open Accessibility settings",
                           action: #selector(openAccessibility), keyEquivalent: "")
            .target = self
        statusMenu.addItem(.separator())
        statusMenu.addItem(withTitle: "Quit Overdub",
                           action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = statusMenu

        core.onState = { [weak self] s in self?.show(s) }
        show("Ready")

        FocusedField.requestPermission()

        armHotkey()

        Task { try? await Dictation.prepare() }
    }

    @objc private func toggleFromMenu() { core.toggle() }

    @objc private func openHistory() { history.toggle() }

    /// The event tap can only be created once Accessibility is on. Permission
    /// is usually granted after first launch, so keep trying until it takes
    /// instead of failing silently for the rest of the session.
    private func armHotkey() {
        if Hotkey.listen(dictate: { [weak self] in self?.core.toggle() },
                         history: { [weak self] in self?.history.toggle() }) {
            show("Ready")
            return
        }
        show("Turn on Overdub in Accessibility")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.armHotkey()
        }
    }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    /// Icon changes colour and the title says what it is doing, so the state
    /// is readable at a glance instead of guessing at a small shape.
    private func show(_ s: String) {
        stateItem?.title = s
        guard let button = item.button else { return }
        switch s {
        case "Listening":
            button.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: s)
            button.contentTintColor = .systemRed
            button.title = " Listening"
        case "Thinking":
            button.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: s)
            button.contentTintColor = .systemOrange
            button.title = " ..."
        case "Ready":
            button.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: s)
            button.contentTintColor = nil
            button.title = ""
        default:
            button.image = NSImage(systemSymbolName: "mic.slash.fill", accessibilityDescription: s)
            button.contentTintColor = .systemYellow
            button.title = " \(s)"
        }
    }
}
