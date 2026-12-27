import CoreGraphics
import Foundation
import UIKit

enum TouchInteractionMode: String, CaseIterable {
    case scroll
    case pan
    case mouseDrag

    var label: String {
        switch self {
        case .scroll: return "Scroll"
        case .pan: return "Pan"
        case .mouseDrag: return "Drag"
        }
    }

    var menuTitle: String {
        switch self {
        case .scroll: return "Scroll Apps"
        case .pan: return "Pan Desktop"
        case .mouseDrag: return "Mouse Drag"
        }
    }

    var subtitle: String {
        switch self {
        case .scroll: return "1 finger scrolls inside apps · 2 fingers pan/zoom"
        case .pan: return "1 finger pans viewport · 2 fingers scroll apps"
        case .mouseDrag: return "1 finger selects text or drags Mac windows"
        }
    }

    var toastSummary: String {
        switch self {
        case .scroll: return "1-Finger Scroll (2 fingers pan)"
        case .pan: return "1-Finger Pan (2 fingers scroll)"
        case .mouseDrag: return "1-Finger Mouse Drag (2 fingers pan)"
        }
    }

    var systemImage: String {
        switch self {
        case .scroll: return "arrow.up.and.down"
        case .pan: return "hand.draw"
        case .mouseDrag: return "cursorarrow.motionlines"
        }
    }

    var nextMode: TouchInteractionMode {
        switch self {
        case .scroll: return .pan
        case .pan: return .mouseDrag
        case .mouseDrag: return .scroll
        }
    }
}

