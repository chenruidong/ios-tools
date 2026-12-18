import AppKit
import ApplicationServices
import Darwin
import Foundation
import RFBCore

let companionVersion = "1.1.0"
var port: UInt16 = CompanionEndpointResolver.defaultPort
var promptAccessibility = false
var checkAccessibilityOnly = false
var setupAccessibilityOnly = false
var waitTimeoutSeconds: Double = 180

let args = CommandLine.arguments
var i = 1
while i < args.count {
    switch args[i] {
    case "--version", "-v":
        print("MacViewerCompanion \(companionVersion)")
        exit(0)
    case "--port":
        if i + 1 < args.count, let parsed = UInt16(args[i + 1]) {
            port = parsed
            i += 1
        }
    case "--prompt-accessibility":
        promptAccessibility = true
    case "--check-accessibility":
        checkAccessibilityOnly = true
    case "--setup-accessibility":
        setupAccessibilityOnly = true
    case "--timeout":
        if i + 1 < args.count, let parsed = Double(args[i + 1]) {
            waitTimeoutSeconds = max(5, min(600, parsed))
            i += 1
        }
    default:
        break
    }
    i += 1
}

if checkAccessibilityOnly {
    let trusted = AXIsProcessTrusted()
    print(trusted ? "true" : "false")
    exit(trusted ? 0 : 1)
}

if setupAccessibilityOnly {
    if !AXIsProcessTrusted() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }
    if let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
        NSWorkspace.shared.open(settingsURL)
    }
    // Give LaunchServices & tccd a moment to register the prompt before exiting
    Thread.sleep(forTimeInterval: 0.6)
    exit(AXIsProcessTrusted() ? 0 : 1)
}

if promptAccessibility {
    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    let trusted = AXIsProcessTrustedWithOptions(opts)
    fputs("Accessibility trusted: \(trusted)\n", stderr)
}

// Keep headless (no Dock icon) while enabling AppKit icon rendering & NSWorkspace
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let bridge = MacWindowBridge()
let ptyManager = PTYManager()
let server = CompanionHTTPServer(port: port, bridge: bridge, ptyManager: ptyManager)

// Graceful shutdown on SIGTERM / SIGINT so launchd restarts never race the listening socket
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigTermSource.setEventHandler {
    ptyManager.closeAll()
    server.stop()
    exit(0)
}
sigTermSource.resume()

let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigIntSource.setEventHandler {
    ptyManager.closeAll()
    server.stop()
    exit(0)
}
sigIntSource.resume()

do {
    try server.start()
} catch {
    fputs("Failed to start MacViewerCompanion: \(error)\n", stderr)
    exit(1)
}

let trusted = AXIsProcessTrusted()
if !trusted {
    fputs("NOTE: Accessibility permission is not yet granted. Open System Settings -> Privacy & Security -> Accessibility and enable MacViewerCompanion for window titles, focus, and live text extraction.\n", stderr)
}

RunLoop.main.run()
