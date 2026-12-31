import Foundation
import UniformTypeIdentifiers

enum NoteExportFormat: String, CaseIterable, Identifiable, Sendable {
    case txt
    case md

    var id: String { rawValue }

    var fileExtension: String { rawValue }

    var displayName: String {
        switch self {
        case .txt:
            return "Plain Text (.txt)"
        case .md:
            return "Markdown (.md)"
        }
    }

    var shortLabel: String {
        switch self {
        case .txt:
            return "TXT"
        case .md:
            return "MD"
        }
    }

    var contentType: UTType {
        switch self {
        case .txt:
            return .plainText
        case .md:
            return UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
        }
    }
}

enum NoteExport {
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

    static func suggestedFilename(forTitle title: String, format: NoteExportFormat) -> String {
        "\(suggestedBaseFilename(forTitle: title)).\(format.fileExtension)"
    }

    static func exportData(for text: String) -> Data {
        Data(text.utf8)
    }
}
