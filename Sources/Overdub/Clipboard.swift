import AppKit

/// Everything dictated, newest first, so a phrase can be pasted again without
/// saying it twice. Text only, capped, and written to disk so it survives a
/// restart. Nothing leaves the Mac.
@MainActor
final class Clipboard {

    struct Entry: Codable, Equatable {
        let text: String
        let app: String
        let at: Date
    }

    static let shared = Clipboard()

    private(set) var entries: [Entry] = []
    private let limit = 50
    private let url: URL

    var onChange: (() -> Void)?

    private init() {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Overdub", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        // createDirectory leaves an existing folder alone, so tighten it too.
        try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                               ofItemAtPath: dir.path)
        url = dir.appendingPathComponent("history.json")
        load()
    }

    func add(_ text: String, app: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }

        // Saying the same thing twice moves it to the top instead of repeating.
        entries.removeAll { $0.text == t }
        entries.insert(Entry(text: t, app: app, at: Date()), at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        save()
        onChange?()
    }

    /// Puts an entry on the system pasteboard and pastes it into whatever
    /// has focus, so a pick from the list lands where the user is typing.
    func paste(_ entry: Entry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)

        if let el = FocusedField.focusedElement(), FocusedField.write(entry.text, to: el) { return }
        _ = FocusedField.typeText(entry.text)
    }

    func copy(_ entry: Entry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
    }

    /// Same, for text that has no history row yet.
    func copy(entry text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func clear() {
        entries.removeAll()
        save()
        onChange?()
    }

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        entries = list
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        // ponytail: whole file rewrite. 50 short strings, not worth a database.
        // Dictated text is whatever the user said, so it is owner only.
        // An atomic write replaces the file, which drops the old mode, so the
        // permissions are reapplied every time.
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                               ofItemAtPath: url.path)
    }
}
