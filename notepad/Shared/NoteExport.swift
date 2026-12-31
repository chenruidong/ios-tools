import Foundation
import UniformTypeIdentifiers

enum NoteExport {
    static let fileExtension = "txt"
    static let contentType: UTType = .plainText
    static let defaultBaseFilename = "Untitled"
    static let maxBaseFilenameLength = 80

    /// Sanitizes an arbitrary title into a clean, cross-platform filename stem:
    /// - Strips leading Markdown heading markers (`#`, `##`, …)
    /// - Replaces path separators, reserved filesystem punctuation, and control characters
    /// - Collapses repeated whitespace and trims leading/trailing dots
    /// - Truncates cleanly to `maxBaseFilenameLength` characters
    static func suggestedBaseFilename(forTitle title: String) -> String {
        var candidate = title.trimmingCharacters(in: .whitespacesAndNewlines)

        while candidate.hasPrefix("#") {
            candidate.removeFirst()
        }
        candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)

        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
            .union(.controlCharacters)
            .union(.newlines)
        let cleaned = String(candidate.unicodeScalars.map { scalar -> Character in
            forbidden.contains(scalar) ? " " : Character(scalar)
        })

        let collapsed = cleaned
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")

        var trimmed = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: ". "))

        if trimmed.count > maxBaseFilenameLength {
            trimmed = String(trimmed.prefix(maxBaseFilenameLength))
                .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        }

        return trimmed.isEmpty ? defaultBaseFilename : trimmed
    }

    static func suggestedFilename(forTitle title: String) -> String {
        "\(suggestedBaseFilename(forTitle: title)).\(fileExtension)"
    }

    static func exportData(for text: String) -> Data {
        Data(text.utf8)
    }

    /// Writes the note to a uniquely-scoped temporary `.txt` file with its sanitized filename
    /// so Apple's native share sheet (`UIActivityViewController` / `NSSharingServicePicker`)
    /// shares an actual `.txt` file with Save to Files, AirDrop, Mail, Messages, and third-party apps.
    static func writeTemporaryExportFile(
        text: String,
        title: String,
        baseDirectory: URL? = nil
    ) throws -> URL {
        let fm = FileManager.default
        let root = (baseDirectory ?? fm.temporaryDirectory)
            .appendingPathComponent("NotepadExports", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        // Clean up stale export folders (> 1 hour old) without racing against async share targets.
        let cutoff = Date().addingTimeInterval(-3600)
        if let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) {
            for entry in entries {
                let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if modified < cutoff {
                    try? fm.removeItem(at: entry)
                }
            }
        }

        let subdir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: subdir, withIntermediateDirectories: true)

        let fileURL = subdir.appendingPathComponent(suggestedFilename(forTitle: title))
        try exportData(for: text).write(to: fileURL, options: .atomic)
        return fileURL
    }
}
