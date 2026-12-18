import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import RFBCore

/// Lightweight macOS window & Accessibility inspector.
/// Requires Accessibility permission only (zero Screen Recording permission required).
final class MacWindowBridge {
    private let sessionID = UUID().uuidString
    private var revision: UInt64 = 0
    private let lock = NSLock()
    private var iconCache: [String: Data] = [:]

    private let axTimeoutSeconds: Float = 0.15
    private let maxTextBytes = 64 * 1024
    private let maxVisitedNodes = 4096
    private let maxTraversalDepth = 64

    func isScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let flag = dict["CGSSessionScreenIsLocked"] as? Bool {
            return flag
        }
        if let num = dict["CGSSessionScreenIsLocked"] as? NSNumber {
            return num.boolValue
        }
        return false
    }

    func status() -> CompanionStatus {
        let trusted = AXIsProcessTrusted()
        return CompanionStatus(
            ok: true,
            version: "1.4.2",
            sessionID: sessionID,
            hostName: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
            screenLocked: isScreenLocked(),
            capabilities: CompanionCapabilities(
                accessibilityTrusted: trusted,
                supportsWindowFocus: trusted,
                supportsTextExtraction: trusted,
                supportsPTY: true
            )
        )
    }

    func snapshot() -> DesktopSnapshot {
        let trusted = AXIsProcessTrusted()
        let displays = enumerateDisplays()
        let runningApps = NSWorkspace.shared.runningApplications
        var appsByPID: [pid_t: NSRunningApplication] = [:]
        var frontmostPID: pid_t = -1
        for app in runningApps {
            appsByPID[app.processIdentifier] = app
            if app.isActive {
                frontmostPID = app.processIdentifier
            }
        }

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let rawList = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []

        // Collect AX window titles per PID (bounded timeout so hung apps never stall)
        var axWindowsByPID: [pid_t: [AXWindowSummary]] = [:]
        var windows: [RemoteWindowInfo] = []
        var zOrder = 0

        for entry in rawList {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let cgID = entry[kCGWindowNumber as String] as? UInt32 else { continue }
            guard let pidNum = entry[kCGWindowOwnerPID as String] as? Int32 else { continue }
            let alpha = (entry[kCGWindowAlpha as String] as? Double) ?? 1.0
            if alpha <= 0.05 { continue }

            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 120, bounds.height >= 90 else { continue }

            let app = appsByPID[pidNum]
            // Skip background daemons / Dock / WindowServer / Control Center overlays
            if let app, app.activationPolicy == .prohibited { continue }
            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? app?.localizedName ?? "App"
            let skipOwners: Set<String> = ["Window Server", "Dock", "Control Center", "Notification Center", "Spotlight"]
            if skipOwners.contains(ownerName) { continue }

            var title = (entry[kCGWindowName as String] as? String) ?? ""
            if trusted && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let summaries: [AXWindowSummary]
                if let cached = axWindowsByPID[pidNum] {
                    summaries = cached
                } else {
                    summaries = fetchAXWindows(pid: pidNum)
                    axWindowsByPID[pidNum] = summaries
                }
                if let matched = matchAXWindow(cgBounds: bounds, cgTitle: title, candidates: summaries) {
                    title = matched.title
                }
            }

            let isFocused = (pidNum == frontmostPID && zOrder == 0)
            windows.append(
                RemoteWindowInfo(
                    id: cgID,
                    pid: pidNum,
                    bundleID: app?.bundleIdentifier,
                    appName: app?.localizedName ?? ownerName,
                    title: title,
                    bounds: bounds,
                    zIndex: zOrder,
                    isFocused: isFocused,
                    canRaise: true
                )
            )
            zOrder += 1
        }

        let rev: UInt64 = lock.withLock {
            revision &+= 1
            return revision
        }

        return DesktopSnapshot(
            sessionID: sessionID,
            revision: rev,
            screenLocked: isScreenLocked(),
            displays: displays,
            windows: windows,
            capabilities: CompanionCapabilities(
                accessibilityTrusted: trusted,
                supportsWindowFocus: trusted,
                supportsTextExtraction: trusted,
                supportsPTY: true
            )
        )
    }

    func iconPNG(forBundleID bundleID: String) -> Data? {
        if let cached = lock.withLock({ iconCache[bundleID] }) {
            return cached
        }

        var image: NSImage?
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }) {
            image = app.icon
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        }

        guard let icon = image else { return nil }
        let targetSize = NSSize(width: 96, height: 96)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(targetSize.width),
            pixelsHigh: Int(targetSize.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        lock.withLock {
            if iconCache.count > 128 {
                iconCache.removeAll()
            }
            iconCache[bundleID] = png
        }
        return png
    }

    func focusWindow(cgWindowID: UInt32) -> FocusWindowResponse {
        let snap = snapshot()
        guard let target = snap.windows.first(where: { $0.id == cgWindowID }) else {
            return FocusWindowResponse(ok: false, window: nil, message: "Window not found on screen.")
        }

        if let app = NSRunningApplication(processIdentifier: target.pid) {
            app.unhide()
            app.activate(options: [.activateAllWindows])
        }

        if AXIsProcessTrusted() {
            let candidates = fetchAXWindows(pid: target.pid)
            if let matched = matchAXWindow(cgBounds: target.bounds, cgTitle: target.title, candidates: candidates) {
                AXUIElementSetAttributeValue(matched.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                AXUIElementPerformAction(matched.element, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(matched.element, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
        }

        // Brief settle to read back updated bounds
        usleep(40_000)
        let refreshed = snapshot().windows.first(where: { $0.id == cgWindowID }) ?? target
        return FocusWindowResponse(ok: true, window: refreshed, message: nil)
    }

    func readWindow(cgWindowID: UInt32) -> ReadWindowResponse {
        let snap = snapshot()
        let target = snap.windows.first(where: { $0.id == cgWindowID })
        let appName = target?.appName ?? "Window"
        let title = target?.displayTitle ?? "Window"
        let bundleID = target?.bundleID
        let defaultKind = ReaderPresentationKind.infer(appName: appName, bundleID: bundleID, text: "")

        guard AXIsProcessTrusted() else {
            return ReadWindowResponse(
                ok: false,
                windowID: cgWindowID,
                appName: appName,
                title: title,
                source: .accessibility,
                kind: defaultKind,
                text: "",
                message: "Accessibility permission not yet granted on Mac."
            )
        }

        guard let target else {
            return ReadWindowResponse(
                ok: false,
                windowID: cgWindowID,
                appName: appName,
                title: title,
                source: .accessibility,
                kind: defaultKind,
                text: "",
                message: "Window no longer visible."
            )
        }

        // Chromium/Electron and Safari/WebKit web apps create deep AX trees lazily.
        // Activate AXManualAccessibility / AXEnhancedUserInterface without tying to app-specific names.
        let isWebKitApp = (bundleID == "com.apple.Safari")
            || (bundleID?.hasPrefix("com.apple.Safari.WebApp.") == true)
            || (bundleID?.hasPrefix("com.apple.WebKit") == true)
        var isChromiumApp = false
        if !isWebKitApp,
           let bundle = NSRunningApplication(processIdentifier: target.pid)?.bundleURL,
           let frameworks = try? FileManager.default.contentsOfDirectory(
               atPath: bundle.appendingPathComponent("Contents/Frameworks").path
           ), frameworks.contains(where: {
               guard $0.hasSuffix(".framework") else { return false }
               return $0 == "Electron Framework.framework" || $0.hasSuffix("Chrome Framework.framework")
                   || $0 == "Chromium Framework.framework"
                   || FileManager.default.fileExists(atPath: bundle.appendingPathComponent(
                       "Contents/Frameworks/\($0)/Resources/icudtl.dat").path)
           }) {
            isChromiumApp = true
        }
        if isChromiumApp || isWebKitApp {
            let app = AXUIElementCreateApplication(target.pid)
            AXUIElementSetMessagingTimeout(app, axTimeoutSeconds)
            var activated = false
            let flags = isWebKitApp ? ["AXEnhancedUserInterface"] : ["AXManualAccessibility", "AXEnhancedUserInterface"]
            for flag in flags {
                var existing: CFTypeRef?
                AXUIElementCopyAttributeValue(app, flag as CFString, &existing)
                if (existing as? Bool) != true,
                   AXUIElementSetAttributeValue(app, flag as CFString, kCFBooleanTrue) == .success {
                    activated = true
                }
            }
            if activated {
                Thread.sleep(forTimeInterval: 0.12)
            }
        }

        let candidates = fetchAXWindows(pid: target.pid)
        guard let matched = matchAXWindow(cgBounds: target.bounds, cgTitle: target.title, candidates: candidates) else {
            return ReadWindowResponse(
                ok: false,
                windowID: cgWindowID,
                appName: appName,
                title: title,
                source: .accessibility,
                kind: defaultKind,
                text: "",
                message: "Application did not expose an Accessibility window."
            )
        }

        var (finalText, truncated) = collectText(from: matched.element, window: target.bounds, kind: defaultKind)
        if target.isTerminalApp {
            finalText = TerminalBufferCleaner.clean(finalText)
        }
        guard !finalText.isEmpty else {
            return ReadWindowResponse(
                ok: false,
                windowID: cgWindowID,
                appName: appName,
                title: title,
                source: .accessibility,
                kind: defaultKind,
                text: "",
                message: "No accessible text exposed by this window."
            )
        }

        let finalKind = ReaderPresentationKind.infer(appName: appName, bundleID: bundleID, text: finalText)
        return ReadWindowResponse(
            ok: true,
            windowID: cgWindowID,
            appName: appName,
            title: title,
            source: .accessibility,
            kind: finalKind,
            text: finalText,
            truncated: truncated,
            capturedAt: Date(),
            message: nil
        )
    }

    // MARK: - Private Helpers

    private struct AXWindowSummary {
        let element: AXUIElement
        let title: String
        let bounds: CGRect
    }

    private func enumerateDisplays() -> [DesktopDisplayInfo] {
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &displayIDs, &count) == .success else { return [] }
        let mainID = CGMainDisplayID()
        return displayIDs.prefix(Int(count)).map { id in
            let bounds = CGDisplayBounds(id)
            let mode = CGDisplayCopyDisplayMode(id)
            let pxW = mode?.pixelWidth ?? Int(bounds.width)
            let pxH = mode?.pixelHeight ?? Int(bounds.height)
            return DesktopDisplayInfo(
                id: id,
                bounds: bounds,
                pixelWidth: pxW,
                pixelHeight: pxH,
                isMain: id == mainID
            )
        }
    }

    private func fetchAXWindows(pid: pid_t) -> [AXWindowSummary] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axTimeoutSeconds)
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        guard err == .success, let list = value as? [AXUIElement] else { return [] }

        return list.compactMap { win in
            AXUIElementSetMessagingTimeout(win, axTimeoutSeconds)
            let title = copyAXString(win, attribute: kAXTitleAttribute as CFString) ?? ""
            let pos = copyAXPoint(win, attribute: kAXPositionAttribute as CFString) ?? .zero
            let size = copyAXSize(win, attribute: kAXSizeAttribute as CFString) ?? .zero
            return AXWindowSummary(element: win, title: title, bounds: CGRect(origin: pos, size: size))
        }
    }

    private func matchAXWindow(cgBounds: CGRect, cgTitle: String, candidates: [AXWindowSummary]) -> AXWindowSummary? {
        if candidates.count == 1 { return candidates.first }
        let title = cgTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var best: (AXWindowSummary, CGFloat)?
        for candidate in candidates {
            let bounds = candidate.bounds
            let common = bounds.intersection(cgBounds)
            let intersection = common.isNull ? 0 : common.width * common.height
            let union = bounds.width * bounds.height + cgBounds.width * cgBounds.height - intersection
            let overlap = intersection / max(1, union)
            let sameTitle = !title.isEmpty && candidate.title.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(title) == .orderedSame
            guard overlap >= 0.6 || sameTitle else { continue }
            let score = overlap + (sameTitle ? 0.4 : 0)
            if score > (best?.1 ?? 0) { best = (candidate, score) }
        }
        return best?.0
    }

    private func editorText(_ element: AXUIElement, deadline: TimeInterval, kind: ReaderPresentationKind, truncated: inout Bool) -> String? {
        // Selected text if user explicitly selected something non-trivial
        if let selected = copyAXString(element, attribute: kAXSelectedTextAttribute as CFString),
           selected.prefix(12).count == 12 {
            return selected
        }

        guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
        // Visible character range (fast & avoids dumping 10 MB terminal scrollback!)
        var rangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXVisibleCharacterRangeAttribute as CFString, &rangeRef) == .success,
           let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID() {
            var cfRange = CFRange(location: 0, length: 0)
            if AXValueGetValue(rangeRef as! AXValue, .cfRange, &cfRange), cfRange.length > 0 {
                // For terminals/code, include a small window of recent scrollback above the visible range
                let contextLead = (kind == .code) ? min(cfRange.location, 4_000) : 0
                let start = max(0, cfRange.location - contextLead)
                let totalWant = cfRange.length + contextLead
                let cappedLen = min(totalWant, 24_000)
                var queryRange = CFRange(location: start, length: cappedLen)
                if ProcessInfo.processInfo.systemUptime < deadline, let axRange = AXValueCreate(.cfRange, &queryRange) {
                    var strRef: CFTypeRef?
                    if AXUIElementCopyParameterizedAttributeValue(
                        element,
                        kAXStringForRangeParameterizedAttribute as CFString,
                        axRange,
                        &strRef
                    ) == .success, let str = strRef as? String, !str.isEmpty {
                        truncated = cappedLen < totalWant
                        return str
                    }
                }
            }
        }

        // Fallback for large code/terminal buffers without visible range: fetch only the tail slice
        if kind == .code, ProcessInfo.processInfo.systemUptime < deadline {
            var countRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &countRef) == .success,
               let totalChars = (countRef as? NSNumber)?.intValue, totalChars > 0 {
                let tailLen = min(totalChars, 16_000)
                var queryRange = CFRange(location: max(0, totalChars - tailLen), length: tailLen)
                if let axRange = AXValueCreate(.cfRange, &queryRange) {
                    var strRef: CFTypeRef?
                    if AXUIElementCopyParameterizedAttributeValue(
                        element,
                        kAXStringForRangeParameterizedAttribute as CFString,
                        axRange,
                        &strRef
                    ) == .success, let str = strRef as? String, !str.isEmpty {
                        truncated = tailLen < totalChars
                        return str
                    }
                }
            }
        }

        guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
        return copyAXString(element, attribute: kAXValueAttribute as CFString)
    }

    private struct Pane {
        let weight: CGFloat
        var chunks: [AXTextChunk] = []
        var bytes = 0
        var truncated = false
        var score: CGFloat { weight * CGFloat(bytes) }
    }

    // Trim only incomplete UTF-8 scalars at the cut. Keep the tail of logs.
    private func clipped(_ text: String, to limit: Int, keepTail: Bool) -> String {
        let bytes = text.utf8
        if keepTail {
            let suffix = bytes.suffix(limit).drop(while: { $0 & 0xc0 == 0x80 })
            return String(decoding: suffix, as: UTF8.self)
        }
        var end = bytes.index(bytes.startIndex, offsetBy: limit)
        while bytes[end] & 0xc0 == 0x80 { end = bytes.index(before: end) }
        return String(decoding: bytes[..<end], as: UTF8.self)
    }

    private func collectText(
        from root: AXUIElement, window: CGRect, kind: ReaderPresentationKind
    ) -> (String, Bool) {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.90
        // Note: Do NOT ignore AXTabGroup — Safari, Safari Web Apps, and tabbed macOS windows
        // host the active AXScrollArea/AXWebArea inside AXTabGroup. Ignore AXRadioButton instead
        // so tab strip pills do not leak into body text.
        let ignored: Set<String> = ["AXToolbar", "AXMenuBar", "AXMenu", "AXOutline",
                                    "AXButton", "AXPopUpButton", "AXRadioButton", "AXScrollBar"]
        let containers: Set<String> = ["AXWebArea", "AXScrollArea", "AXTextArea"]
        let blocks: Set<String> = ["AXHeading", "AXParagraph", "AXListItem"]
        let leaves: Set<String> = ["AXHeading", "AXLink", "AXListMarker", "AXWebArea", "AXParagraph"]
        let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXSizeAttribute, kAXPositionAttribute, kAXChildrenAttribute] as CFArray
        typealias Node = (element: AXUIElement, path: [Int], pane: Int, block: [Int]?)
        var queue: [Node] = [(root, [], 0, nil)]
        var seenHashes = Set<CFHashCode>([CFHash(root)])
        var panes = [Pane(weight: 1)]
        var cursor = 0
        var limited = false

        // Breadth first discovery keeps a large early sibling from consuming
        // the whole traversal. Child-index paths restore DOM order afterwards.
        while cursor < queue.count {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { limited = true; break }
            let (element, path, parent, enclosingBlock) = queue[cursor]
            cursor += 1
            AXUIElementSetMessagingTimeout(element, min(0.06, Float(remaining)))
            var result: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &result) == .success,
                  let values = result as? [AnyObject], values.count == 5,
                  let role = values[0] as? String, !ignored.contains(role),
                  !(path.isEmpty && role == "AXApplication"),
                  !(path.count > 0 && role == "AXApplication"),
                  values[1] as? String != kAXSecureTextFieldSubrole as String else { continue }

            var size = CGSize.zero
            if CFGetTypeID(values[2]) == AXValueGetTypeID() {
                AXValueGetValue(values[2] as! AXValue, .cgSize, &size)
            }
            var pos = CGPoint.zero
            if CFGetTypeID(values[3]) == AXValueGetTypeID() {
                AXValueGetValue(values[3] as! AXValue, .cgPoint, &pos)
            }
            let frame = CGRect(origin: pos, size: size)
            let width = size.width / max(1, window.width)
            let height = size.height / max(1, window.height)
            let container = containers.contains(role)
            let children = values[4] as? [AXUIElement] ?? []
            if width > 0 && width < 0.32 && (container || ((role == "AXGroup" || role == "AXList") && height > 0.45)) { continue }

            let subrole = values[1] as? String ?? ""
            let block = blocks.contains(role) || blocks.contains(subrole) ? path : enclosingBlock
            var pane = parent
            if container {
                pane = panes.count
                panes.append(Pane(weight: 1 + min(width, 1) + min(height, 1)))
            }
            guard ProcessInfo.processInfo.systemUptime < deadline else { limited = true; break }
            var text: String?
            if role == "AXTextArea" || role == "AXTextField" {
                text = editorText(element, deadline: deadline, kind: kind, truncated: &panes[pane].truncated)
            } else if role == "AXStaticText" || (children.isEmpty && leaves.contains(role)) {
                text = copyAXString(element, attribute: kAXValueAttribute as CFString)
                if role != "AXWebArea", text?.isEmpty != false, ProcessInfo.processInfo.systemUptime < deadline {
                    text = copyAXString(element, attribute: kAXTitleAttribute as CFString)
                }
            }
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let trimmedNoise = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedNoise == "(opens in external browser)" { continue }
                let space = maxTextBytes - panes[pane].bytes - (panes[pane].chunks.isEmpty ? 0 : 1)
                guard space > 0 else { panes[pane].truncated = true; continue }
                var chunk = text
                if text.utf8.count > space {
                    panes[pane].truncated = true
                    chunk = clipped(text, to: space, keepTail: kind == .code)
                }
                panes[pane].bytes += chunk.utf8.count + (panes[pane].chunks.isEmpty ? 0 : 1)
                panes[pane].chunks.append(AXTextChunk(path: path, block: block, role: role, frame: frame, text: chunk))
                continue
            }
            guard !children.isEmpty else { continue }
            guard path.count < maxTraversalDepth else { limited = true; continue }
            let capacity = maxVisitedNodes - queue.count
            if children.count > capacity { limited = true }
            for (index, child) in children.prefix(capacity).enumerated() {
                let h = CFHash(child)
                if seenHashes.insert(h).inserted {
                    queue.append((child, path + [index], pane, block))
                }
            }
        }

        guard let best = panes.max(by: { $0.score < $1.score }) else { return ("", limited) }
        let ordered = best.chunks.sorted { $0.path.lexicographicallyPrecedes($1.path) }
        let formatted = AXTextAssembler.assemble(ordered, kind: kind)
        return (formatted, limited || best.truncated)
    }

    private func copyAXString(_ element: AXUIElement, attribute: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else { return nil }
        return ref as? String
    }

    private func copyAXPoint(_ element: AXUIElement, attribute: CFString) -> CGPoint? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success, let ref,
              CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        return AXValueGetValue(ref as! AXValue, .cgPoint, &pt) ? pt : nil
    }

    private func copyAXSize(_ element: AXUIElement, attribute: CFString) -> CGSize? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success, let ref,
              CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var sz = CGSize.zero
        return AXValueGetValue(ref as! AXValue, .cgSize, &sz) ? sz : nil
    }
}
