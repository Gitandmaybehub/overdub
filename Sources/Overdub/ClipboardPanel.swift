import AppKit

/// The dictation history, one keystroke away. Type to filter, Return to paste
/// into whatever had focus, Escape to leave. It remembers the app that was
/// in front so a paste goes back there.
@MainActor
final class ClipboardPanel: NSObject, NSTableViewDataSource, NSTableViewDelegate,
                            NSTextFieldDelegate, NSWindowDelegate {

    private var panel: NSPanel?
    private var table: NSTableView!
    private var search: NSTextField!
    private var rows: [Clipboard.Entry] = []
    private var previousApp: NSRunningApplication?
    private var keys: Any?

    func toggle() {
        if panel != nil { close() } else { open() }
    }

    private func open() {
        previousApp = NSWorkspace.shared.frontmostApplication
        rows = Clipboard.shared.entries

        let w: CGFloat = 460, h: CGFloat = 380
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                        styleMask: [.titled, .closable, .fullSizeContentView, .utilityWindow],
                        backing: .buffered, defer: false)
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .hidden
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        // The red button only orders out. Without this the pointer stays set
        // and the next hotkey just clears it instead of opening the window.
        p.delegate = self
        p.center()

        let content = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        content.material = .sidebar
        content.blendingMode = .behindWindow
        content.state = .active
        content.autoresizingMask = [.width, .height]

        search = NSTextField(frame: NSRect(x: 16, y: h - 46, width: w - 32, height: 26))
        search.placeholderString = "Search what you said"
        search.font = .systemFont(ofSize: 13)
        search.bezelStyle = .roundedBezel
        search.focusRingType = .none
        search.delegate = self
        search.autoresizingMask = [.width, .minYMargin]
        content.addSubview(search)

        let scroll = NSScrollView(frame: NSRect(x: 8, y: 8, width: w - 16, height: h - 62))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autoresizingMask = [.width, .height]

        table = NSTableView(frame: scroll.bounds)
        let col = NSTableColumn(identifier: .init("t"))
        col.width = w - 40
        table.addTableColumn(col)
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 46
        table.style = .inset
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(pasteSelected)
        scroll.documentView = table
        content.addSubview(scroll)

        p.contentView = content
        panel = p

        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(search)
        if !rows.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }

        // Clicking a row moves first responder to the table, so Return and
        // Escape stop reaching the search field. Watch the window instead.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            switch e.keyCode {
            case 36, 76: self.pasteSelected(); return nil     // Return, Enter
            case 53: self.close(); return nil                 // Escape
            default: return e
            }
        }

        // New dictation while the list is open should show up in it.
        Clipboard.shared.onChange = { [weak self] in self?.refresh() }
    }

    private func close() {
        if let k = keys { NSEvent.removeMonitor(k) }
        keys = nil
        Clipboard.shared.onChange = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func windowWillClose(_ n: Notification) { close() }

    /// Re-applies the current search to the latest history.
    private func refresh() {
        let q = search?.stringValue.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        rows = q.isEmpty
            ? Clipboard.shared.entries
            : Clipboard.shared.entries.filter { $0.text.lowercased().contains(q) }
        table?.reloadData()
    }

    // MARK: - table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let entry = rows[row]
        let v = NSView(frame: NSRect(x: 0, y: 0, width: t.bounds.width, height: 46))

        let text = NSTextField(labelWithString: entry.text)
        text.font = .systemFont(ofSize: 13)
        text.lineBreakMode = .byTruncatingTail
        text.frame = NSRect(x: 10, y: 22, width: t.bounds.width - 20, height: 17)
        text.autoresizingMask = [.width]
        v.addSubview(text)

        let meta = NSTextField(labelWithString: "\(entry.app)  ·  \(Self.ago(entry.at))")
        meta.font = .systemFont(ofSize: 11)
        meta.textColor = .tertiaryLabelColor
        meta.frame = NSRect(x: 10, y: 5, width: t.bounds.width - 20, height: 14)
        meta.autoresizingMask = [.width]
        v.addSubview(meta)
        return v
    }

    @objc private func pasteSelected() {
        let i = table.selectedRow
        guard i >= 0, i < rows.count else { return }
        let entry = rows[i]
        close()

        // Focus has to be back before the text is written, or it lands in the
        // wrong app. A fixed delay is a race on a slow app, so wait for the
        // app to actually report itself active, then give up rather than type
        // somewhere random. The text is on the pasteboard either way.
        guard let app = previousApp else {
            Clipboard.shared.copy(entry)
            return
        }
        app.activate()
        waitForActive(app, tries: 20) { active in
            if active {
                Clipboard.shared.paste(entry)
            } else {
                Clipboard.shared.copy(entry)   // on the clipboard, ready to paste
            }
        }
    }

    /// Polls until the app is frontmost, up to about a second.
    private func waitForActive(_ app: NSRunningApplication,
                               tries: Int,
                               then done: @escaping (Bool) -> Void) {
        if app.isActive { done(true); return }
        guard tries > 0 else { done(false); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.waitForActive(app, tries: tries - 1, then: done)
        }
    }

    // MARK: - search and keys

    func controlTextDidChange(_ n: Notification) {
        refresh()
        if !rows.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(NSResponder.insertNewline(_:)):
            pasteSelected(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            close(); return true
        case #selector(NSResponder.moveDown(_:)):
            step(1); return true
        case #selector(NSResponder.moveUp(_:)):
            step(-1); return true
        default:
            return false
        }
    }

    private func step(_ by: Int) {
        guard !rows.isEmpty else { return }
        let next = min(max(0, table.selectedRow + by), rows.count - 1)
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    private static func ago(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86400 { return "\(s / 3600)h ago" }
        return "\(s / 86400)d ago"
    }
}
