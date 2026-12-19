import SwiftUI

@main
struct JiaobeiApp: App {
    @StateObject private var engine = JiaobeiEngine()

    var body: some Scene {
        WindowGroup {
            ContentView(engine: engine)
        }
    }
}