@MainActor
final class RemoteSessionController: ObservableObject {
    @Published private(set) var connectionState: RFBConnectionState = .disconnected
    @Published private(set) var frameImage: CGImage?
    @Published private(set) var frameSize: CGSize = .zero
    @Published private(set) var frameVersion: UInt64 = 0
    @Published private(set) var remoteClipboard: String?
    @Published var interactionMode: TouchInteractionMode = {
        if let raw = UserDefaults.standard.string(forKey: "macviewer.touch_interaction_mode.v1"),
           let saved = TouchInteractionMode(rawValue: raw) {
            return saved
        }
        return .scroll
    }() {
        didSet {
            UserDefaults.standard.set(interactionMode.rawValue, forKey: "macviewer.touch_interaction_mode.v1")
        }
    }
    @Published var scrollSpeedPreset: ScrollSpeedPreset = {
        let saved = UserDefaults.standard.double(forKey: "macviewer.scroll_speed_preset.v1")
        if let preset = ScrollSpeedPreset(rawValue: saved) {
            return preset
        }
        return .matchScreen
    }() {
        didSet {
            UserDefaults.standard.set(scrollSpeedPreset.rawValue, forKey: "macviewer.scroll_speed_preset.v1")
        }
    }
    @Published private(set) var isClosingAndLocking: Bool = false
    @Published var isKeyboardVisible: Bool = false
    @Published var isAutoKeyboardOnTextFieldEnabled: Bool = {
        if UserDefaults.standard.object(forKey: "macviewer.auto_keyboard_on_text.v1") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "macviewer.auto_keyboard_on_text.v1")
    }() {
        didSet {
            UserDefaults.standard.set(isAutoKeyboardOnTextFieldEnabled, forKey: "macviewer.auto_keyboard_on_text.v1")
        }
    }
    @Published var displayScaleMode: DisplayScaleMode = {
        if let raw = UserDefaults.standard.string(forKey: "macviewer.display_scale_mode.v1"),
           let saved = DisplayScaleMode(rawValue: raw) {
            return saved
        }
        return .readable
    }() {
        didSet {
            UserDefaults.standard.set(displayScaleMode.rawValue, forKey: "macviewer.display_scale_mode.v1")
        }
    }
    @Published var currentZoomPercent: Int = 100

    // MARK: - Focus Mode State (Companion + Vision OCR + Window Navigation)

    @Published private(set) var companionStatus: CompanionStatus?
    @Published private(set) var desktopSnapshot: DesktopSnapshot?
    @Published private(set) var focusedWindow: RemoteWindowInfo?
    @Published private(set) var appIcons: [String: UIImage] = [:]
    @Published private(set) var isRefreshingWindows: Bool = false
    @Published private(set) var companionDiagnostic: String?
    @Published private(set) var resolvedCompanionURL: URL?
    @Published private(set) var isRemoteScreenLocked: Bool = false
    @Published private(set) var isAutoUnlocking: Bool = false
    @Published private(set) var autoUnlockError: String?
    @Published var activeReader: ReadWindowResponse?
    @Published private(set) var isLoadingReader: Bool = false
    @Published var isTapToReadArmed: Bool = false
    @Published var statusToast: String?
    @Published var lastVisibleRemoteRect: CGRect = .zero
    @Published var remoteContentFrame: CGRect = .zero

    // MARK: - Focus Controls State (MacViewer 1.5.0 Hybrid Controls)

    @Published private(set) var activeWindowControls: WindowControlsResponse?
    @Published private(set) var isLoadingControls: Bool = false
    @Published var isFloatingControlsVisible: Bool = false

    // MARK: - Live Terminal Mode State

    @Published private(set) var terminalWindow: RemoteWindowInfo?
    @Published private(set) var terminalOutput: String = ""
    @Published private(set) var terminalSource: ReaderContentSource = .accessibility
    @Published private(set) var terminalOutputVersion: UInt64 = 0
    @Published private(set) var isTerminalRefreshing: Bool = false
    @Published var isTerminalLivePolling: Bool = true

    private var recentWindowIDs: [UInt32] = []
    private var lastReadTargetWindow: RemoteWindowInfo?
    private var lastReadTargetCrop: CGRect?
    private var activeReadTask: Task<Void, Never>?
    private var terminalPollTask: Task<Void, Never>?
    private var terminalBurstUntil: Date = .distantPast
    private var autoUnlockTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?
    private var inputFocusProbeTask: Task<Void, Never>?
    private var isDemoMode: Bool = false
    private var sessionPassword: String = ""
    private var hasAttemptedAutoUnlock: Bool = false

    private let client = RFBClient()
    private let companion = CompanionClient()
    private var lastConfig: RFBConnectionConfig?
    private var currentHost: MacHost?
    private var companionBaseURL: URL?

    var hasSavedSessionPassword: Bool {
        !sessionPassword.isEmpty
    }

    var isRFBConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    var isCompanionAvailable: Bool {
        companionStatus?.ok == true
    }

    var isCompanionAccessibilityTrusted: Bool {
        companionStatus?.capabilities.accessibilityTrusted == true
    }

    var windows: [RemoteWindowInfo] {
        desktopSnapshot?.windows ?? []
    }

    var remoteBackingScale: CGFloat {
        DesktopCoordinateMap.framebufferBackingScale(
            displays: desktopSnapshot?.displays ?? [],
            framebufferSize: frameSize
        )
    }

    init() {
        client.onStateChange = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.connectionState = state
                if case .connected(_, let w, let h) = state {
                    self.frameSize = CGSize(width: w, height: h)
                    self.triggerAutoUnlockIfNeeded()
                }
            }
        }

        client.onFramebufferUpdate = { [weak self] image, width, height in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.frameImage = image
                self.frameSize = CGSize(width: width, height: height)
                self.frameVersion &+= 1
            }
        }

        client.onServerClipboard = { [weak self] text in
            Task { @MainActor [weak self] in
                self?.remoteClipboard = text
            }
        }
    }

    func connect(host: MacHost, password: String) {
        isDemoMode = false
        currentHost = host
        sessionPassword = password
        hasAttemptedAutoUnlock = false
        isRemoteScreenLocked = false
        isAutoUnlocking = false
        autoUnlockError = nil
        let config = RFBConnectionConfig(
            host: host.host,
            port: host.port,
            username: host.username,
            password: password,
            sharedSession: true
        )
        lastConfig = config
        companionBaseURL = host.companionBaseURL
        resolvedCompanionURL = companionBaseURL
        companionDiagnostic = nil
        frameImage = nil
        frameSize = .zero
        companionStatus = nil
        desktopSnapshot = nil
        focusedWindow = nil
        client.connect(config: config)
        probeCompanion()
    }

    func reconnect() {
        guard let config = lastConfig else { return }
        hasAttemptedAutoUnlock = false
        autoUnlockError = nil
        client.connect(config: config)
        probeCompanion()
    }

    func disconnect() {
        isKeyboardVisible = false
        activeReadTask?.cancel()
        terminalPollTask?.cancel()
        autoUnlockTask?.cancel()
        toastClearTask?.cancel()
        inputFocusProbeTask?.cancel()
        sessionPassword = ""
        isRemoteScreenLocked = false
        isAutoUnlocking = false
        client.disconnect()
    }

    /// Locks the remote Mac immediately via Companion `POST /v1/screen/lock` when supported,
    /// falling back to an awaited flushed RFB ⌃⌘Q shortcut so it works even without an updated Companion.
    @discardableResult
    func lockMacScreen() async -> Bool {
        if isDemoMode {
            isRemoteScreenLocked = true
            showToast("Locked Mac")
            return true
        }
        if isRemoteScreenLocked {
            return true
        }

        if let baseURL = companionBaseURL,
           companionStatus?.capabilities.supportsScreenLock == true {
            if await companion.lockScreen(baseURL: baseURL) {
                isRemoteScreenLocked = true
                return true
            }
        }

        if isRFBConnected {
            await client.sendLockScreenShortcutAndFlush()
            isRemoteScreenLocked = true
            return true
        }

        return false
    }

    /// Locks the Mac (when connected & unlocked) and then closes the RFB connection cleanly.
    func lockMacAndDisconnect() async {
        guard !isClosingAndLocking else { return }
        isClosingAndLocking = true
        isKeyboardVisible = false
        activeReadTask?.cancel()
        terminalPollTask?.cancel()
        autoUnlockTask?.cancel()
        inputFocusProbeTask?.cancel()

        if isRFBConnected && !isDemoMode && !isRemoteScreenLocked {
            _ = await lockMacScreen()
        }

        disconnect()
        isClosingAndLocking = false
    }

    // MARK: - Companion Discovery & Window Catalog

    private func companionOverrideKey(for hostID: UUID) -> String {
        "macviewer.companion_override.\(hostID.uuidString)"
    }

    /// Resolves the Companion HTTPS base URL, auto-discovering `.ts.net` FQDN via MagicDNS if the host is a short name or Tailscale IP.
    private func resolveEffectiveCompanionBaseURL() async -> URL? {
        if let existing = companionBaseURL {
            resolvedCompanionURL = existing
            return existing
        }
        guard let host = currentHost else { return nil }
        if let direct = host.companionBaseURL {
            companionBaseURL = direct
            resolvedCompanionURL = direct
            return direct
        }
        if let saved = UserDefaults.standard.string(forKey: companionOverrideKey(for: host.id)),
           !saved.isEmpty,
           let url = CompanionEndpointResolver.resolveBaseURL(
               rfbHost: host.host,
               companionHost: saved,
               companionPort: host.companionPort
           ) {
            companionBaseURL = url
            resolvedCompanionURL = url
            return url
        }
        if let discoveredFQDN = await CompanionClient.discoverTailscaleFQDN(for: host.host),
           let url = CompanionEndpointResolver.resolveBaseURL(
               rfbHost: host.host,
               companionHost: discoveredFQDN,
               companionPort: host.companionPort
           ) {
            companionBaseURL = url
            resolvedCompanionURL = url
            return url
        }
        companionDiagnostic = "Host '\(host.host)' is not a .ts.net name and MagicDNS lookup did not return a .ts.net FQDN. Enter your Mac's .ts.net hostname below."
        return nil
    }

    func setManualCompanionHost(_ input: String) async {
        let port = currentHost?.companionPort ?? CompanionEndpointResolver.defaultPort
        guard let url = CompanionEndpointResolver.resolveBaseURL(
            rfbHost: currentHost?.host ?? "",
            companionHost: input,
            companionPort: port
        ) else {
            companionDiagnostic = "Invalid Companion host: '\(input)'"
            return
        }
        if let hostID = currentHost?.id {
            UserDefaults.standard.set(input.trimmingCharacters(in: .whitespacesAndNewlines), forKey: companionOverrideKey(for: hostID))
        }
        companionBaseURL = url
        resolvedCompanionURL = url
        companionDiagnostic = nil
        await refreshCompanionWindows()
    }

    func probeCompanion() {
        guard !isDemoMode else { return }
        Task { [weak self] in
            guard let self else { return }
            guard let baseURL = await self.resolveEffectiveCompanionBaseURL() else { return }
            switch await self.companion.probeStatus(baseURL: baseURL) {
            case .connected(let status):
                self.companionStatus = status
                self.isRemoteScreenLocked = status.screenLocked
                self.companionDiagnostic = nil
                self.triggerAutoUnlockIfNeeded()
                await self.refreshCompanionWindows()
            case .failed(let reason):
                self.companionStatus = nil
                self.companionDiagnostic = reason
            }
        }
    }

    /// Safely auto-types the saved connection password ONLY when macOS WindowServer confirms
    /// the screen is locked (`CGSSessionScreenIsLocked == true`), once per session.
    private func triggerAutoUnlockIfNeeded() {
        guard !isDemoMode,
              isRFBConnected,
              isRemoteScreenLocked,
              !sessionPassword.isEmpty,
              !hasAttemptedAutoUnlock else { return }
        hasAttemptedAutoUnlock = true
        submitLockScreenPassword(sessionPassword, isAutomatic: true)
    }

    func unlockWithSavedPassword() {
        guard !sessionPassword.isEmpty else { return }
        submitLockScreenPassword(sessionPassword, isAutomatic: false)
    }

    func submitLockScreenPassword(_ password: String, isAutomatic: Bool = false) {
        guard !password.isEmpty, isRFBConnected else { return }
        autoUnlockTask?.cancel()
        isAutoUnlocking = true
        autoUnlockError = nil

        autoUnlockTask = Task { [weak self] in
            guard let self else { return }
            // Wake lock screen and let password field focus cleanly
            if isAutomatic {
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            guard !Task.isCancelled else { return }
            self.client.sendKeyTap(keysym: RFBKeysym.shiftLeft)
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }

            // Type password directly as RFB keystrokes (never plaintext UI, never clipboard) + Return
            self.client.sendText(password)
            self.client.sendKeyTap(keysym: RFBKeysym.returnKey)

            // Verify unlock status via Companion (poll twice briefly)
            if let baseURL = await self.resolveEffectiveCompanionBaseURL() {
                for delayNs in [UInt64(900_000_000), UInt64(1_100_000_000)] {
                    try? await Task.sleep(nanoseconds: delayNs)
                    guard !Task.isCancelled else { return }
                    if case .connected(let st) = await self.companion.probeStatus(baseURL: baseURL) {
                        self.companionStatus = st
                        self.isRemoteScreenLocked = st.screenLocked
                        if !st.screenLocked {
                            self.isAutoUnlocking = false
                            self.autoUnlockError = nil
                            await self.refreshCompanionWindows()
                            return
                        }
                    }
                }
                if !Task.isCancelled && self.isRemoteScreenLocked {
                    self.isAutoUnlocking = false
                    self.autoUnlockError = isAutomatic
                        ? "Auto-unlock didn't complete. Enter password or retry."
                        : "Still locked. Check password and try again."
                }
            } else {
                // Without companion, we can't verify lock state; clear spinner after sending keys
                try? await Task.sleep(nanoseconds: 500_000_000)
                if !Task.isCancelled {
                    self.isAutoUnlocking = false
                    self.isRemoteScreenLocked = false
                }
            }
        }
    }

    func refreshCompanionWindows() async {
        guard !isDemoMode else { return }
        isRefreshingWindows = true
        defer { isRefreshingWindows = false }

        guard let baseURL = await resolveEffectiveCompanionBaseURL() else { return }
        let (snap, errMsg) = await companion.fetchWindows(baseURL: baseURL)
        if let snap {
            desktopSnapshot = snap
            isRemoteScreenLocked = snap.screenLocked
            companionDiagnostic = nil
            companionStatus = CompanionStatus(
                ok: true,
                version: companionStatus?.version ?? "1.0.0",
                sessionID: snap.sessionID,
                hostName: companionStatus?.hostName ?? (currentHost?.name ?? ""),
                screenLocked: snap.screenLocked,
                capabilities: snap.capabilities
            )
            if let active = snap.windows.first(where: \.isFocused) {
                focusedWindow = active
            } else if let current = focusedWindow, !snap.windows.contains(where: { $0.id == current.id }) {
                focusedWindow = snap.windows.first
            } else if focusedWindow == nil {
                focusedWindow = snap.windows.first
            }
            // Fetch missing app icons lazily in parallel
            let bundleIDs = Set(snap.windows.compactMap(\.bundleID)).filter { appIcons[$0] == nil }
            for bundleID in bundleIDs {
                Task { [weak self] in
                    guard let self else { return }
                    if let icon = await self.companion.fetchIcon(baseURL: baseURL, bundleID: bundleID) {
                        self.appIcons[bundleID] = icon
                    }
                }
            }
            Task { [weak self] in
                await self?.refreshActiveWindowControls()
            }
        } else if let errMsg {
            companionStatus = nil
            companionDiagnostic = errMsg
        }
    }

    func framebufferRect(for window: RemoteWindowInfo) -> CGRect? {
        DesktopCoordinateMap.framebufferRect(
            for: window.bounds,
            displays: desktopSnapshot?.displays ?? [],
            framebufferSize: frameSize
        )
    }

    func framebufferRect(forDesktopBounds bounds: CGRect) -> CGRect? {
        DesktopCoordinateMap.framebufferRect(
            for: bounds,
            displays: desktopSnapshot?.displays ?? [],
            framebufferSize: frameSize
        )
    }

    // MARK: - Focus Controls (MacViewer 1.5.0 Hybrid Rail + Floating Pills + Apps Close)

    /// Ranked controls for the current front window; falls back to reliable keyboard chrome
    /// (`Close ⌘W`, `Min ⌘M`, `Esc`) when Companion AX controls aren't available.
    var effectiveWindowControls: [WindowControlInfo] {
        if let resp = activeWindowControls, resp.ok, !resp.controls.isEmpty {
            return resp.controls
        }
        return [
            WindowControlInfo(id: "synthetic:close", title: "Close", role: "AXCloseButton", category: .windowChrome, bounds: .zero, isDestructive: true),
            WindowControlInfo(id: "synthetic:minimize", title: "Min", role: "AXMinimizeButton", category: .windowChrome, bounds: .zero),
            WindowControlInfo(id: "synthetic:escape", title: "Esc", role: "AXButton", category: .action, bounds: .zero)
        ]
    }

    var railWindowControls: [WindowControlInfo] {
        railWindowControls(maxDynamic: 5)
    }

    func railWindowControls(maxDynamic: Int) -> [WindowControlInfo] {
        WindowControlRanker.railControls(from: effectiveWindowControls, maxDynamic: maxDynamic)
    }

    var overlayWindowControls: [WindowControlInfo] {
        overlayWindowControls(maxCount: 7)
    }

    func overlayWindowControls(maxCount: Int) -> [WindowControlInfo] {
        WindowControlRanker.overlayControls(from: effectiveWindowControls, maxCount: maxCount)
    }

    var hasBlockingDialogInFront: Bool {
        activeWindowControls?.hasBlockingDialog == true
    }

    func refreshActiveWindowControls() async {
        guard !isDemoMode else { return }
        guard let win = focusedWindow,
              let baseURL = await resolveEffectiveCompanionBaseURL(),
              isCompanionAccessibilityTrusted else {
            return
        }
        isLoadingControls = true
        defer { isLoadingControls = false }

        if let resp = await companion.fetchWindowControls(baseURL: baseURL, id: win.id), resp.ok {
            activeWindowControls = resp
        }
    }

    func performControlAction(_ control: WindowControlInfo) {
        if isDemoMode {
            handleDemoControlAction(control)
            return
        }

        // Handle synthetic keyboard fallbacks directly via RFB
        if control.isSyntheticFallback {
            switch control.id {
            case "synthetic:close":
                sendKeyCombo(modifiers: [RFBKeysym.commandLeft], keysym: UInt32(Character("w").asciiValue!))
                showToast("Closed window (⌘W)")
            case "synthetic:minimize":
                sendKeyCombo(modifiers: [RFBKeysym.commandLeft], keysym: UInt32(Character("m").asciiValue!))
                showToast("Minimized window (⌘M)")
            case "synthetic:escape":
                sendKeyTap(RFBKeysym.escape)
                showToast("Sent Esc")
            default:
                break
            }
            schedulePostActionRefresh()
            return
        }

        guard let targetWindowID = activeWindowControls?.windowID ?? focusedWindow?.id else { return }

        Task { [weak self] in
            guard let self else { return }
            var succeeded = false
            if let baseURL = await self.resolveEffectiveCompanionBaseURL(),
               let resp = await self.companion.performWindowAction(baseURL: baseURL, id: targetWindowID, controlID: control.id),
               resp.ok {
                succeeded = true
            }

            if !succeeded {
                // Automatic RFB fallback: click exact control center (for Electron/WebKit controls that ignore AXPress)
                if control.bounds.width > 1, control.bounds.height > 1,
                   let fbRect = self.framebufferRect(forDesktopBounds: control.bounds) {
                    let center = CGPoint(x: fbRect.midX, y: fbRect.midY)
                    self.tap(at: center, count: 1)
                    succeeded = true
                } else if control.id == "chrome:close" {
                    self.sendKeyCombo(modifiers: [RFBKeysym.commandLeft], keysym: UInt32(Character("w").asciiValue!))
                    succeeded = true
                } else if control.id == "chrome:minimize" {
                    self.sendKeyCombo(modifiers: [RFBKeysym.commandLeft], keysym: UInt32(Character("m").asciiValue!))
                    succeeded = true
                }
            }

            if succeeded {
                if control.id == "chrome:close" {
                    self.showToast("Closed \(self.focusedWindow?.appName ?? "window")")
                } else if control.category == .toggle, let cur = control.boolValue {
                    self.showToast("\(control.compactLabel) → \(cur ? "OFF" : "ON")")
                } else {
                    self.showToast(control.compactLabel)
                }
                self.schedulePostActionRefresh()
            } else {
                self.showToast("Could not trigger \(control.compactLabel)")
            }
        }
    }

    func closeWindowFromSwitcher(_ window: RemoteWindowInfo) {
        if isDemoMode {
            if let snap = desktopSnapshot {
                let remaining = snap.windows.filter { $0.id != window.id }
                desktopSnapshot = DesktopSnapshot(
                    sessionID: snap.sessionID,
                    revision: snap.revision &+ 1,
                    screenLocked: snap.screenLocked,
                    displays: snap.displays,
                    windows: remaining,
                    capabilities: snap.capabilities
                )
                if focusedWindow?.id == window.id {
                    focusedWindow = remaining.first
                }
            }
            showToast("Closed \(window.appName)")
            return
        }

        // Optimistically remove from list for zero-lag feel
        if let snap = desktopSnapshot {
            let remaining = snap.windows.filter { $0.id != window.id }
            desktopSnapshot = DesktopSnapshot(
                sessionID: snap.sessionID,
                revision: snap.revision &+ 1,
                screenLocked: snap.screenLocked,
                displays: snap.displays,
                windows: remaining,
                capabilities: snap.capabilities
            )
            if focusedWindow?.id == window.id {
                focusedWindow = remaining.first
            }
        }

        Task { [weak self] in
            guard let self else { return }
            if let baseURL = await self.resolveEffectiveCompanionBaseURL() {
                let resp = await self.companion.closeWindow(baseURL: baseURL, id: window.id)
                if resp?.ok == true {
                    self.showToast("Closed \(window.appName)")
                } else {
                    // Fallback: focus window then send ⌘W
                    _ = await self.companion.focusWindow(baseURL: baseURL, id: window.id)
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    self.sendKeyCombo(modifiers: [RFBKeysym.commandLeft], keysym: UInt32(Character("w").asciiValue!))
                    self.showToast("Closed \(window.appName) (⌘W)")
                }
            }
            self.schedulePostActionRefresh()
        }
    }

    private func schedulePostActionRefresh() {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 240_000_000)
            await self?.refreshCompanionWindows()
            await self?.refreshActiveWindowControls()
        }
    }

    private func handleDemoControlAction(_ control: WindowControlInfo) {
        if control.id == "chrome:close" || control.id == "ax:0.1" || control.id == "ax:0.2" {
            showToast("AXPress: \(control.compactLabel)")
            if let current = activeWindowControls, current.hasBlockingDialog {
                // Dismiss demo popup and reveal Antigravity controls underneath
                activeWindowControls = WindowControlsResponse(
                    ok: true,
                    windowID: 102,
                    appName: "Notes",
                    title: "MacViewer Focus Plan",
                    windowBounds: CGRect(x: 760, y: 120, width: 600, height: 540),
                    hasBlockingDialog: false,
                    controls: [
                        WindowControlInfo(id: "chrome:close", title: "Close", role: "AXCloseButton", category: .windowChrome, bounds: CGRect(x: 774, y: 132, width: 14, height: 14), isDestructive: true),
                        WindowControlInfo(id: "chrome:minimize", title: "Min", role: "AXMinimizeButton", category: .windowChrome, bounds: CGRect(x: 794, y: 132, width: 14, height: 14)),
                        WindowControlInfo(id: "chrome:zoom", title: "Fit", role: "AXZoomButton", category: .windowChrome, bounds: CGRect(x: 814, y: 132, width: 14, height: 14)),
                        WindowControlInfo(id: "ax:1.0", title: "New Note", role: "AXButton", category: .toolbar, bounds: CGRect(x: 1240, y: 132, width: 90, height: 24), isPrimary: true)
                    ]
                )
            }
            return
        }
        showToast("AXPress: \(control.compactLabel)")
    }

    func loadDemoControlsPreview() {
        loadDemoPreviewFrame()
        let popupWin = RemoteWindowInfo(
            id: 103,
            pid: 1003,
            bundleID: "com.apple.systempreferences",
            appName: "Software Update",
            title: "Update Ready — Restart Now?",
            bounds: CGRect(x: 420, y: 240, width: 520, height: 260),
            zIndex: 0,
            isFocused: true
        )
        if let snap = desktopSnapshot {
            desktopSnapshot = DesktopSnapshot(
                sessionID: snap.sessionID,
                revision: snap.revision &+ 1,
                screenLocked: false,
                displays: snap.displays,
                windows: [popupWin] + snap.windows,
                capabilities: CompanionCapabilities(
                    accessibilityTrusted: true,
                    supportsWindowFocus: true,
                    supportsTextExtraction: true,
                    supportsPTY: true,
                    supportsWindowControls: true
                )
            )
        }
        focusedWindow = popupWin
        activeWindowControls = WindowControlsResponse(
            ok: true,
            windowID: 103,
            appName: "Software Update",
            title: "Update Ready — Restart Now?",
            windowBounds: popupWin.bounds,
            hasBlockingDialog: true,
            controls: WindowControlRanker.rank([
                WindowControlInfo(id: "chrome:close", title: "Close", role: "AXCloseButton", category: .windowChrome, bounds: CGRect(x: 436, y: 254, width: 14, height: 14), isDestructive: true),
                WindowControlInfo(id: "chrome:minimize", title: "Min", role: "AXMinimizeButton", category: .windowChrome, bounds: CGRect(x: 456, y: 254, width: 14, height: 14)),
                WindowControlInfo(id: "chrome:zoom", title: "Fit", role: "AXZoomButton", category: .windowChrome, bounds: CGRect(x: 476, y: 254, width: 14, height: 14)),
                WindowControlInfo(id: "ax:0.1", title: "Later", role: "AXButton", category: .dialog, bounds: CGRect(x: 710, y: 446, width: 88, height: 28)),
                WindowControlInfo(id: "ax:0.2", title: "Restart Now", role: "AXButton", category: .dialog, bounds: CGRect(x: 810, y: 446, width: 112, height: 28), isPrimary: true)
            ])
        )
        isFloatingControlsVisible = true
    }

    func focusWindow(
        _ window: RemoteWindowInfo,
        onFrameRect: @escaping (CGRect) -> Void
    ) {
        recordWindowVisit(window.id)
        focusedWindow = window

        // Immediate local viewport animation using cached bounds (<16ms feel!)
        if let rect = framebufferRect(for: window) {
            onFrameRect(rect)
        }

        if isDemoMode {
            showToast("Focused \(window.appName)")
            return
        }

        guard let baseURL = companionBaseURL else { return }
        Task { [weak self] in
            guard let self else { return }
            if let resp = await self.companion.focusWindow(baseURL: baseURL, id: window.id),
               resp.ok, let updated = resp.window {
                self.focusedWindow = updated
                if let rect = self.framebufferRect(for: updated) {
                    onFrameRect(rect)
                }
            }
            await self.refreshCompanionWindows()
        }
    }

    func switchToPreviousWindow(onFrameRect: @escaping (CGRect) -> Void) {
        if recentWindowIDs.count >= 2 {
            let prevID = recentWindowIDs[1]
            if let prev = windows.first(where: { $0.id == prevID }) {
                focusWindow(prev, onFrameRect: onFrameRect)
                showToast("Switched to \(prev.appName)")
                return
            }
        }
        // Fallback: macOS Command+Tab via fixed RFB Super_L mapping
        sendKeyCombo(modifiers: [RFBKeysym.commandLeft], keysym: RFBKeysym.tab)
        showToast("Previous App (⌘Tab)")
    }

    private func recordWindowVisit(_ id: UInt32) {
        recentWindowIDs.removeAll { $0 == id }
        recentWindowIDs.insert(id, at: 0)
        if recentWindowIDs.count > 12 {
            recentWindowIDs.removeLast()
        }
    }

    // MARK: - Fitted Text Reader (Companion AX -> Vision OCR Seamless Fallback)

    func readWindow(_ window: RemoteWindowInfo) {
        recordWindowVisit(window.id)
        focusedWindow = window
        lastReadTargetWindow = window
        lastReadTargetCrop = framebufferRect(for: window)
        performRead(window: window, explicitCrop: lastReadTargetCrop)
    }

    func readAtFramebufferPoint(_ point: CGPoint) {
        isTapToReadArmed = false
        if let matched = DesktopCoordinateMap.hitTestWindow(
            atFramebufferPoint: point,
            windows: windows,
            displays: desktopSnapshot?.displays ?? [],
            framebufferSize: frameSize
        ) {
            readWindow(matched)
            return
        }

        // Pure-RFB smart tap region crop around tap point
        let crop = WindowViewportMath.smartTapRegion(around: point, remoteSize: frameSize)
        lastReadTargetWindow = nil
        lastReadTargetCrop = crop
        performRead(window: nil, explicitCrop: crop)
    }

    func readCurrentContext() {
        if let window = focusedWindow {
            readWindow(window)
            return
        }
        if let top = windows.first {
            readWindow(top)
            return
        }
        let crop: CGRect? = (!lastVisibleRemoteRect.isNull && lastVisibleRemoteRect.width >= 60)
            ? lastVisibleRemoteRect
            : nil
        lastReadTargetWindow = nil
        lastReadTargetCrop = crop
        performRead(window: nil, explicitCrop: crop)
    }

    func refreshActiveReader() {
        performRead(window: lastReadTargetWindow, explicitCrop: lastReadTargetCrop)
    }

    func scrollRemoteAndRefreshReader(down: Bool) {
        let targetPoint: CGPoint
        if let crop = lastReadTargetCrop, !crop.isNull, !crop.isEmpty {
            targetPoint = CGPoint(x: crop.midX, y: crop.midY)
        } else {
            targetPoint = CGPoint(x: frameSize.width * 0.5, y: frameSize.height * 0.5)
        }
        // Negative verticalSteps scrolls content down (viewing lower lines)
        scroll(at: targetPoint, verticalSteps: down ? -5 : 5, horizontalSteps: 0)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 280_000_000)
            self?.refreshActiveReader()
        }
    }

    private func performRead(window: RemoteWindowInfo?, explicitCrop: CGRect?) {
        activeReadTask?.cancel()
        isLoadingReader = true

        activeReadTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingReader = false }

            // Demo mode: return crisp AX or Vision OCR from the synthetic rendered desktop
            if self.isDemoMode {
                if let img = self.frameImage {
                    let result = await VisionTextReaderService.recognizeText(
                        in: img,
                        cropRect: explicitCrop,
                        windowID: window?.id,
                        appName: window?.appName ?? "Mac Screen",
                        title: window?.displayTitle ?? "Visible Region",
                        preferredKind: window?.prefersCodeReader == true ? .code : nil
                    )
                    if !Task.isCancelled {
                        self.activeReader = result
                    }
                }
                return
            }

            // 1. Try Mac Companion live Accessibility text first (fast, exact, zero OCR errors!)
            if let window,
               let baseURL = self.companionBaseURL,
               self.isCompanionAccessibilityTrusted {
                if let axResp = await self.companion.readWindow(baseURL: baseURL, id: window.id),
                   axResp.ok,
                   !axResp.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if !Task.isCancelled {
                        self.activeReader = axResp
                    }
                    return
                }
            }

            // 2. Seamless fallback: on-device Apple Vision OCR on native-resolution window crop
            guard let image = self.frameImage else {
                if !Task.isCancelled {
                    self.activeReader = ReadWindowResponse(
                        ok: false,
                        windowID: window?.id,
                        appName: window?.appName ?? "Mac Screen",
                        title: window?.displayTitle ?? "Screen",
                        source: .visionOCR,
                        kind: .document,
                        text: "",
                        message: "Waiting for screen frame from Mac."
                    )
                }
                return
            }

            let ocrResult = await VisionTextReaderService.recognizeText(
                in: image,
                cropRect: explicitCrop,
                windowID: window?.id,
                appName: window?.appName ?? "Mac Screen",
                title: window?.displayTitle ?? "Selected Area",
                preferredKind: window?.prefersCodeReader == true ? .code : nil
            )
            if !Task.isCancelled {
                self.activeReader = ocrResult
            }
        }
    }

    // MARK: - Live Terminal Mode (Auto-Streaming Output + Direct Inline Commands)

    func openTerminalMode(
        for window: RemoteWindowInfo,
        onFrameRect: @escaping (CGRect) -> Void
    ) {
        if terminalWindow?.id != window.id {
            terminalOutput = ""
        }
        terminalWindow = window
        isTerminalLivePolling = true
        terminalBurstUntil = Date().addingTimeInterval(4.0)
        focusWindow(window, onFrameRect: onFrameRect)
        refreshTerminalNow()
        startTerminalPolling()
    }

    func stopTerminalPolling() {
        terminalPollTask?.cancel()
        terminalPollTask = nil
    }

    func refreshTerminalNow() {
        Task { [weak self] in
            await self?.fetchTerminalOutputOnce()
        }
    }

    func sendTerminalCommand(_ command: String) {
        if !command.isEmpty {
            let isPureASCII = command.unicodeScalars.allSatisfy { $0.value <= 0x7E }
            if isPureASCII && command.count <= 400 {
                client.sendText(command)
            } else {
                sendClipboardText(command, pasteOnMac: true)
            }
        }
        client.sendKeyTap(keysym: RFBKeysym.returnKey)

        if isDemoMode {
            let echoed = command.isEmpty ? "" : "\n$ \(command)\n(demo command executed)\n$ "
            if !echoed.isEmpty {
                terminalOutput += echoed
                terminalOutputVersion &+= 1
            }
            return
        }
        triggerTerminalBurstRefresh()
    }

    func sendTerminalKey(_ keysym: UInt32, modifiers: [UInt32] = []) {
        if modifiers.isEmpty {
            client.sendKeyTap(keysym: keysym)
        } else {
            client.sendKeyCombo(modifiers: modifiers, keysym: keysym)
        }
        triggerTerminalBurstRefresh()
    }

    func sendTerminalRawText(_ text: String, modifiers: [UInt32] = []) {
        guard !text.isEmpty else { return }
        client.sendText(text, modifiers: modifiers)
        triggerTerminalBurstRefresh()
    }

    private func triggerTerminalBurstRefresh() {
        terminalBurstUntil = Date().addingTimeInterval(4.5)
        guard !isDemoMode else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            await self?.fetchTerminalOutputOnce()
            try? await Task.sleep(nanoseconds: 320_000_000)
            await self?.fetchTerminalOutputOnce()
        }
    }

    private func startTerminalPolling() {
        terminalPollTask?.cancel()
        guard !isDemoMode else { return }
        terminalPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let inBurst = Date() < self.terminalBurstUntil
                let intervalNs: UInt64 = inBurst ? 450_000_000 : 1_300_000_000
                try? await Task.sleep(nanoseconds: intervalNs)
                guard !Task.isCancelled else { break }
                if self.isTerminalLivePolling {
                    await self.fetchTerminalOutputOnce()
                }
            }
        }
    }

    private func fetchTerminalOutputOnce() async {
        guard !isDemoMode, !isTerminalRefreshing else { return }
        isTerminalRefreshing = true
        defer { isTerminalRefreshing = false }

        // 1. Live Accessibility extraction (fast ~20-60ms on macOS Terminal.app / iTerm2)
        if let win = terminalWindow,
           let baseURL = await resolveEffectiveCompanionBaseURL(),
           isCompanionAccessibilityTrusted {
            if let resp = await companion.readWindow(baseURL: baseURL, id: win.id),
               resp.ok, !resp.text.isEmpty {
                let cleaned = TerminalBufferCleaner.clean(resp.text)
                if cleaned != terminalOutput || terminalSource != .accessibility {
                    terminalOutput = cleaned
                    terminalSource = .accessibility
                    terminalOutputVersion &+= 1
                }
                return
            }
        }

        // 2. Seamless Vision OCR fallback for GPU terminals (Ghostty/Alacritty/Kitty) or no companion
        guard let image = frameImage else { return }
        let crop = terminalWindow.flatMap { framebufferRect(for: $0) }
        let ocr = await VisionTextReaderService.recognizeText(
            in: image,
            cropRect: crop,
            windowID: terminalWindow?.id,
            appName: terminalWindow?.appName ?? "Terminal",
            title: terminalWindow?.displayTitle ?? "Shell",
            preferredKind: .code
        )
        if ocr.ok, !ocr.text.isEmpty {
            let cleaned = TerminalBufferCleaner.clean(ocr.text)
            if cleaned != terminalOutput || terminalSource != .visionOCR {
                terminalOutput = cleaned
                terminalSource = .visionOCR
                terminalOutputVersion &+= 1
            }
        }
    }

    func loadDemoTerminalMode() {
        isDemoMode = true
        let demoTerm = RemoteWindowInfo(
            id: 101,
            pid: 1001,
            bundleID: "com.apple.Terminal",
            appName: "Terminal",
            title: "macviewer — zsh",
            bounds: CGRect(x: 80, y: 90, width: 650, height: 520),
            zIndex: 0,
            isFocused: true
        )
        terminalWindow = demoTerm
        focusedWindow = demoTerm
        terminalSource = .accessibility
        terminalOutput = """
        Last login: Fri Dec 18 10:52:14 on ttys003
        alex@mac ~/code/ios-tools/macviewer (task/macviewer)
        $ swift test
        Building for debugging...
        Build complete! (1.12s)
        Test Suite 'All tests' passed.
        Executed 22 tests, with 0 failures in 4.08s
        alex@mac ~/code/ios-tools/macviewer (task/macviewer)
        $ git status -sb
        ## task/macviewer...origin/task/macviewer
        alex@mac ~/code/ios-tools/macviewer (task/macviewer)
        $ _
        """
        terminalOutputVersion &+= 1
    }

    // MARK: - Pointer, Keyboard & Reliable macOS Shortcuts

    func tap(at remotePoint: CGPoint, count: Int = 1) {
        client.sendClick(x: Int(remotePoint.x.rounded()), y: Int(remotePoint.y.rounded()), button: .left, count: count)
        probeTextInputFocusAfterTap(at: remotePoint)
    }

    private func probeTextInputFocusAfterTap(at remotePoint: CGPoint) {
        inputFocusProbeTask?.cancel()
        guard isAutoKeyboardOnTextFieldEnabled,
              !isKeyboardVisible,
              !isTapToReadArmed,
              !isRemoteScreenLocked else {
            return
        }

        if isDemoMode {
            // In demo preview, tapping inside the demo Terminal or Notes editor opens the keyboard.
            if let hit = DesktopCoordinateMap.hitTestWindow(
                atFramebufferPoint: remotePoint,
                windows: windows,
                displays: desktopSnapshot?.displays ?? [],
                framebufferSize: frameSize
            ), (hit.isTerminalApp || hit.appName == "Notes") {
                isKeyboardVisible = true
            }
            return
        }

        guard isCompanionAvailable && isCompanionAccessibilityTrusted,
              let baseURL = companionBaseURL else {
            return
        }

        let desktopPoint = DesktopCoordinateMap.desktopPoint(
            forFramebufferPoint: remotePoint,
            displays: desktopSnapshot?.displays ?? [],
            framebufferSize: frameSize
        )

        inputFocusProbeTask = Task { [weak self] in
            // Give macOS a brief moment to deliver the RFB click and update AX focus.
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard let self, !Task.isCancelled, !self.isKeyboardVisible, !self.isTapToReadArmed else { return }
            guard let resp = await self.companion.inspectInputFocus(baseURL: baseURL, desktopPoint: desktopPoint),
                  !Task.isCancelled,
                  resp.ok,
                  resp.isTextInput else {
                return
            }
            if !self.isKeyboardVisible {
                self.isKeyboardVisible = true
            }
        }
    }

    func rightClick(at remotePoint: CGPoint) {
        client.sendClick(x: Int(remotePoint.x.rounded()), y: Int(remotePoint.y.rounded()), button: .right, count: 1)
    }

    func dragBegan(at remotePoint: CGPoint) {
        client.sendPointerEvent(x: Int(remotePoint.x.rounded()), y: Int(remotePoint.y.rounded()), buttonMask: RFBMouseButton.left.rawValue)
    }

    func dragMoved(to remotePoint: CGPoint) {
        client.sendPointerEvent(x: Int(remotePoint.x.rounded()), y: Int(remotePoint.y.rounded()), buttonMask: RFBMouseButton.left.rawValue)
    }

    func dragEnded(at remotePoint: CGPoint) {
        client.sendPointerEvent(x: Int(remotePoint.x.rounded()), y: Int(remotePoint.y.rounded()), buttonMask: 0)
    }

    func scroll(at remotePoint: CGPoint, verticalSteps: Int, horizontalSteps: Int = 0) {
        client.sendScroll(
            x: Int(remotePoint.x.rounded()),
            y: Int(remotePoint.y.rounded()),
            verticalSteps: verticalSteps,
            horizontalSteps: horizontalSteps
        )
    }

    func sendText(_ text: String, modifiers: [UInt32] = []) {
        client.sendText(text, modifiers: modifiers)
    }

    func sendKeyTap(_ keysym: UInt32, modifiers: [UInt32] = []) {
        if modifiers.isEmpty {
            client.sendKeyTap(keysym: keysym)
        } else {
            client.sendKeyCombo(modifiers: modifiers, keysym: keysym)
        }
    }

    func sendKeyCombo(modifiers: [UInt32], keysym: UInt32) {
        client.sendKeyCombo(modifiers: modifiers, keysym: keysym)
    }

    func sendClipboardText(_ text: String, pasteOnMac: Bool = true) {
        guard !text.isEmpty else { return }
        client.sendClientCutText(text)
        if pasteOnMac {
            client.sendKeyCombo(modifiers: [RFBKeysym.commandLeft], keysym: UInt32(Character("v").asciiValue!))
        }
    }

    /// Sends drafted text cleanly from the native iPhone Composer.
    /// Uses direct RFB keystrokes for ASCII (avoiding flaky macOS ClientCutText) and clipboard paste for non-ASCII.
    func sendDraftText(_ text: String, pressReturn: Bool) {
        guard !text.isEmpty else { return }
        let isPureASCII = text.unicodeScalars.allSatisfy { $0.value <= 0x7E }
        if isPureASCII && text.count <= 400 {
            client.sendText(text)
        } else {
            sendClipboardText(text, pasteOnMac: true)
        }
        if pressReturn {
            client.sendKeyTap(keysym: RFBKeysym.returnKey)
        }
        showToast(pressReturn ? "Sent to Mac" : "Inserted text")
    }

    func triggerMissionControl() {
        client.sendKeyCombo(modifiers: [RFBKeysym.controlLeft], keysym: RFBKeysym.up)
        showToast("Mission Control (⌃↑)")
    }

    func openSpotlight() {
        client.sendKeyCombo(modifiers: [RFBKeysym.commandLeft], keysym: RFBKeysym.space)
        showToast("Spotlight (⌘Space)")
    }

    func cycleAppWindows() {
        client.sendKeyCombo(modifiers: [RFBKeysym.commandLeft], keysym: RFBKeysym.grave)
        showToast("Next Window (⌘`)")
    }

    func requestRefresh() {
        client.requestFullRefresh()
    }

    func showToast(_ text: String) {
        statusToast = text
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled {
                self?.statusToast = nil
            }
        }
    }

    func loadDemoAntigravityReader() {
        let chunks = [
            AXTextChunk(path: [0], block: nil, role: "AXStaticText", frame: CGRect(x: 320, y: 100, width: 80, height: 18), text: "You said"),
            AXTextChunk(path: [1], block: nil, role: "AXStaticText", frame: CGRect(x: 320, y: 126, width: 420, height: 18), text: "current agy window looks like this in reading view. it's not readable. do another round of hillclimb on reader quality please"),
            AXTextChunk(path: [2], block: nil, role: "AXStaticText", frame: CGRect(x: 320, y: 170, width: 90, height: 18), text: "Agent said"),
            AXTextChunk(path: [3], block: nil, role: "AXHeading", frame: CGRect(x: 320, y: 204, width: 160, height: 22), text: "What Improved"),
            AXTextChunk(path: [4], block: nil, role: "AXStaticText", frame: CGRect(x: 320, y: 238, width: 20, height: 18), text: "1. "),
            AXTextChunk(path: [5], block: nil, role: "AXStaticText", frame: CGRect(x: 340, y: 238, width: 280, height: 18), text: "Multi-Column Layout & Chrome Stripping:"),
            AXTextChunk(path: [6], block: nil, role: "AXStaticText", frame: CGRect(x: 320, y: 266, width: 12, height: 18), text: "• "),
            AXTextChunk(path: [7], block: nil, role: "AXStaticText", frame: CGRect(x: 332, y: 266, width: 420, height: 18), text: "Strips top titlebars, bottom status bars, and top-right notification banners without clipping single-pane windows."),
            AXTextChunk(path: [8], block: nil, role: "AXStaticText", frame: CGRect(x: 320, y: 300, width: 12, height: 18), text: "• "),
            AXTextChunk(path: [9], block: nil, role: "AXStaticText", frame: CGRect(x: 332, y: 300, width: 440, height: 18), text: "Isolates the dominant reading pane so left sidebars never interleave with main content."),
            AXTextChunk(path: [10], block: nil, role: "AXStaticText", frame: CGRect(x: 320, y: 344, width: 20, height: 18), text: "2. "),
            AXTextChunk(path: [11], block: nil, role: "AXStaticText", frame: CGRect(x: 340, y: 344, width: 290, height: 18), text: "Electron/Chromium Live AX Extractor:"),
            AXTextChunk(path: [12], block: nil, role: "AXStaticText", frame: CGRect(x: 320, y: 372, width: 12, height: 18), text: "• "),
            AXTextChunk(path: [13], block: nil, role: "AXStaticText", frame: CGRect(x: 332, y: 372, width: 140, height: 18), text: "Activates "),
            AXTextChunk(path: [14], block: nil, role: "AXStaticText", frame: CGRect(x: 472, y: 372, width: 160, height: 18), text: "AXManualAccessibility"),
            AXTextChunk(path: [15], block: nil, role: "AXStaticText", frame: CGRect(x: 632, y: 372, width: 240, height: 18), text: " and joins inline bold/code spans cleanly on the same line."),
            AXTextChunk(path: [16], block: nil, role: "AXStaticText", frame: CGRect(x: 320, y: 406, width: 12, height: 18), text: "• "),
            AXTextChunk(path: [17], block: nil, role: "AXStaticText", frame: CGRect(x: 332, y: 406, width: 440, height: 18), text: "Auto-scrolls conversations straight to the latest reply with a one-tap Latest jump button.")
        ]
        let text = AXTextAssembler.assemble(chunks, kind: .document)
        self.activeReader = ReadWindowResponse(
            ok: true,
            windowID: 47,
            appName: "Antigravity",
            title: "Optimize Project For iOS",
            source: .accessibility,
            kind: .document,
            text: text,
            truncated: false,
            capturedAt: Date(),
            message: nil
        )
    }

    // MARK: - Rich Demo Preview Frame (Real Rendered Text + Demo Companion Windows)

    func loadDemoPreviewFrame() {
        isDemoMode = true
        let width: CGFloat = 1440
        let height: CGFloat = 900

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
        let uiImage = renderer.image { ctx in
            let cg = ctx.cgContext
            let cs = CGColorSpaceCreateDeviceRGB()

            // Wallpaper gradient
            let colors = [
                UIColor(red: 0.08, green: 0.14, blue: 0.28, alpha: 1).cgColor,
                UIColor(red: 0.13, green: 0.30, blue: 0.50, alpha: 1).cgColor,
                UIColor(red: 0.09, green: 0.18, blue: 0.34, alpha: 1).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 0.55, 1]) {
                cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: width, y: height), options: [])
            }

            // Menu bar
            UIColor(red: 0.06, green: 0.08, blue: 0.12, alpha: 0.90).setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: width, height: 30))

            // 1. Dark Terminal window with REAL legible text for Vision OCR verification
            let term = CGRect(x: 80, y: 90, width: 650, height: 520)
            UIColor(red: 0.09, green: 0.10, blue: 0.13, alpha: 0.98).setFill()
            UIBezierPath(roundedRect: term, cornerRadius: 14).fill()
            UIColor(red: 0.15, green: 0.17, blue: 0.21, alpha: 1).setFill()
            UIRectFill(CGRect(x: term.minX, y: term.minY, width: term.width, height: 36))

            let termTitleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
                .foregroundColor: UIColor(white: 0.85, alpha: 1)
            ]
            "Terminal — train.py (zsh)".draw(at: CGPoint(x: term.minX + 90, y: term.minY + 9), withAttributes: termTitleAttrs)

            let termBody = """
            $ python3 train.py --epochs 20 --lr 3e-4
            Epoch 18/20 | loss=0.0412 | val_acc=0.948
            Epoch 19/20 | loss=0.0389 | val_acc=0.952
            Epoch 20/20 | loss=0.0361 | val_acc=0.957
            Saved checkpoint to /data/models/run_2026.pt
            All 16 RFBCore + FocusCore tests passed.
            $ _
            """
            let monoAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 18, weight: .regular),
                .foregroundColor: UIColor(red: 0.68, green: 0.94, blue: 0.78, alpha: 1)
            ]
            termBody.draw(
                in: CGRect(x: term.minX + 24, y: term.minY + 56, width: term.width - 48, height: term.height - 76),
                withAttributes: monoAttrs
            )

            // 2. Light Notes / Claude window with REAL readable paragraphs
            let notes = CGRect(x: 760, y: 120, width: 600, height: 540)
            UIColor(red: 0.97, green: 0.98, blue: 0.99, alpha: 0.99).setFill()
            UIBezierPath(roundedRect: notes, cornerRadius: 14).fill()
            UIColor(red: 0.90, green: 0.92, blue: 0.95, alpha: 1).setFill()
            UIRectFill(CGRect(x: notes.minX, y: notes.minY, width: notes.width, height: 38))

            let noteTitleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
                .foregroundColor: UIColor(white: 0.20, alpha: 1)
            ]
            "Notes — MacViewer Focus Plan".draw(at: CGPoint(x: notes.minX + 90, y: notes.minY + 10), withAttributes: noteTitleAttrs)

            let noteBody = """
            MacViewer Focus Architecture

            Switch apps from the native iOS Mission Control sheet without squinting at a tiny desktop.

            Tap any window with text to open a vertically scrolling iPhone reader powered by live Accessibility text and on-device Vision OCR fallback.

            Draft replies locally with dictation or swipe typing, then send cleanly to your Mac.
            """
            let docAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 19, weight: .regular),
                .foregroundColor: UIColor(red: 0.12, green: 0.14, blue: 0.18, alpha: 1)
            ]
            noteBody.draw(
                in: CGRect(x: notes.minX + 28, y: notes.minY + 58, width: notes.width - 56, height: notes.height - 80),
                withAttributes: docAttrs
            )

            // Dock
            let dock = CGRect(x: 380, y: 816, width: 680, height: 66)
            UIColor(white: 1.0, alpha: 0.18).setFill()
            UIBezierPath(roundedRect: dock, cornerRadius: 20).fill()
        }

        if let cgImg = uiImage.cgImage {
            self.frameImage = cgImg
            self.frameSize = CGSize(width: cgImg.width, height: cgImg.height)
            self.frameVersion &+= 1
            self.connectionState = .connected(desktopName: "Mac mini (Demo)", width: cgImg.width, height: cgImg.height)
        }

        let demoCaps = CompanionCapabilities(
            accessibilityTrusted: true,
            supportsWindowFocus: true,
            supportsTextExtraction: true
        )
        let termWin = RemoteWindowInfo(
            id: 101,
            pid: 1001,
            bundleID: "com.apple.Terminal",
            appName: "Terminal",
            title: "train.py — zsh",
            bounds: CGRect(x: 80, y: 90, width: 650, height: 520),
            zIndex: 0,
            isFocused: true
        )
        let notesWin = RemoteWindowInfo(
            id: 102,
            pid: 1002,
            bundleID: "com.apple.Notes",
            appName: "Notes",
            title: "MacViewer Focus Plan",
            bounds: CGRect(x: 760, y: 120, width: 600, height: 540),
            zIndex: 1,
            isFocused: false
        )
        self.companionStatus = CompanionStatus(
            ok: true,
            version: "1.0.0",
            sessionID: "demo",
            hostName: "Mac mini",
            capabilities: demoCaps
        )
        self.desktopSnapshot = DesktopSnapshot(
            sessionID: "demo",
            revision: 1,
            displays: [
                DesktopDisplayInfo(
                    id: 1,
                    bounds: CGRect(x: 0, y: 0, width: width, height: height),
                    pixelWidth: Int(width),
                    pixelHeight: Int(height),
                    isMain: true
                )
            ],
            windows: [termWin, notesWin],
            capabilities: demoCaps
        )
        self.focusedWindow = termWin
    }
}
