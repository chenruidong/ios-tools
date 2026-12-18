import SwiftUI

private enum FocusSheet: Identifiable {
    case apps
    case reader
    case composer
    case controls

    var id: Int {
        switch self {
        case .apps: return 1
        case .reader: return 2
        case .composer: return 3
        case .controls: return 4
        }
    }
}

struct RemoteSessionView: View {
    let host: MacHost
    let password: String
    let isDemoPreview: Bool
    let initialDemoSheet: String?
    let onClose: () -> Void

    @Environment(\.horizontalSizeClass) private var sizeClass
    @StateObject private var controller = RemoteSessionController()
    @State private var zoomCommand: ZoomCommand?
    @State private var zoomCommandToken = 0
    @State private var isHUDCollapsed = false
    @State private var activeSheet: FocusSheet?
    @State private var isTerminalModePresented = false
    @State private var dismissedLockOverlay = false
    @State private var manualUnlockPassword = ""
    @FocusState private var isUnlockFieldFocused: Bool

    private var isCompactPhone: Bool { sizeClass == .compact }

    init(
        host: MacHost,
        password: String,
        isDemoPreview: Bool = false,
        initialDemoSheet: String? = nil,
        onClose: @escaping () -> Void
    ) {
        self.host = host
        self.password = password
        self.isDemoPreview = isDemoPreview
        self.initialDemoSheet = initialDemoSheet
        self.onClose = onClose
    }

    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.05, blue: 0.07)
                .ignoresSafeArea()

            RemoteDesktopCanvasView(
                image: controller.frameImage,
                frameSize: controller.frameSize,
                frameVersion: controller.frameVersion,
                interactionMode: controller.interactionMode,
                displayScaleMode: controller.displayScaleMode,
                isTapToReadArmed: controller.isTapToReadArmed,
                bottomChromeInset: isCompactPhone ? 132 : 0,
                isKeyboardVisible: $controller.isKeyboardVisible,
                zoomCommand: zoomCommand,
                zoomCommandToken: zoomCommandToken,
                onTap: { pt, count in
                    controller.tap(at: pt, count: count)
                },
                onTapToRead: { pt in
                    controller.readAtFramebufferPoint(pt)
                    activeSheet = .reader
                },
                onRightClick: { pt in
                    controller.rightClick(at: pt)
                },
                onDragBegan: { pt in
                    controller.dragBegan(at: pt)
                },
                onDragMoved: { pt in
                    controller.dragMoved(to: pt)
                },
                onDragEnded: { pt in
                    controller.dragEnded(at: pt)
                },
                onScroll: { pt, vSteps, hSteps in
                    controller.scroll(at: pt, verticalSteps: vSteps, horizontalSteps: hSteps)
                },
                onTextInput: { text, mods in
                    controller.sendText(text, modifiers: mods)
                },
                onKeyTap: { keysym, mods in
                    controller.sendKeyTap(keysym, modifiers: mods)
                },
                onPasteClipboard: { text in
                    controller.sendClipboardText(text, pasteOnMac: true)
                },
                onOpenDraftComposer: {
                    activeSheet = .composer
                },
                onZoomPercentChanged: { pct in
                    controller.currentZoomPercent = pct
                },
                onVisibleRemoteRectChanged: { rect in
                    controller.lastVisibleRemoteRect = rect
                },
                onRemoteContentFrameChanged: { frame in
                    controller.remoteContentFrame = frame
                }
            )
            .ignoresSafeArea()

            // On-demand floating thumb-sized control pills directly over the front Mac window
            if controller.isFloatingControlsVisible && !controller.isKeyboardVisible && !controller.isRemoteScreenLocked {
                FloatingControlsOverlayView(
                    controller: controller,
                    onOpenControlsSheet: { activeSheet = .controls }
                )
            }

            statusOverlay

            if controller.isRFBConnected && controller.isRemoteScreenLocked && !dismissedLockOverlay {
                lockScreenOverlay
            }

            if isCompactPhone {
                compactPhoneOverlay
            } else {
                regularPadOverlay
            }

            if let toast = controller.statusToast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.9), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 0.75))
                        .padding(.bottom, isCompactPhone ? 138 : 24)
                }
                .allowsHitTesting(false)
            }
        }
        .transaction { $0.animation = nil }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .apps:
                AppSwitcherSheet(
                    controller: controller,
                    onSelectWindow: { window, action in
                        switch action {
                        case .openTerminal:
                            activeSheet = nil
                            controller.openTerminalMode(for: window) { rect in
                                issueZoomCommand(.frameRect(rect))
                            }
                            isTerminalModePresented = true
                        case .openReader:
                            controller.focusWindow(window) { rect in
                                issueZoomCommand(.frameRect(rect))
                            }
                            controller.readWindow(window)
                            activeSheet = .reader
                        case .frameLive:
                            activeSheet = nil
                            controller.focusWindow(window) { rect in
                                issueZoomCommand(.frameRect(rect))
                            }
                        }
                    },
                    onCloseWindow: { window in
                        controller.closeWindowFromSwitcher(window)
                    },
                    onDismiss: { activeSheet = nil }
                )

            case .reader:
                WindowReaderSheet(
                    controller: controller,
                    onOpenComposer: {
                        activeSheet = .composer
                    },
                    onJumpToLive: {
                        activeSheet = nil
                        if let win = controller.focusedWindow, let rect = controller.framebufferRect(for: win) {
                            issueZoomCommand(.frameRect(rect))
                        }
                    },
                    onDismiss: { activeSheet = nil }
                )

            case .composer:
                DraftComposerSheet(
                    controller: controller,
                    onSwitchToDirectKeyboard: {
                        activeSheet = nil
                        controller.isKeyboardVisible = true
                    },
                    onDismiss: { activeSheet = nil }
                )

            case .controls:
                WindowControlsSheet(
                    controller: controller,
                    onToggleFloatingPills: {
                        controller.isFloatingControlsVisible.toggle()
                    },
                    onDismiss: { activeSheet = nil }
                )
            }
        }
        .fullScreenCover(isPresented: $isTerminalModePresented) {
            TerminalModeView(
                controller: controller,
                onOpenApps: {
                    isTerminalModePresented = false
                    activeSheet = .apps
                },
                onShowRawScreen: {
                    isTerminalModePresented = false
                    if let win = controller.terminalWindow, let rect = controller.framebufferRect(for: win) {
                        issueZoomCommand(.frameRect(rect))
                    }
                },
                onClose: {
                    isTerminalModePresented = false
                }
            )
        }
        .onAppear {
            if isDemoPreview {
                controller.loadDemoPreviewFrame()
                if initialDemoSheet == "apps" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { activeSheet = .apps }
                } else if initialDemoSheet == "controls" {
                    controller.loadDemoControlsPreview()
                } else if initialDemoSheet == "terminal" {
                    controller.loadDemoTerminalMode()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { isTerminalModePresented = true }
                } else if initialDemoSheet == "antigravity" {
                    controller.loadDemoAntigravityReader()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { activeSheet = .reader }
                } else if initialDemoSheet == "reader" {
                    controller.readCurrentContext()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { activeSheet = .reader }
                }
            } else {
                controller.connect(host: host, password: password)
            }
        }
        .onDisappear {
            controller.disconnect()
        }
    }

    // MARK: - iPhone Focus Overlay (Minimal Top Pill + Thumb-Zone Bottom Focus Dock)

    private var compactPhoneOverlay: some View {
        VStack(spacing: 8) {
            // Minimal top status pill
            HStack(spacing: 8) {
                Button {
                    controller.disconnect()
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .frame(width: 28, height: 28)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .accessibilityLabel("Disconnect")

                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(controller.focusedWindow?.appName ?? host.name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        if let win = controller.focusedWindow, !win.title.isEmpty {
                            Text(win.title)
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                if controller.isCompanionAvailable {
                    HStack(spacing: 4) {
                        Image(systemName: controller.isCompanionAccessibilityTrusted ? "bolt.fill" : "bolt")
                            .font(.system(size: 9, weight: .bold))
                        Text(controller.isCompanionAccessibilityTrusted ? "Focus" : "AX Off")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        (controller.isCompanionAccessibilityTrusted ? Color.green : Color.orange).opacity(0.24),
                        in: Capsule()
                    )
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(red: 0.07, green: 0.08, blue: 0.11).opacity(0.82), in: Capsule())
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
            .shadow(color: .black.opacity(0.35), radius: 10, y: 3)
            .padding(.horizontal, 12)
            .padding(.top, 6)

            if controller.isTapToReadArmed {
                HStack(spacing: 8) {
                    Image(systemName: "viewfinder")
                        .font(.subheadline.weight(.semibold))
                    Text("Tap any window to read fitted text")
                        .font(.caption.weight(.semibold))
                    Button("Cancel") {
                        controller.isTapToReadArmed = false
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.2), in: Capsule())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.cyan.opacity(0.88), in: Capsule())
                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            }

            Spacer()

            // Thumb-zone Hybrid Window Controls Rail + Focus Dock (hidden while raw iOS keyboard is open)
            if !controller.isKeyboardVisible {
                VStack(spacing: 6) {
                    activeWindowControlRail
                    phoneFocusDock
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
    }

    private var activeWindowControlRail: some View {
        let controls = controller.railWindowControls
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(controls) { control in
                    Button {
                        controller.performControlAction(control)
                    } label: {
                        HStack(spacing: 4) {
                            if let icon = railIcon(for: control) {
                                Image(systemName: icon)
                                    .font(.system(size: 11, weight: .bold))
                            }
                            Text(railLabel(for: control))
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(railForeground(for: control))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(railBackground(for: control), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(railBorder(for: control), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Quick sheet opener for all controls & search
                Button {
                    activeSheet = .controls
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .semibold))
                        Text("All")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("All window controls")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .background(Color(red: 0.07, green: 0.08, blue: 0.11).opacity(0.84), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .environment(\.colorScheme, .dark)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    controller.hasBlockingDialogInFront ? Color.accentColor.opacity(0.55) : .white.opacity(0.16),
                    lineWidth: controller.hasBlockingDialogInFront ? 1.1 : 0.75
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }

    private func railLabel(for control: WindowControlInfo) -> String {
        if control.category == .toggle, let on = control.boolValue {
            return "\(control.compactLabel): \(on ? "ON" : "OFF")"
        }
        return control.compactLabel
    }

    private func railIcon(for control: WindowControlInfo) -> String? {
        switch control.id {
        case "chrome:close", "synthetic:close": return "xmark"
        case "chrome:minimize", "synthetic:minimize": return "minus"
        case "chrome:zoom": return "arrow.up.left.and.arrow.down.right"
        default:
            if control.category == .toggle {
                return (control.boolValue == true) ? "checkmark.circle.fill" : "circle"
            }
            return nil
        }
    }

    private func railBackground(for control: WindowControlInfo) -> Color {
        if control.isDestructive || control.id == "chrome:close" || control.id == "synthetic:close" {
            return Color.red.opacity(0.24)
        }
        if control.id == "chrome:minimize" || control.id == "synthetic:minimize" {
            return Color.orange.opacity(0.20)
        }
        if control.id == "chrome:zoom" {
            return Color.green.opacity(0.20)
        }
        if control.isPrimary {
            return Color.accentColor.opacity(0.90)
        }
        if control.category == .toggle, control.boolValue == true {
            return Color.green.opacity(0.24)
        }
        return .white.opacity(0.13)
    }

    private func railForeground(for control: WindowControlInfo) -> Color {
        if control.isDestructive || control.id == "chrome:close" || control.id == "synthetic:close" {
            return Color(red: 1.0, green: 0.72, blue: 0.72)
        }
        if control.id == "chrome:minimize" || control.id == "synthetic:minimize" {
            return Color(red: 1.0, green: 0.84, blue: 0.56)
        }
        if control.id == "chrome:zoom" {
            return Color(red: 0.65, green: 0.96, blue: 0.76)
        }
        return .white
    }

    private func railBorder(for control: WindowControlInfo) -> Color {
        if control.isDestructive || control.id == "chrome:close" || control.id == "synthetic:close" {
            return Color.red.opacity(0.45)
        }
        if control.isPrimary {
            return .white.opacity(0.45)
        }
        return .white.opacity(0.16)
    }

    private var phoneFocusDock: some View {
        HStack(spacing: 6) {
            // 1. iOS-style Mission Control / Apps
            dockButton(title: "Apps", systemImage: "rectangle.3.group", active: activeSheet == .apps) {
                controller.isTapToReadArmed = false
                activeSheet = .apps
            }

            // 2. Context-aware primary action: Live Terminal Mode when Terminal is active, else Fitted Reader
            if let win = controller.focusedWindow, win.isTerminalApp {
                dockButton(title: "Terminal", systemImage: "terminal.fill", active: isTerminalModePresented, tint: .green) {
                    controller.isTapToReadArmed = false
                    controller.openTerminalMode(for: win) { rect in
                        issueZoomCommand(.frameRect(rect))
                    }
                    isTerminalModePresented = true
                }
            } else {
                dockButton(title: "Read", systemImage: "doc.plaintext", active: activeSheet == .reader) {
                    controller.isTapToReadArmed = false
                    controller.readCurrentContext()
                    activeSheet = .reader
                }
            }

            // 3. Tap-a-Window Lens: tap anywhere on desktop to fit that window's text to iPhone
            dockButton(
                title: "Tap Text",
                systemImage: "viewfinder",
                active: controller.isTapToReadArmed,
                tint: .cyan
            ) {
                controller.isTapToReadArmed.toggle()
                if controller.isTapToReadArmed {
                    // Zoom out to Fit if currently zoomed in tightly so user can see and pick any window effortlessly
                    issueZoomCommand(.applyMode(.fit))
                }
            }

            // 4. Hybrid Floating Controls Toggle (toggles enlarged pills directly on the front Mac window)
            dockButton(
                title: controller.isFloatingControlsVisible ? "Pills: ON" : "Controls",
                systemImage: controller.isFloatingControlsVisible ? "slider.horizontal.below.square.filled.and.square" : "slider.horizontal.3",
                active: controller.isFloatingControlsVisible,
                tint: .accentColor
            ) {
                controller.isTapToReadArmed = false
                controller.isFloatingControlsVisible.toggle()
                if controller.isFloatingControlsVisible {
                    Task { await controller.refreshActiveWindowControls() }
                }
            }

            // 5. Type / Desktop / Zoom / Mode Tools
            Menu {
                Button {
                    controller.isTapToReadArmed = false
                    controller.isKeyboardVisible.toggle()
                } label: {
                    Label(controller.isKeyboardVisible ? "Hide Keyboard" : "Keyboard (Type)", systemImage: "keyboard")
                }
                Button {
                    controller.isTapToReadArmed = false
                    activeSheet = .composer
                } label: {
                    Label("Draft & Send Text…", systemImage: "text.bubble")
                }
                Button {
                    controller.isTapToReadArmed = false
                    activeSheet = .controls
                } label: {
                    Label("All Window Controls…", systemImage: "slider.horizontal.3")
                }
                Divider()
                if controller.hasSavedSessionPassword {
                    Button {
                        dismissedLockOverlay = false
                        controller.unlockWithSavedPassword()
                    } label: {
                        Label("Unlock Mac (Saved Password)", systemImage: "lock.open")
                    }
                    Divider()
                }
                if let win = controller.focusedWindow, let rect = controller.framebufferRect(for: win) {
                    Button {
                        issueZoomCommand(.frameRect(rect))
                    } label: {
                        Label("Frame \(win.appName)", systemImage: "macwindow")
                    }
                }
                Button {
                    issueZoomCommand(.applyMode(.fit))
                } label: {
                    Label("Fit Whole Desktop", systemImage: "viewfinder")
                }
                Divider()
                Button {
                    controller.interactionMode = controller.interactionMode == .pan ? .mouseDrag : .pan
                } label: {
                    Label(
                        controller.interactionMode == .pan ? "Switch to Mouse Drag" : "Switch to Pan",
                        systemImage: controller.interactionMode == .pan ? "cursorarrow.motionlines" : "hand.draw"
                    )
                }
                Divider()
                ForEach(DisplayScaleMode.allCases, id: \.self) { mode in
                    Button {
                        controller.displayScaleMode = mode
                        issueZoomCommand(.applyMode(mode))
                    } label: {
                        Label(mode.title, systemImage: controller.displayScaleMode == mode ? "checkmark" : mode.systemImage)
                    }
                }
                Divider()
                Button {
                    controller.requestRefresh()
                } label: {
                    Label("Refresh Screen", systemImage: "arrow.clockwise")
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 18, weight: .semibold))
                    Text("More")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(red: 0.07, green: 0.08, blue: 0.11).opacity(0.84), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, .dark)
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.20), lineWidth: 0.85))
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
        // Quick horizontal swipe on the dock flips straight to the previous Mac window!
        .gesture(
            DragGesture(minimumDistance: 36, coordinateSpace: .local)
                .onEnded { value in
                    if abs(value.translation.width) > abs(value.translation.height) * 1.4 {
                        controller.switchToPreviousWindow { rect in
                            issueZoomCommand(.frameRect(rect))
                        }
                    }
                }
        )
    }

    private func dockButton(
        title: String,
        systemImage: String,
        active: Bool = false,
        tint: Color = .accentColor,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                active ? tint.opacity(0.85) : Color.white.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - iPad Top HUD (Preserved + Upgraded with Focus Tools)

    private var regularPadOverlay: some View {
        VStack {
            if isHUDCollapsed {
                HStack {
                    Spacer()
                    Button {
                        isHUDCollapsed = false
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(statusColor).frame(width: 7, height: 7)
                            Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Button {
                        controller.disconnect()
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 32, height: 32)
                            .background(.white.opacity(0.12), in: Circle())
                    }

                    HStack(spacing: 6) {
                        Circle().fill(statusColor).frame(width: 8, height: 8)
                        Text(host.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if case .connected(_, let w, let h) = controller.connectionState {
                            Text("\(w)×\(h)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.65))
                                .fixedSize()
                        }
                    }
                    .padding(.horizontal, 4)

                    Divider().frame(height: 18).overlay(.white.opacity(0.2))

                    Button {
                        activeSheet = .apps
                    } label: {
                        Label("Apps", systemImage: "rectangle.3.group")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(.white.opacity(0.12), in: Capsule())
                    }

                    Button {
                        controller.readCurrentContext()
                        activeSheet = .reader
                    } label: {
                        Label("Read", systemImage: "doc.plaintext")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(.white.opacity(0.12), in: Capsule())
                    }

                    Button {
                        controller.isKeyboardVisible.toggle()
                    } label: {
                        Image(systemName: controller.isKeyboardVisible ? "keyboard.fill" : "keyboard")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 34, height: 32)
                            .background(controller.isKeyboardVisible ? Color.accentColor : Color.white.opacity(0.12), in: Capsule())
                    }

                    Button {
                        controller.interactionMode = controller.interactionMode == .pan ? .mouseDrag : .pan
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: controller.interactionMode.systemImage).font(.caption.weight(.semibold))
                            Text(controller.interactionMode.label).font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(controller.interactionMode == .mouseDrag ? Color.orange.opacity(0.85) : Color.white.opacity(0.12), in: Capsule())
                    }

                    Menu {
                        ForEach(DisplayScaleMode.allCases, id: \.self) { mode in
                            Button {
                                controller.displayScaleMode = mode
                                issueZoomCommand(.applyMode(mode))
                            } label: {
                                Label(mode.title, systemImage: controller.displayScaleMode == mode ? "checkmark" : mode.systemImage)
                            }
                        }
                        Divider()
                        Button { issueZoomCommand(.zoomIn) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                        Button { issueZoomCommand(.zoomOut) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "textformat.size").font(.caption.weight(.semibold))
                            Text("\(controller.currentZoomPercent)%").font(.caption.monospacedDigit().weight(.semibold))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(.white.opacity(0.12), in: Capsule())
                    }

                    Button {
                        isHUDCollapsed = true
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.caption.weight(.semibold))
                            .frame(width: 28, height: 32)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
            }
            Spacer()
        }
        .padding(.top, 8)
        .padding(.horizontal, 12)
    }

    // MARK: - Minimal Lock Screen Card (Auto-Unlock + Simple Name & Password)

    private var lockScreenOverlay: some View {
        ZStack {
            Color(red: 0.05, green: 0.06, blue: 0.08)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                Text(host.name)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)

                if controller.isAutoUnlocking {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(.white)
                        Text("Unlocking…")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .padding(.vertical, 8)
                } else {
                    if let err = controller.autoUnlockError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                    }

                    SecureField("Password", text: $manualUnlockPassword)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .focused($isUnlockFieldFocused)
                        .onSubmit {
                            let pw = manualUnlockPassword
                            manualUnlockPassword = ""
                            controller.submitLockScreenPassword(pw)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.white)

                    Button {
                        let pw = manualUnlockPassword
                        manualUnlockPassword = ""
                        controller.submitLockScreenPassword(pw)
                    } label: {
                        Text("Unlock")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(manualUnlockPassword.isEmpty)

                    if controller.hasSavedSessionPassword {
                        Button("Use Saved Password") {
                            controller.unlockWithSavedPassword()
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                    }

                    Button("Show Mac Screen") {
                        dismissedLockOverlay = true
                    }
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: 300)
            .padding(24)
            .onAppear {
                if !controller.isAutoUnlocking {
                    isUnlockFieldFocused = true
                }
            }
            .onChange(of: controller.isAutoUnlocking) { _, unlocking in
                if !unlocking && controller.isRemoteScreenLocked {
                    isUnlockFieldFocused = true
                }
            }
        }
    }

    // MARK: - Connecting / Error Overlay

    @ViewBuilder
    private var statusOverlay: some View {
        switch controller.connectionState {
        case .connecting, .authenticating:
            VStack(spacing: 14) {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.15)
                Text(controller.connectionState == .authenticating ? "Signing in to \(host.name)…" : "Connecting to \(host.displayAddress)…")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                Text("Using macOS Screen Sharing over Tailscale")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.65))
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.15)))

        case .failed(let message):
            VStack(spacing: 14) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 32))
                    .foregroundStyle(.orange)
                Text("Could Not Connect")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Check that Tailscale is connected on both devices and Screen Sharing is enabled on your Mac.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.center)

                HStack(spacing: 12) {
                    Button("Close") {
                        controller.disconnect()
                        onClose()
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)

                    Button("Retry") {
                        controller.reconnect()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: 340)
            .padding(24)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.16)))

        case .connected, .disconnected:
            EmptyView()
        }
    }

    private func issueZoomCommand(_ command: ZoomCommand) {
        zoomCommand = command
        zoomCommandToken += 1
    }

    private var statusColor: Color {
        switch controller.connectionState {
        case .connected: return .green
        case .connecting, .authenticating: return .yellow
        case .failed: return .red
        case .disconnected: return .gray
        }
    }
}
