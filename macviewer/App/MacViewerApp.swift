import SwiftUI

@main
struct MacViewerApp: App {
    @StateObject private var hostStore = HostStore()

    private let args = ProcessInfo.processInfo.arguments

    var body: some Scene {
        WindowGroup {
            HostListView(
                store: hostStore,
                launchDemoSession: args.contains("-DemoSession") || args.contains("-DemoApps") || args.contains("-DemoReader") || args.contains("-DemoAntigravity") || args.contains("-DemoTerminal") || args.contains("-DemoControls"),
                launchDemoDirectTerminal: args.contains("-DemoDirectTerminal"),
                initialDemoSheet: args.contains("-DemoControls") ? "controls" : (args.contains("-DemoTerminal") ? "terminal" : (args.contains("-DemoApps") ? "apps" : (args.contains("-DemoAntigravity") ? "antigravity" : (args.contains("-DemoReader") ? "reader" : nil))))
            )
            .onAppear {
                if args.contains("-DemoHosts") || args.contains("-DemoSession") || args.contains("-DemoApps") || args.contains("-DemoReader") || args.contains("-DemoAntigravity") || args.contains("-DemoTerminal") || args.contains("-DemoDirectTerminal") || args.contains("-DemoControls") {
                    hostStore.loadDemoHostsIfNeeded()
                }
            }
        }
    }
}
