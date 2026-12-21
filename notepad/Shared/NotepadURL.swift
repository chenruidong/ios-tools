import Foundation

enum NotepadURL {
    static let newNoteURL = URL(string: "notepad://new")!

    static func isNewNote(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "notepad" else { return false }
        let host = url.host?.lowercased() ?? ""
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        return host == "new" || (host.isEmpty && path == "new")
    }
}
