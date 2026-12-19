import SwiftUI

@main
struct DashboardApp: App {
    @StateObject private var controller = DashboardController.makeForCurrentProcess()

    var body: some Scene {
        WindowGroup {
            ContentView(controller: controller)
        }
    }
}
