import AppKit
import ApplicationServices
import Foundation
import RFBCore

var port: UInt16 = CompanionEndpointResolver.defaultPort
var promptAccessibility = false

let args = CommandLine.arguments
var i = 1
while i < args.count {
    switch args[i] {
    case "--port":
        if i + 1 < args.count, let parsed = UInt16(args[i + 1]) {
            port = parsed
            i += 1
        }
    case "--prompt-accessibility":
        promptAccessibility = true
    default:
        break
    }
    i += 1
}

if promptAccessibility {
    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    let trusted = AXIsProcessTrustedWithOptions(opts)
    fputs("Accessibility trusted: \(trusted)\n", stderr)
}

// Keep headless (accessory / no Dock icon) while enabling AppKit icon rendering & NSWorkspace
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let bridge = MacWindowBridge()
let server = CompanionHTTPServer(port: port, bridge: bridge)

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
