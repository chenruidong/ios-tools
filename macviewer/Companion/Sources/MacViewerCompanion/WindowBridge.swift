import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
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

    /// Locks the macOS console screen immediately without putting the Mac to sleep
    /// (preserves Tailscale, SSH, and background jobs).
    func lockScreen() -> ScreenLockResponse {
        if isScreenLocked() {
            return ScreenLockResponse(ok: true)
        }
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        guard let handle = dlopen(path, RTLD_LAZY) else {
            return ScreenLockResponse(ok: false, error: "login_framework_unavailable")
        }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "SACLockScreenImmediate") else {
            return ScreenLockResponse(ok: false, error: "lock_symbol_unavailable")
        }
        typealias LockFn = @convention(c) () -> Void
        let lockFn = unsafeBitCast(sym, to: LockFn.self)
        lockFn()
        return ScreenLockResponse(ok: true)
    }

    func status() -> CompanionStatus {
        let trusted = AXIsProcessTrusted()
        return CompanionStatus(
            ok: true,
            version: "1.7.0",
            sessionID: sessionID,
            hostName: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
            screenLocked: isScreenLocked(),
            capabilities: CompanionCapabilities(
                accessibilityTrusted: trusted,
                supportsWindowFocus: trusted,
                supportsTextExtraction: trusted,
                supportsPTY: true,
                supportsWindowControls: trusted,
                supportsScreenLock: true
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
                supportsPTY: true,
                supportsWindowControls: trusted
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

        ensureWebOrElectronAXActive(pid: target.pid, bundleID: bundleID)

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

    // MARK: - Focus Controls (Semantic AX Controls Extraction & Action Execution)

    func windowControls(cgWindowID: UInt32) -> WindowControlsResponse {
        let snap = snapshot()
        let target = snap.windows.first(where: { $0.id == cgWindowID })
        let appName = target?.appName ?? "Window"
        let title = target?.displayTitle ?? "Window"

        guard AXIsProcessTrusted() else {
            return WindowControlsResponse(
                ok: false,
                windowID: cgWindowID,
                appName: appName,
                title: title,
                message: "Accessibility permission not yet granted on Mac."
            )
        }
        guard let target else {
            return WindowControlsResponse(
                ok: false,
                windowID: cgWindowID,
                appName: appName,
                title: title,
                message: "Window no longer visible."
            )
        }

        ensureWebOrElectronAXActive(pid: target.pid, bundleID: target.bundleID)
        let candidates = fetchAXWindows(pid: target.pid)
        guard let matched = matchAXWindow(cgBounds: target.bounds, cgTitle: target.title, candidates: candidates) else {
            return WindowControlsResponse(
                ok: false,
                windowID: cgWindowID,
                appName: appName,
                title: title,
                windowBounds: target.bounds,
                message: "Application did not expose an Accessibility window."
            )
        }

        var collected: [WindowControlInfo] = []
        var chromeHashes = Set<CFHashCode>()

        // 1. Native macOS Window Chrome traffic-light controls
        func addChromeButton(attr: CFString, id: String, label: String, role: String, destructive: Bool = false) {
            guard let el = copyAXElement(matched.element, attribute: attr) else { return }
            let enabled = copyAXBool(el, attribute: kAXEnabledAttribute as CFString) ?? true
            guard enabled else { return }
            let frame = elementBounds(el)
            chromeHashes.insert(CFHash(el))
            collected.append(
                WindowControlInfo(
                    id: id,
                    title: label,
                    role: role,
                    category: .windowChrome,
                    bounds: frame,
                    isPrimary: false,
                    isDestructive: destructive,
                    isEnabled: true
                )
            )
        }

        addChromeButton(attr: kAXCloseButtonAttribute as CFString, id: "chrome:close", label: "Close", role: "AXCloseButton", destructive: true)
        addChromeButton(attr: kAXMinimizeButtonAttribute as CFString, id: "chrome:minimize", label: "Min", role: "AXMinimizeButton")
        if copyAXElement(matched.element, attribute: kAXZoomButtonAttribute as CFString) != nil {
            addChromeButton(attr: kAXZoomButtonAttribute as CFString, id: "chrome:zoom", label: "Fit", role: "AXZoomButton")
        } else {
            addChromeButton(attr: kAXFullScreenButtonAttribute as CFString, id: "chrome:zoom", label: "Fit", role: "AXFullScreenButton")
        }

        // 2. Detect active blocking dialog / sheet + default & cancel buttons
        let winSubrole = copyAXString(matched.element, attribute: kAXSubroleAttribute as CFString) ?? ""
        let isDialogWindow = (winSubrole == "AXDialog" || winSubrole == "AXSystemDialog" || winSubrole == "AXSheet")
        let defaultBtnHash = copyAXElement(matched.element, attribute: kAXDefaultButtonAttribute as CFString).map { CFHash($0) }
        let cancelBtnHash = copyAXElement(matched.element, attribute: kAXCancelButtonAttribute as CFString).map { CFHash($0) }
        var hasBlockingDialog = isDialogWindow || defaultBtnHash != nil

        // 3. Fast bounded BFS to extract dialog, toolbar, toggle, and primary action controls
        let deadline = ProcessInfo.processInfo.systemUptime + 0.35
        let ignored: Set<String> = ["AXMenuBar", "AXMenu", "AXScrollBar", "AXImage", "AXStaticText"]
        let interactiveRoles: Set<String> = ["AXButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton"]
        let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXEnabledAttribute, kAXChildrenAttribute] as CFArray

        typealias CNode = (element: AXUIElement, path: [Int], inDialog: Bool, inToolbar: Bool)
        var queue: [CNode] = [(matched.element, [], isDialogWindow, false)]
        var seen = Set<CFHashCode>([CFHash(matched.element)])
        var cursor = 0
        let maxNodes = 1200

        while cursor < queue.count, ProcessInfo.processInfo.systemUptime < deadline {
            let (el, path, inDialog, inToolbar) = queue[cursor]
            cursor += 1

            AXUIElementSetMessagingTimeout(el, 0.05)
            var result: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, attributes, [], &result) == .success,
                  let values = result as? [AnyObject], values.count == 6,
                  let role = values[0] as? String, !ignored.contains(role) else { continue }

            let subrole = values[1] as? String ?? ""
            let nextInDialog = inDialog || role == "AXSheet" || subrole == "AXDialog" || subrole == "AXSystemDialog"
            if nextInDialog && !path.isEmpty {
                hasBlockingDialog = true
            }
            let nextInToolbar = inToolbar || role == "AXToolbar"
            let children = values[5] as? [AXUIElement] ?? []

            if !path.isEmpty && interactiveRoles.contains(role) && !chromeHashes.contains(CFHash(el)) {
                let enabled = (values[4] as? Bool) ?? ((values[4] as? NSNumber)?.boolValue ?? true)
                if enabled {
                    let frame = elementBounds(el)
                    if frame.width >= 8, frame.height >= 8,
                       (target.bounds.isEmpty || frame.intersects(target.bounds.insetBy(dx: -24, dy: -24))) {
                        var label = ((values[2] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if label.isEmpty {
                            label = ((values[3] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        if label.isEmpty {
                            label = (copyAXString(el, attribute: kAXHelpAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        if label.isEmpty, let firstChild = children.first {
                            label = (copyAXString(firstChild, attribute: kAXValueAttribute as CFString) ??
                                     copyAXString(firstChild, attribute: kAXTitleAttribute as CFString) ?? "")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        }

                        if !label.isEmpty && label.count <= 48 {
                            let elHash = CFHash(el)
                            let isToggle = (role == "AXCheckBox" || subrole == "AXSwitch" || subrole == "AXToggle")
                            let boolVal: Bool? = isToggle ? copyAXToggleState(el) : nil
                            let isPrimary = (elHash == defaultBtnHash) || (subrole == "AXDefaultButton")
                            let isCancel = (elHash == cancelBtnHash)
                            let category: WindowControlCategory
                            if nextInDialog || isPrimary || isCancel {
                                category = .dialog
                            } else if isToggle {
                                category = .toggle
                            } else if nextInToolbar {
                                category = .toolbar
                            } else {
                                category = .action
                            }
                            let pathID = "ax:" + path.map(String.init).joined(separator: ".")
                            collected.append(
                                WindowControlInfo(
                                    id: pathID,
                                    title: label,
                                    role: role,
                                    category: category,
                                    bounds: frame,
                                    isPrimary: isPrimary,
                                    isDestructive: WindowControlRanker.isDestructiveLabel(label),
                                    isEnabled: true,
                                    boolValue: boolVal
                                )
                            )
                        }
                    }
                }
                continue
            }

            guard !children.isEmpty, path.count < 24 else { continue }
            let remaining = maxNodes - queue.count
            guard remaining > 0 else { continue }
            for (idx, child) in children.prefix(remaining).enumerated() {
                if seen.insert(CFHash(child)).inserted {
                    queue.append((child, path + [idx], nextInDialog, nextInToolbar))
                }
            }
        }

        let ranked = WindowControlRanker.rank(collected, maxTotal: 40)
        return WindowControlsResponse(
            ok: true,
            windowID: cgWindowID,
            appName: appName,
            title: title,
            windowBounds: target.bounds,
            hasBlockingDialog: hasBlockingDialog,
            controls: ranked,
            message: nil
        )
    }

    func performWindowAction(cgWindowID: UInt32, controlID: String) -> WindowControlActionResponse {
        let snap = snapshot()
        guard AXIsProcessTrusted() else {
            return WindowControlActionResponse(ok: false, windowID: cgWindowID, controlID: controlID, message: "Accessibility not trusted.")
        }
        guard let target = snap.windows.first(where: { $0.id == cgWindowID }) else {
            return WindowControlActionResponse(ok: false, windowID: cgWindowID, controlID: controlID, message: "Window not found.")
        }

        ensureWebOrElectronAXActive(pid: target.pid, bundleID: target.bundleID)
        let candidates = fetchAXWindows(pid: target.pid)
        guard let matched = matchAXWindow(cgBounds: target.bounds, cgTitle: target.title, candidates: candidates) else {
            return WindowControlActionResponse(ok: false, windowID: cgWindowID, controlID: controlID, message: "AX window not found.")
        }

        var targetElement: AXUIElement?
        switch controlID {
        case "chrome:close":
            targetElement = copyAXElement(matched.element, attribute: kAXCloseButtonAttribute as CFString)
        case "chrome:minimize":
            targetElement = copyAXElement(matched.element, attribute: kAXMinimizeButtonAttribute as CFString)
            if targetElement == nil {
                if AXUIElementSetAttributeValue(matched.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
                    return WindowControlActionResponse(ok: true, windowID: cgWindowID, controlID: controlID)
                }
            }
        case "chrome:zoom":
            targetElement = copyAXElement(matched.element, attribute: kAXZoomButtonAttribute as CFString)
                ?? copyAXElement(matched.element, attribute: kAXFullScreenButtonAttribute as CFString)
        default:
            if controlID.hasPrefix("ax:") {
                let parts = controlID.dropFirst(3).split(separator: ".").compactMap { Int($0) }
                targetElement = resolveElement(from: matched.element, path: parts)
            }
        }

        guard let el = targetElement else {
            return WindowControlActionResponse(ok: false, windowID: cgWindowID, controlID: controlID, message: "Control no longer available.")
        }

        AXUIElementSetMessagingTimeout(el, 0.25)
        let err = AXUIElementPerformAction(el, kAXPressAction as CFString)
        if err == .success {
            return WindowControlActionResponse(ok: true, windowID: cgWindowID, controlID: controlID)
        }
        if controlID == "chrome:minimize",
           AXUIElementSetAttributeValue(matched.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
            return WindowControlActionResponse(ok: true, windowID: cgWindowID, controlID: controlID)
        }
        return WindowControlActionResponse(ok: false, windowID: cgWindowID, controlID: controlID, message: "AXPress failed (\(err.rawValue)).")
    }

    /// Inspects whether the focused macOS UI element (and optionally the element at a clicked desktop
    /// coordinate) is an editable text or password input field so iOS/iPadOS can auto-open the keyboard.
    func inspectInputFocus(at desktopPoint: CGPoint?) -> InputFocusResponse {
        guard AXIsProcessTrusted() else {
            return InputFocusResponse(ok: false, isTextInput: false, message: "Accessibility not trusted.")
        }

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.12)

        // Resolve frontmost app for context & Electron/WebKit AX activation
        var focusedAppElement: AXUIElement?
        var focusedAppName: String?
        var focusedBundleID: String?
        var focusedPID: pid_t = -1

        if let appEl = copyAXElement(systemWide, attribute: kAXFocusedApplicationAttribute as CFString) {
            focusedAppElement = appEl
            AXUIElementSetMessagingTimeout(appEl, 0.12)
            AXUIElementGetPid(appEl, &focusedPID)
            if focusedPID > 0, let running = NSRunningApplication(processIdentifier: focusedPID) {
                focusedAppName = running.localizedName
                focusedBundleID = running.bundleIdentifier
            } else {
                focusedAppName = copyAXString(appEl, attribute: kAXTitleAttribute as CFString)
            }
            if focusedPID > 0 {
                ensureWebOrElectronAXActive(pid: focusedPID, bundleID: focusedBundleID)
            }
        }

        let isTerminalApp = isTerminalIdentifier(appName: focusedAppName, bundleID: focusedBundleID)

        // Helper to classify an AXUIElement (and optionally walk up 1-3 parents for static text inside inputs)
        func classify(_ startElement: AXUIElement, maxAncestors: Int) -> (isText: Bool, isSecure: Bool, role: String?, subrole: String?, bounds: CGRect)? {
            var current: AXUIElement? = startElement
            for _ in 0...maxAncestors {
                guard let el = current else { break }
                AXUIElementSetMessagingTimeout(el, 0.08)
                let role = copyAXString(el, attribute: kAXRoleAttribute as CFString)
                let subrole = copyAXString(el, attribute: kAXSubroleAttribute as CFString)
                let enabled = copyAXBool(el, attribute: kAXEnabledAttribute as CFString) ?? true
                let editable = copyAXBool(el, attribute: "AXEditable" as CFString)
                var valueSettable: DarwinBoolean = false
                AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &valueSettable)
                let bounds = elementBounds(el)

                let res = InputFocusClassifier.isEditableTextInput(
                    role: role,
                    subrole: subrole,
                    isEnabled: enabled,
                    isValueSettable: valueSettable.boolValue,
                    isEditable: editable,
                    isTerminalApp: isTerminalApp
                )
                if res.isTextInput {
                    return (true, res.isSecure, role, subrole, bounds)
                }
                // Stop walking up once we hit a clear non-input container or control
                if let r = role, ["AXButton", "AXWindow", "AXApplication", "AXMenuBar", "AXMenu", "AXToolbar", "AXScrollBar"].contains(r) {
                    return (false, false, role, subrole, bounds)
                }
                current = copyAXElement(el, attribute: kAXParentAttribute as CFString)
            }
            return nil
        }

        // 1. Check the exact element under the click coordinate first (most accurate for avoiding stale focus)
        var hitElement: AXUIElement?
        var hitRole: String?
        if let pt = desktopPoint {
            var rawHit: AXUIElement?
            let err = AXUIElementCopyElementAtPosition(systemWide, Float(pt.x), Float(pt.y), &rawHit)
            if err == .success, let hit = rawHit {
                hitElement = hit
                hitRole = copyAXString(hit, attribute: kAXRoleAttribute as CFString)
                if let match = classify(hit, maxAncestors: 3) {
                    if match.isText {
                        return InputFocusResponse(
                            ok: true,
                            isTextInput: true,
                            isSecure: match.isSecure,
                            role: match.role,
                            subrole: match.subrole,
                            appName: focusedAppName,
                            elementBounds: match.bounds.isEmpty ? nil : match.bounds
                        )
                    }
                    // If the user explicitly clicked a button/menu/toolbar control, don't pop up keyboard
                    if let r = hitRole, ["AXButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXRadioButton", "AXTab", "AXLink"].contains(r) {
                        return InputFocusResponse(
                            ok: true,
                            isTextInput: false,
                            isSecure: false,
                            role: r,
                            subrole: copyAXString(hit, attribute: kAXSubroleAttribute as CFString),
                            appName: focusedAppName,
                            elementBounds: match.bounds.isEmpty ? nil : match.bounds
                        )
                    }
                }
            }
        }

        // 2. Check the focused UI element (critical for password sheets, web inputs, Electron editors, and Terminal)
        let focusedEl = copyAXElement(systemWide, attribute: kAXFocusedUIElementAttribute as CFString)
            ?? focusedAppElement.flatMap { copyAXElement($0, attribute: kAXFocusedUIElementAttribute as CFString) }

        if let focusedEl, let match = classify(focusedEl, maxAncestors: 2), match.isText {
            // If we have a click coordinate and valid focused bounds, require the click to be near the focused field
            // (prevents false positives when clicking empty desktop space while an older text field retains focus).
            let pointMatchesFocused: Bool
            if let pt = desktopPoint, !match.bounds.isEmpty {
                pointMatchesFocused = match.bounds.insetBy(dx: -24, dy: -24).contains(pt)
            } else {
                pointMatchesFocused = true
            }
            if pointMatchesFocused {
                return InputFocusResponse(
                    ok: true,
                    isTextInput: true,
                    isSecure: match.isSecure,
                    role: match.role,
                    subrole: match.subrole,
                    appName: focusedAppName,
                    elementBounds: match.bounds.isEmpty ? nil : match.bounds
                )
            }
        }

        return InputFocusResponse(
            ok: true,
            isTextInput: false,
            isSecure: false,
            role: hitRole ?? focusedEl.flatMap { copyAXString($0, attribute: kAXRoleAttribute as CFString) },
            subrole: hitElement.flatMap { copyAXString($0, attribute: kAXSubroleAttribute as CFString) },
            appName: focusedAppName,
            elementBounds: nil
        )
    }

    private func isTerminalIdentifier(appName: String?, bundleID: String?) -> Bool {
        let lowerName = (appName ?? "").lowercased()
        let lowerBundle = (bundleID ?? "").lowercased()
        return lowerName.contains("terminal")
            || lowerName.contains("iterm")
            || lowerName.contains("warp")
            || lowerName.contains("ghostty")
            || lowerName.contains("alacritty")
            || lowerName.contains("kitty")
            || lowerBundle.contains("terminal")
            || lowerBundle.contains("iterm")
    }

    private func ensureWebOrElectronAXActive(pid: pid_t, bundleID: String?) {
        let isWebKitApp = (bundleID == "com.apple.Safari")
            || (bundleID?.hasPrefix("com.apple.Safari.WebApp.") == true)
            || (bundleID?.hasPrefix("com.apple.WebKit") == true)
        var isChromiumApp = false
        if !isWebKitApp,
           let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL,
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
            let app = AXUIElementCreateApplication(pid)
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
    }

    private func resolveElement(from root: AXUIElement, path: [Int]) -> AXUIElement? {
        var current = root
        for idx in path {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXChildrenAttribute as CFString, &ref) == .success,
                  let children = ref as? [AXUIElement],
                  idx >= 0, idx < children.count else {
                return nil
            }
            current = children[idx]
        }
        return current
    }

    private func copyAXElement(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success, let ref,
              CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private func copyAXBool(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success, let ref else { return nil }
        if let b = ref as? Bool { return b }
        if let n = ref as? NSNumber { return n.boolValue }
        return nil
    }

    private func copyAXToggleState(_ element: AXUIElement) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &ref) == .success, let ref else { return nil }
        if let b = ref as? Bool { return b }
        if let n = ref as? NSNumber { return n.intValue != 0 }
        if let s = ref as? String { return s == "1" || s.lowercased() == "true" }
        return nil
    }

    private func elementBounds(_ element: AXUIElement) -> CGRect {
        let pos = copyAXPoint(element, attribute: kAXPositionAttribute as CFString) ?? .zero
        let size = copyAXSize(element, attribute: kAXSizeAttribute as CFString) ?? .zero
        return CGRect(origin: pos, size: size)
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
