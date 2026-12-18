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
    private let maxVisitedNodes = 220
    private let maxTraversalDepth = 10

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
            version: "1.0.0",
            sessionID: sessionID,
            hostName: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
            screenLocked: isScreenLocked(),
            capabilities: CompanionCapabilities(
                accessibilityTrusted: trusted,
                supportsWindowFocus: trusted,
                supportsTextExtraction: trusted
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
                supportsTextExtraction: trusted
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

        let appElement = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(appElement, axTimeoutSeconds)

        let candidates = fetchAXWindows(pid: target.pid)
        let axWindow: AXUIElement?
        if let matched = matchAXWindow(cgBounds: target.bounds, cgTitle: target.title, candidates: candidates) {
            axWindow = matched.element
        } else if let focusedWin = copyAXElement(appElement, attribute: kAXFocusedWindowAttribute as CFString) {
            axWindow = focusedWin
        } else {
            axWindow = candidates.first?.element
        }

        guard let rootWindow = axWindow else {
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

        let deadline = Date().addingTimeInterval(0.45)
        var extracted = ""
        var truncated = false

        // 1. Check focused element inside app first (often the active terminal/editor text area!)
        if let focusedElem = copyAXElement(appElement, attribute: kAXFocusedUIElementAttribute as CFString),
           !isSecureField(focusedElem) {
            if let text = extractDirectText(from: focusedElem), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                extracted = text
            }
        }

        // 2. If focused element wasn't a rich text container, traverse the target window boundedly
        if extracted.count < 40 {
            var chunks: [String] = []
            var seen = Set<String>()
            var visited = 0
            collectText(
                from: rootWindow,
                depth: 0,
                deadline: deadline,
                visited: &visited,
                chunks: &chunks,
                seen: &seen
            )
            let joined = chunks.joined(separator: "\n")
            if joined.count > extracted.count {
                extracted = joined
            }
        }

        let cleaned = extracted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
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

        var finalText = cleaned
        if finalText.utf8.count > maxTextBytes {
            truncated = true
            // Keep the tail for terminals/logs so latest output is visible, head for documents!
            if defaultKind == .code {
                finalText = String(finalText.suffix(maxTextBytes / 2))
            } else {
                finalText = String(finalText.prefix(maxTextBytes / 2))
            }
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
        guard !candidates.isEmpty else { return nil }
        var best: (AXWindowSummary, CGFloat)?
        for cand in candidates {
            let delta = abs(cand.bounds.minX - cgBounds.minX)
                + abs(cand.bounds.minY - cgBounds.minY)
                + abs(cand.bounds.width - cgBounds.width)
                + abs(cand.bounds.height - cgBounds.height)
            var score = delta
            if !cgTitle.isEmpty && cand.title == cgTitle {
                score -= 100
            }
            if best == nil || score < best!.1 {
                best = (cand, score)
            }
        }
        guard let (winner, score) = best, score < 80 else { return nil }
        return winner
    }

    private func isSecureField(_ element: AXUIElement) -> Bool {
        let subrole = copyAXString(element, attribute: kAXSubroleAttribute as CFString)
        return subrole == (kAXSecureTextFieldSubrole as String)
    }

    private func extractDirectText(from element: AXUIElement) -> String? {
        if isSecureField(element) { return nil }
        let role = copyAXString(element, attribute: kAXRoleAttribute as CFString) ?? ""

        // Selected text if user explicitly selected something non-trivial
        if let selected = copyAXString(element, attribute: kAXSelectedTextAttribute as CFString),
           selected.count >= 12 {
            return selected
        }

        // Visible character range (fast & avoids dumping 10 MB terminal scrollback!)
        var rangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXVisibleCharacterRangeAttribute as CFString, &rangeRef) == .success,
           let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID() {
            var cfRange = CFRange(location: 0, length: 0)
            if AXValueGetValue(rangeRef as! AXValue, .cfRange, &cfRange), cfRange.length > 0 {
                // Expand slightly upward if tiny, cap at 32k chars
                let cappedLen = min(cfRange.length, 32_768)
                var queryRange = CFRange(location: cfRange.location, length: cappedLen)
                if let axRange = AXValueCreate(.cfRange, &queryRange) {
                    var strRef: CFTypeRef?
                    if AXUIElementCopyParameterizedAttributeValue(
                        element,
                        kAXStringForRangeParameterizedAttribute as CFString,
                        axRange,
                        &strRef
                    ) == .success, let str = strRef as? String, !str.isEmpty {
                        return str
                    }
                }
            }
        }

        // Direct AXValue for text areas / static text / web areas
        let textRoles: Set<String> = ["AXTextArea", "AXTextField", "AXStaticText", "AXWebArea"]
        if textRoles.contains(role),
           let val = copyAXString(element, attribute: kAXValueAttribute as CFString),
           !val.isEmpty {
            return val
        }
        return nil
    }

    private func collectText(
        from element: AXUIElement,
        depth: Int,
        deadline: Date,
        visited: inout Int,
        chunks: inout [String],
        seen: inout Set<String>
    ) {
        if depth > maxTraversalDepth || visited >= maxVisitedNodes || Date() > deadline { return }
        visited += 1
        if isSecureField(element) { return }

        let role = copyAXString(element, attribute: kAXRoleAttribute as CFString) ?? ""
        // Skip toolbar / menu chrome so we capture actual window content
        let skipRoles: Set<String> = ["AXToolbar", "AXMenuBar", "AXMenu", "AXTabGroup"]
        if skipRoles.contains(role) && depth > 0 { return }

        if let direct = extractDirectText(from: element) {
            let trimmed = direct.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2 && !seen.contains(trimmed) {
                seen.insert(trimmed)
                chunks.append(trimmed)
                // If we hit a big primary AXTextArea (e.g. Terminal / Notes / Editor), don't waste time walking siblings
                if role == "AXTextArea" && trimmed.count >= 80 {
                    return
                }
            }
        }

        var childrenRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef)
        guard err == .success, let children = childrenRef as? [AXUIElement] else { return }
        for child in children {
            if visited >= maxVisitedNodes || Date() > deadline { break }
            collectText(from: child, depth: depth + 1, deadline: deadline, visited: &visited, chunks: &chunks, seen: &seen)
        }
    }

    private func copyAXElement(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success, let ref else { return nil }
        guard CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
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
