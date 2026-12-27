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

    static let shared = Clipboard(folder: Clipboard.stateDirectory())
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    private(set) var entries: [Entry] = []
    private let limit = 50
    let url: URL
    private let board: NSPasteboard

    var onChange: (() -> Void)?

    private static func stateDirectory() -> URL {
        if let env = ProcessInfo.processInfo.environment["OVERDUB_STATE_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Overdub", isDirectory: true)
    }

    /// The app uses the shared store. --clipcheck builds its own on a temp
    /// folder and a private pasteboard, because it clears the store it is
    /// given, and on the shared one that wiped the real dictation history and
    /// replaced whatever was on the clipboard.
    init(folder dir: URL, board: NSPasteboard = .general) {
        self.board = board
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

    private func writeToPasteboard(_ text: String, transient: Bool, concealed: Bool) {
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if transient {
            item.setData(Data(), forType: Self.transientType)
        }
        if concealed {
            item.setData(Data(), forType: Self.concealedType)
        }
        board.writeObjects([item])
    }

    /// Puts an entry on the system pasteboard and pastes it into whatever
    /// has focus, so a pick from the list lands where the user is typing.
    /// Marks the pasteboard write transient (and concealed for secure fields)
    /// so clipboard managers do not record temporary swaps or sensitive text.
    func paste(_ entry: Entry) {
        let el = FocusedField.focusedElement()
        let concealed = el.map { FocusedField.isSecureField($0) } ?? false
        writeToPasteboard(entry.text, transient: true, concealed: concealed)

        if let el { _ = FocusedField.write(entry.text, to: el) }
    }

    func copy(_ entry: Entry, transient: Bool = true, concealed: Bool = false) {
        writeToPasteboard(entry.text, transient: transient, concealed: concealed)
    }

    /// Same, for text that has no history row yet.
    func copy(entry text: String, transient: Bool = true, concealed: Bool = false) {
        writeToPasteboard(text, transient: transient, concealed: concealed)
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
        // Dictated text is whatever the user said, so write through an
        // exclusive 0600 temp file and rename atomically into the 0700 folder.
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                               ofItemAtPath: dir.path)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(getpid()).\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { return }
        var closed = false
        defer {
            if !closed { close(fd) }
        }
        guard fchmod(fd, mode_t(0o600)) == 0 else {
            unlink(tmp.path)
            return
        }
        let ok: Bool = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                written += n
            }
            return true
        }
        guard ok, fsync(fd) == 0 else {
            unlink(tmp.path)
            return
        }
        closed = true
        guard close(fd) == 0, rename(tmp.path, url.path) == 0 else {
            unlink(tmp.path)
            return
        }
    }
}
