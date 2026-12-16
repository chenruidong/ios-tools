import AppIntents
import SwiftUI
import WidgetKit

struct NewNoteControl: ControlWidget {
    static let kind: String = "NewNoteControl"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: StartNewNoteIntent()) {
                Label("New Note", systemImage: "square.and.pencil")
            }
        }
        .displayName("New Note")
        .description("Open Notepad and start a new blank note.")
    }
}
