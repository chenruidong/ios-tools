import SwiftUI

@main
struct PhotoReviewerApp: App {
    @StateObject private var controller = PhotoReviewController.makeLiveOrDemo()

    var body: some Scene {
        WindowGroup {
            ContentView(controller: controller)
        }
    }
}
