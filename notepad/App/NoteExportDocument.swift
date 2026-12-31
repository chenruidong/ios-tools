import SwiftUI
import UniformTypeIdentifiers

struct NoteTextDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        var types: [UTType] = [.plainText]
        let md = NoteExportFormat.md.contentType
        if !types.contains(md) {
            types.append(md)
        }
        return types
    }

    static var writableContentTypes: [UTType] {
        readableContentTypes
    }

    var text: String

    init(text: String = "") {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents,
           let decoded = String(data: data, encoding: .utf8) {
            self.text = decoded
        } else {
            self.text = ""
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: NoteExport.exportData(for: text))
    }
}
