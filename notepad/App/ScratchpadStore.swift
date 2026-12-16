import Foundation

@MainActor
final class ScratchpadStore: ObservableObject {
    @Published var text: String {
        didSet {
            guard text != oldValue else { return }
            scheduleSave()
        }
    }

    @Published private(set) var undoSnapshot: String?

    var canUndo: Bool {
        undoSnapshot != nil
    }

    let fileURL: URL
    private var pendingSaveTask: Task<Void, Never>?

    init(fileURL: URL? = nil, initialOverrideText: String? = nil) {
        let resolvedURL = fileURL ?? Self.defaultFileURL()
        self.fileURL = resolvedURL

        if let initialOverrideText {
            self.text = initialOverrideText
        } else if let loaded = try? String(contentsOf: resolvedURL, encoding: .utf8) {
            self.text = loaded
        } else {
            self.text = ""
        }
    }

    static func defaultFileURL() -> URL {
        let fm = FileManager.default
        let base = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        return base
            .appendingPathComponent("Notepad", isDirectory: true)
            .appendingPathComponent("scratchpad.txt")
    }

    /// Inserts pasted text at the active cursor/selection if focused, or appends cleanly to the end otherwise.
    /// Returns the updated UTF-16 selection range for the text view.
    @discardableResult
    func insertPasted(_ pasted: String, at selection: NSRange?, isFocused: Bool) -> NSRange {
        guard !pasted.isEmpty else {
            let len = (text as NSString).length
            return selection ?? NSRange(location: len, length: 0)
        }

        undoSnapshot = text
        let nsText = text as NSString
        let totalLength = nsText.length

        if isFocused, let rawRange = selection {
            let safeLocation = min(max(0, rawRange.location), totalLength)
            let safeLength = min(max(0, rawRange.length), totalLength - safeLocation)
            let safeRange = NSRange(location: safeLocation, length: safeLength)

            let updated = nsText.replacingCharacters(in: safeRange, with: pasted)
            text = updated
            saveNow()

            let pastedLength = (pasted as NSString).length
            return NSRange(location: safeLocation + pastedLength, length: 0)
        }

        if text.isEmpty {
            text = pasted
        } else if text.hasSuffix("\n") {
            text += pasted
        } else {
            text += "\n" + pasted
        }
        saveNow()

        return NSRange(location: (text as NSString).length, length: 0)
    }

    @discardableResult
    func clear() -> Bool {
        guard !text.isEmpty else { return false }
        undoSnapshot = text
        text = ""
        saveNow()
        return true
    }

    @discardableResult
    func undoLastAction() -> NSRange? {
        guard let previous = undoSnapshot else { return nil }
        undoSnapshot = nil
        text = previous
        saveNow()
        return NSRange(location: (previous as NSString).length, length: 0)
    }

    func dismissUndo() {
        undoSnapshot = nil
    }

    func saveNow() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        Self.write(text, to: fileURL)
    }

    private func scheduleSave() {
        pendingSaveTask?.cancel()
        let snapshot = text
        let url = fileURL
        pendingSaveTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            Self.write(snapshot, to: url)
        }
    }

    private static func write(_ content: String, to url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try? content.write(to: url, atomically: true, encoding: .utf8)
    }
}
