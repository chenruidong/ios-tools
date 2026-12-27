import SwiftUI

private enum FocusSheet: Identifiable {
    case apps
    case reader
    case composer
    case controls
    case more

    var id: Int {
        switch self {
        case .apps: return 1
        case .reader: return 2
        case .composer: return 3
        case .controls: return 4
        case .more: return 5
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
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = RemoteSessionController()
    @State private var zoomCommand: ZoomCommand?
    @State private var zoomCommandToken = 0
    @State private var isHUDCollapsed = false
    @State private var isPadControlRailVisible = true
    @State private var activeSheet: FocusSheet?
    @State private var isInspectorExpandedToSheet = false
    @State private var isTerminalModePresented = false
    @State private var dismissedLockOverlay = false
    @State private var hasInitiatedSession = false
    @State private var isClosingSession = false
    @State private var outsideCloseTapPoint: CGPoint?
    @State private var outsideCloseHideTask: Task<Void, Never>?
    @State private var manualUnlockPassword = ""
    @State private var softwareKeyboardOverlap: CGFloat = 0
    @FocusState private var isUnlockFieldFocused: Bool

    private var isCompactPhone: Bool { sizeClass == .compact }

    private var isSoftwareKeyboardCoveringBottom: Bool {
        controller.isKeyboardVisible && softwareKeyboardOverlap > 80
    }

    private var currentBottomChromeInset: CGFloat {
        if isSoftwareKeyboardCoveringBottom { return 0 }
        if isCompactPhone { return 132 }
        if isHUDCollapsed { return 0 }
        return isPadControlRailVisible ? 106 : 62
    }

    private func canUseSideInspector(for size: CGSize) -> Bool {
        !isCompactPhone && size.width >= 1000 && size.width > size.height
    }

    private func isSideInspectorActive(for size: CGSize) -> Bool {
        canUseSideInspector(for: size) && !isInspectorExpandedToSheet && activeSheet != nil
    }

    private func sideInspectorWidth(for size: CGSize) -> CGFloat {
        min(420, max(360, (size.width * 0.31).rounded()))
    }

    private func toggleOrOpenSheet(_ target: FocusSheet, inSideInspector: Bool) {
        controller.isTapToReadArmed = false
        clearOutsideCloseButton()
        if inSideInspector && activeSheet == target && !isInspectorExpandedToSheet {
            activeSheet = nil
        } else {
            activeSheet = target
        }
    }

    private func showOutsideCloseButton(at point: CGPoint) {
        outsideCloseHideTask?.cancel()
        let feedback = UIImpactFeedbackGenerator(style: .light)
        feedback.impactOccurred()
        outsideCloseTapPoint = point
        outsideCloseHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled {
                outsideCloseTapPoint = nil
            }
        }
    }

    private func clearOutsideCloseButton() {
        outsideCloseHideTask?.cancel()
        outsideCloseHideTask = nil
        if outsideCloseTapPoint != nil {
            outsideCloseTapPoint = nil
        }
    }

    private func disconnectAndClose(lockMac: Bool = true, fromMenu: Bool = false) {
        isClosingSession = true
        clearOutsideCloseButton()
        activeSheet = nil
        isInspectorExpandedToSheet = false
        isTerminalModePresented = false

        let performClose = {
            dismiss()
            onClose()
        }

        let finishDismiss = {
            if fromMenu {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    performClose()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    isClosingSession = false
                }
            } else {
                performClose()
            }
        }

        if lockMac && controller.isRFBConnected && !isDemoPreview && !controller.isRemoteScreenLocked {
            Task { @MainActor in
                await controller.lockMacAndDisconnect()
                finishDismiss()
            }
        } else {
            controller.disconnect()
            finishDismiss()
        }
    }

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
        GeometryReader { geo in
            let canDockSide = canUseSideInspector(for: geo.size)
            let sideActive = isSideInspectorActive(for: geo.size)
            let inspectorW = sideActive ? sideInspectorWidth(for: geo.size) : 0
            let desktopW = max(320, geo.size.width - inspectorW)
            let modalSheetBinding = Binding<FocusSheet?>(
                get: { sideActive ? nil : activeSheet },
                set: { newValue in
                    if newValue == nil {
                        activeSheet = nil
                        isInspectorExpandedToSheet = false
                    }
                }
            )

            HStack(spacing: 0) {
                desktopWorkspace(
                    availableSize: CGSize(width: desktopW, height: geo.size.height),
                    canDockSideInspector: canDockSide
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if sideActive, let panelSheet = activeSheet {
                    Rectangle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 1)
                        .ignoresSafeArea()

                    focusSheetContent(
                        for: panelSheet,
                        isSidePanel: true,
                        canToggleDockMode: canDockSide
                    )
                    .frame(width: inspectorW)
                    .frame(maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
                }
            }
            .background(Color(red: 0.04, green: 0.05, blue: 0.07).ignoresSafeArea())
            .sheet(item: modalSheetBinding) { sheet in
                modalSheetView(for: sheet, canToggleDockMode: canDockSide)
            }
        }
        .ignoresSafeArea(.keyboard)
        .transaction { $0.animation = nil }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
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
                } else if initialDemoSheet == "more" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { activeSheet = .more }
                } else if initialDemoSheet == "outsideClose" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                        issueZoomCommand(.applyMode(.fit))
                        showOutsideCloseButton(at: CGPoint(x: 195, y: 120))
                    }
                }
            } else {
                controller.connect(host: host, password: password)
            }
        }
        .onChange(of: controller.connectionState) { _, newState in
            switch newState {
            case .connecting, .authenticating, .connected:
                hasInitiatedSession = true
            case .disconnected, .failed:
                break
            }
        }
        .onDisappear {
            outsideCloseHideTask?.cancel()
            if !controller.isClosingAndLocking {
                controller.disconnect()
            }
        }
    }

    private func detents(for sheet: FocusSheet) -> Set<PresentationDetent> {
        switch sheet {
        case .apps, .controls, .more:
            return [.medium, .large]
        case .reader:
            return [.large]
        case .composer:
            return [.medium]
        }
    }

    @ViewBuilder
    private func modalSheetView(for sheet: FocusSheet, canToggleDockMode: Bool) -> some View {
        let content = focusSheetContent(
            for: sheet,
            isSidePanel: false,
            canToggleDockMode: canToggleDockMode
        )

        if isCompactPhone {
            content
                .presentationDetents(detents(for: sheet))
                .presentationDragIndicator(.visible)
        } else if #available(iOS 18.0, *) {
            switch sheet {
            case .composer, .more:
                content
                    .presentationSizing(.form)
                    .presentationDragIndicator(.visible)
            case .apps, .reader, .controls:
                content
                    .presentationSizing(.page)
                    .presentationDragIndicator(.visible)
            }
        } else {
            content
                .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder
    private func desktopWorkspace(
        availableSize: CGSize,
        canDockSideInspector: Bool
    ) -> some View {
        let availableWidth = availableSize.width
        ZStack {
            Color(red: 0.04, green: 0.05, blue: 0.07)
                .ignoresSafeArea()

            RemoteDesktopCanvasView(
                image: controller.frameImage,
                frameSize: controller.frameSize,
                frameVersion: controller.frameVersion,
                interactionMode: controller.interactionMode,
                displayScaleMode: controller.displayScaleMode,
                remoteBackingScale: controller.remoteBackingScale,
                scrollSpeedMultiplier: CGFloat(controller.scrollSpeedPreset.rawValue),
                isTapToReadArmed: controller.isTapToReadArmed,
                bottomChromeInset: currentBottomChromeInset,
                isKeyboardVisible: $controller.isKeyboardVisible,
                zoomCommand: zoomCommand,
                zoomCommandToken: zoomCommandToken,
                onTap: { pt, count in
                    clearOutsideCloseButton()
                    controller.tap(at: pt, count: count)
                },
                onTapOutsideScreen: { viewPoint in
                    showOutsideCloseButton(at: viewPoint)
                },
                onTapToRead: { pt in
                    clearOutsideCloseButton()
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
                    let cur = controller.lastVisibleRemoteRect
                    if abs(cur.origin.x - rect.origin.x) > 1 || abs(cur.origin.y - rect.origin.y) > 1
                        || abs(cur.width - rect.width) > 1 || abs(cur.height - rect.height) > 1 {
                        controller.lastVisibleRemoteRect = rect
                    }
                },
                onRemoteContentFrameChanged: { frame in
                    let cur = controller.remoteContentFrame
                    if abs(cur.origin.x - frame.origin.x) > 0.5 || abs(cur.origin.y - frame.origin.y) > 0.5
                        || abs(cur.width - frame.width) > 0.5 || abs(cur.height - frame.height) > 0.5 {
                        controller.remoteContentFrame = frame
                    }
                },
                onKeyboardOverlapChanged: { overlap in
                    if abs(softwareKeyboardOverlap - overlap) > 0.5 {
                        softwareKeyboardOverlap = overlap
                    }
                }
            )
            .ignoresSafeArea()

            // Floating Close Connection button revealed by tapping black space outside the Mac screen
            if let tapPt = outsideCloseTapPoint, !isClosingSession {
                let btnSize = CGSize(width: 158, height: 44)
                let center = OutsideCloseOverlayMath.clampedCenter(
                    tapPoint: tapPt,
                    viewportSize: availableSize,
                    buttonSize: btnSize,
                    topSafeMargin: 54,
                    bottomChromeInset: currentBottomChromeInset
                )
                Button {
                    disconnectAndClose(lockMac: true, fromMenu: false)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                        Text("Close & Lock")
                            .font(.subheadline.weight(.semibold))
                        Image(systemName: "lock.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(height: btnSize.height)
                    .background(Color.red.opacity(0.90), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.32), lineWidth: 1))
                    .shadow(color: .black.opacity(0.55), radius: 14, y: 4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close connection and lock Mac")
                .position(x: center.x, y: center.y)
            }

            // On-demand floating touch-sized control pills directly over the front Mac window
            if controller.isFloatingControlsVisible && !isSoftwareKeyboardCoveringBottom && !controller.isRemoteScreenLocked {
                FloatingControlsOverlayView(
                    controller: controller,
                    topInset: controller.isTapToReadArmed ? 58 : 20,
                    bottomInset: currentBottomChromeInset > 0 ? currentBottomChromeInset + 12 : 24,
                    maxControls: isCompactPhone ? 7 : 10,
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
                regularPadOverlay(
                    availableWidth: availableWidth,
                    canDockSideInspector: canDockSideInspector
                )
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
                        .padding(.bottom, currentBottomChromeInset > 0 ? currentBottomChromeInset + 10 : 24)
                }
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func focusSheetContent(
        for sheet: FocusSheet,
        isSidePanel: Bool,
        canToggleDockMode: Bool
    ) -> some View {
        let toggleDockAction: (() -> Void)? = canToggleDockMode ? {
            isInspectorExpandedToSheet.toggle()
        } : nil

        switch sheet {
        case .apps:
            AppSwitcherSheet(
                controller: controller,
                isSidePanel: isSidePanel,
                isWideModal: !isCompactPhone && !isSidePanel,
                canToggleDockMode: canToggleDockMode,
                onToggleDockMode: toggleDockAction,
                onSelectWindow: { window, action in
                    switch action {
                    case .openTerminal:
                        activeSheet = nil
                        isInspectorExpandedToSheet = false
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
                        if !isSidePanel {
                            activeSheet = nil
                            isInspectorExpandedToSheet = false
                        }
                        controller.focusWindow(window) { rect in
                            issueZoomCommand(.frameRect(rect))
                        }
                    }
                },
                onCloseWindow: { window in
                    controller.closeWindowFromSwitcher(window)
                },
                onDismiss: {
                    activeSheet = nil
                    isInspectorExpandedToSheet = false
                }
            )

        case .reader:
            WindowReaderSheet(
                controller: controller,
                isSidePanel: isSidePanel,
                isWideModal: !isCompactPhone && !isSidePanel,
                canToggleDockMode: canToggleDockMode,
                onToggleDockMode: toggleDockAction,
                onOpenComposer: {
                    activeSheet = .composer
                },
                onJumpToLive: {
                    if !isSidePanel {
                        activeSheet = nil
                        isInspectorExpandedToSheet = false
                    }
                    if let win = controller.focusedWindow, let rect = controller.framebufferRect(for: win) {
                        issueZoomCommand(.frameRect(rect))
                    }
                },
                onDismiss: {
                    activeSheet = nil
                    isInspectorExpandedToSheet = false
                }
            )

        case .composer:
            DraftComposerSheet(
                controller: controller,
                isSidePanel: isSidePanel,
                canToggleDockMode: canToggleDockMode,
                onToggleDockMode: toggleDockAction,
                onSwitchToDirectKeyboard: {
                    activeSheet = nil
                    isInspectorExpandedToSheet = false
                    controller.isKeyboardVisible = true
                },
                onDismiss: {
                    activeSheet = nil
                    isInspectorExpandedToSheet = false
                }
            )

        case .controls:
            WindowControlsSheet(
                controller: controller,
                isSidePanel: isSidePanel,
                canToggleDockMode: canToggleDockMode,
                onToggleDockMode: toggleDockAction,
                onToggleFloatingPills: {
                    controller.isFloatingControlsVisible.toggle()
                    if controller.isFloatingControlsVisible {
                        Task { await controller.refreshActiveWindowControls() }
                    }
                },
                onDismiss: {
                    activeSheet = nil
                    isInspectorExpandedToSheet = false
                }
            )

        case .more:
            MoreActionsSheet(
                controller: controller,
                hostName: host.name,
                isCompactPhone: isCompactPhone,
                isSidePanel: isSidePanel,
                canToggleDockMode: canToggleDockMode,
                isPadControlRailVisible: isPadControlRailVisible,
                onToggleDockMode: toggleDockAction,
                onTogglePadControlRail: {
                    isPadControlRailVisible.toggle()
                },
                onOpenKeyboard: {
                    activeSheet = nil
                    isInspectorExpandedToSheet = false
                    controller.isTapToReadArmed = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        controller.isKeyboardVisible.toggle()
                    }
                },
                onOpenComposer: {
                    activeSheet = .composer
                },
                onOpenControls: {
                    activeSheet = .controls
                },
                onOpenReader: {
                    controller.isTapToReadArmed = false
                    controller.readCurrentContext()
                    activeSheet = .reader
                },
                onPreviousWindow: {
                    if !isSidePanel {
                        activeSheet = nil
                        isInspectorExpandedToSheet = false
                    }
                    controller.switchToPreviousWindow { rect in
                        issueZoomCommand(.frameRect(rect))
                    }
                },
                onIssueZoomCommand: { cmd in
                    issueZoomCommand(cmd)
                },
                onUnlockSavedPassword: {
                    if !isSidePanel {
                        activeSheet = nil
                        isInspectorExpandedToSheet = false
                    }
                    dismissedLockOverlay = false
                    controller.unlockWithSavedPassword()
                },
                onLockMacNow: {
                    if !isSidePanel {
                        activeSheet = nil
                        isInspectorExpandedToSheet = false
                    }
                    Task { @MainActor in
                        _ = await controller.lockMacScreen()
                        controller.showToast("Locked \(host.name)")
                    }
                },
                onCloseAndLock: {
                    disconnectAndClose(lockMac: true, fromMenu: true)
                },
                onDisconnectOnly: {
                    disconnectAndClose(lockMac: false, fromMenu: true)
                },
                onDismiss: {
                    activeSheet = nil
                    isInspectorExpandedToSheet = false
                }
            )
        }
    }

    // MARK: - Shared Tap-to-Read Armed Banner

    private var tapToReadBanner: some View {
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
        .padding(.top, 10)
    }

    // MARK: - iPhone Focus Overlay (Clean Unobstructed Top + Thumb-Zone Bottom Control Rail & Dock)

    private var compactPhoneOverlay: some View {
        VStack(spacing: 8) {
            if controller.isTapToReadArmed {
                tapToReadBanner
            }

            Spacer()

            // Thumb-zone Hybrid Window Controls Rail + Focus Dock (hidden only when software keyboard covers bottom)
            if !isSoftwareKeyboardCoveringBottom {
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
                // Quick 1-tap Touch Mode pill (Scroll Apps / Pan / Drag)
                Button {
                    controller.interactionMode = controller.interactionMode.nextMode
                    controller.showToast(controller.interactionMode.toastSummary)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: controller.interactionMode.systemImage)
                            .font(.system(size: 11, weight: .bold))
                        Text(controller.interactionMode.label)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(touchModePillForeground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(touchModePillBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(touchModePillBorder, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Touch mode: \(controller.interactionMode.menuTitle)")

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

            // 5. Scrollable More Tools & Close/Lock Sheet
            dockButton(title: "More", systemImage: "ellipsis.circle", active: activeSheet == .more) {
                controller.isTapToReadArmed = false
                clearOutsideCloseButton()
                activeSheet = .more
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
        .simultaneousGesture(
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

    // MARK: - iPad Large-Screen Overlay (Unobstructed Top + Centered Bottom Control Rail & Command Dock)

    private func regularPadOverlay(
        availableWidth: CGFloat,
        canDockSideInspector: Bool
    ) -> some View {
        VStack(spacing: 0) {
            if controller.isTapToReadArmed {
                tapToReadBanner
            }

            Spacer()

            if !isSoftwareKeyboardCoveringBottom {
                if isHUDCollapsed {
                    HStack {
                        Spacer()
                        Button {
                            isHUDCollapsed = false
                        } label: {
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(statusColor)
                                    .frame(width: 8, height: 8)
                                Text(host.name)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .frame(maxWidth: 140)
                                if controller.hasBlockingDialogInFront {
                                    Image(systemName: "exclamationmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(Color.accentColor)
                                }
                                Image(systemName: "chevron.up")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white.opacity(0.75))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 9)
                            .background(Color(red: 0.07, green: 0.08, blue: 0.11).opacity(0.86), in: Capsule())
                            .background(.ultraThinMaterial, in: Capsule())
                            .environment(\.colorScheme, .dark)
                            .overlay(
                                Capsule().strokeBorder(
                                    controller.hasBlockingDialogInFront ? Color.accentColor.opacity(0.6) : .white.opacity(0.20),
                                    lineWidth: controller.hasBlockingDialogInFront ? 1.1 : 0.75
                                )
                            )
                            .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Expand MacViewer controls")
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                } else {
                    VStack(spacing: 7) {
                        if isPadControlRailVisible {
                            padActiveWindowControlRail(
                                availableWidth: availableWidth,
                                canDockSideInspector: canDockSideInspector
                            )
                        }

                        padCommandDock(
                            availableWidth: availableWidth,
                            canDockSideInspector: canDockSideInspector
                        )
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
                }
            }
        }
    }

    private func padActiveWindowControlRail(
        availableWidth: CGFloat,
        canDockSideInspector: Bool
    ) -> some View {
        let maxRailWidth = min(max(320, availableWidth - 28), 980)
        let controls = controller.railWindowControls(maxDynamic: 8)
        let showPrevLabel = availableWidth >= 900

        let railItems = HStack(spacing: 6) {
            if let win = controller.focusedWindow {
                Button {
                    if let rect = controller.framebufferRect(for: win) {
                        issueZoomCommand(.frameRect(rect))
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let bundleID = win.bundleID, let uiImg = controller.appIcons[bundleID] {
                            Image(uiImage: uiImg)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 15, height: 15)
                                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                        } else {
                            Image(systemName: win.isTerminalApp ? "terminal.fill" : "macwindow")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(win.isTerminalApp ? .green : .white.opacity(0.8))
                        }
                        Text(win.appName)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .frame(maxWidth: 130)
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Frame \(win.appName)")
            }

            Button {
                controller.switchToPreviousWindow { rect in
                    issueZoomCommand(.frameRect(rect))
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11, weight: .semibold))
                    if showPrevLabel {
                        Text("Prev")
                            .font(.system(size: 12, weight: .semibold))
                    }
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, showPrevLabel ? 9 : 8)
                .padding(.vertical, 6)
                .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Switch to previous Mac window")

            Divider()
                .frame(height: 16)
                .overlay(.white.opacity(0.18))
                .padding(.horizontal, 1)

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
                    .padding(.vertical, 6)
                    .background(railBackground(for: control), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(railBorder(for: control), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
            }

            Button {
                toggleOrOpenSheet(.controls, inSideInspector: canDockSideInspector)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .semibold))
                    Text("All")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    activeSheet == .controls ? Color.accentColor.opacity(0.85) : .white.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("All window controls")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)

        return ViewThatFits(in: .horizontal) {
            railItems
            ScrollView(.horizontal, showsIndicators: false) {
                railItems
            }
            .frame(maxWidth: maxRailWidth)
        }
        .background(Color(red: 0.07, green: 0.08, blue: 0.11).opacity(0.84), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .environment(\.colorScheme, .dark)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    controller.hasBlockingDialogInFront ? Color.accentColor.opacity(0.6) : .white.opacity(0.16),
                    lineWidth: controller.hasBlockingDialogInFront ? 1.15 : 0.75
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }

    private func padCommandDock(
        availableWidth: CGFloat,
        canDockSideInspector: Bool
    ) -> some View {
        let maxDockWidth = max(320, availableWidth - 28)
        let showHostInfo = availableWidth >= 1040
        let showDualReadAndTerminal = availableWidth >= 920
        let showSecondaryLabels = availableWidth >= 880
        let focusedIsTerminal = controller.focusedWindow?.isTerminalApp == true

        let maxScrollWidth = max(200, maxDockWidth - 96)
        let scrollableDockItems = HStack(spacing: 6) {
            // Host status badge
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                if showHostInfo {
                    Text(host.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: 130)
                    if case .connected(_, let w, let h) = controller.connectionState {
                        Text("\(w)×\(h)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.6))
                            .fixedSize()
                    }
                }
            }
            .padding(.horizontal, showHostInfo ? 6 : 4)

            Divider()
                .frame(height: 20)
                .overlay(.white.opacity(0.18))

            // 1. Apps / Mission Control
            padDockButton(
                title: "Apps",
                systemImage: "rectangle.3.group",
                active: activeSheet == .apps
            ) {
                toggleOrOpenSheet(.apps, inSideInspector: canDockSideInspector)
            }

            // 2. Context-aware Live Terminal + Fitted Reader
            if let win = controller.focusedWindow, focusedIsTerminal {
                padDockButton(
                    title: "Terminal",
                    systemImage: "terminal.fill",
                    active: isTerminalModePresented,
                    tint: .green,
                    emphasizedIdle: true
                ) {
                    controller.isTapToReadArmed = false
                    controller.openTerminalMode(for: win) { rect in
                        issueZoomCommand(.frameRect(rect))
                    }
                    isTerminalModePresented = true
                }
            }

            if !focusedIsTerminal || showDualReadAndTerminal {
                padDockButton(
                    title: "Read",
                    systemImage: "doc.plaintext",
                    active: activeSheet == .reader
                ) {
                    if canDockSideInspector && activeSheet == .reader && !isInspectorExpandedToSheet {
                        activeSheet = nil
                    } else {
                        controller.isTapToReadArmed = false
                        controller.readCurrentContext()
                        activeSheet = .reader
                    }
                }
            }

            // 3. Tap-a-Window Lens
            padDockButton(
                title: "Tap Text",
                systemImage: "viewfinder",
                active: controller.isTapToReadArmed,
                tint: .cyan
            ) {
                controller.isTapToReadArmed.toggle()
                if controller.isTapToReadArmed {
                    issueZoomCommand(.applyMode(.fit))
                }
            }

            // 4. On-Window Floating Controls Overlay Toggle
            padDockButton(
                title: controller.isFloatingControlsVisible ? "Pills: ON" : "Pills",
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

            Divider()
                .frame(height: 20)
                .overlay(.white.opacity(0.18))

            // 5. Direct / Hardware Keyboard
            padDockButton(
                title: nil,
                systemImage: controller.isKeyboardVisible ? "keyboard.fill" : "keyboard",
                active: controller.isKeyboardVisible,
                accessibilityLabel: controller.isKeyboardVisible ? "Hide Keyboard" : "Show Keyboard"
            ) {
                controller.isTapToReadArmed = false
                controller.isKeyboardVisible.toggle()
            }

            // 6. Draft & Send Text Composer (Dictation / IME / Quick Replies)
            padDockButton(
                title: showSecondaryLabels ? "Draft" : nil,
                systemImage: "text.bubble",
                active: activeSheet == .composer,
                accessibilityLabel: "Draft & Send Text"
            ) {
                toggleOrOpenSheet(.composer, inSideInspector: canDockSideInspector)
            }

            // 7. 1-Finger Touch Mode (Scroll Apps / Pan / Mouse Drag)
            padDockButton(
                title: showSecondaryLabels ? controller.interactionMode.label : nil,
                systemImage: controller.interactionMode.systemImage,
                active: controller.interactionMode != .pan,
                tint: controller.interactionMode == .mouseDrag ? .orange : .teal,
                accessibilityLabel: "Touch mode: \(controller.interactionMode.menuTitle)"
            ) {
                controller.interactionMode = controller.interactionMode.nextMode
                controller.showToast(controller.interactionMode.toastSummary)
            }

            // 8. Zoom & Framing Menu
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
                Divider()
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
            } label: {
                HStack(spacing: 4) {
                    if showSecondaryLabels {
                        Image(systemName: "textformat.size")
                            .font(.caption.weight(.semibold))
                    }
                    Text("\(controller.currentZoomPercent)%")
                        .font(.caption.monospacedDigit().weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(.white.opacity(0.11), in: Capsule())
            }
            .accessibilityLabel("Zoom options (\(controller.currentZoomPercent) percent)")
        }

        // Keep More (scrollable sheet with Close & Lock Mac) and Collapse pinned outside ViewThatFits
        let pinnedTrailingControls = HStack(spacing: 6) {
            // 9. More Tools & Close/Lock Sheet
            padDockButton(
                title: nil,
                systemImage: "ellipsis.circle",
                active: activeSheet == .more,
                accessibilityLabel: "More actions"
            ) {
                toggleOrOpenSheet(.more, inSideInspector: canDockSideInspector)
            }

            // 10. Collapse HUD for full unobstructed desktop
            Button {
                isHUDCollapsed = true
            } label: {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.78))
                    .frame(width: 30, height: 34)
                    .background(.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Collapse controls bar")
        }

        return HStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                scrollableDockItems
                ScrollView(.horizontal, showsIndicators: false) {
                    scrollableDockItems
                }
                .frame(maxWidth: maxScrollWidth)
            }

            pinnedTrailingControls
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(red: 0.07, green: 0.08, blue: 0.11).opacity(0.86), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, .dark)
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(.white.opacity(0.20), lineWidth: 0.85)
        )
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
        // Quick horizontal swipe on the dock flips straight to the previous Mac window!
        .simultaneousGesture(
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

    private func padDockButton(
        title: String?,
        systemImage: String,
        active: Bool = false,
        tint: Color = .accentColor,
        emphasizedIdle: Bool = false,
        accessibilityLabel: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                if let title {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(emphasizedIdle && !active ? tint : .white)
            .padding(.horizontal, title != nil ? 11 : 0)
            .frame(minWidth: title != nil ? nil : 34, minHeight: 34, maxHeight: 34)
            .background(
                active ? tint.opacity(0.88) : (emphasizedIdle ? tint.opacity(0.20) : Color.white.opacity(0.11)),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(emphasizedIdle && !active ? tint.opacity(0.45) : .clear, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel ?? title ?? systemImage)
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

                    HStack(spacing: 18) {
                        Button("Show Mac Screen") {
                            dismissedLockOverlay = true
                        }
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.5))

                        Button("Disconnect", role: .destructive) {
                            disconnectAndClose(fromMenu: false)
                        }
                        .font(.caption)
                        .foregroundStyle(.red.opacity(0.85))
                    }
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
                Button("Cancel") {
                    disconnectAndClose(fromMenu: false)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .padding(.top, 2)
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
                        disconnectAndClose(fromMenu: false)
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)

                    Button("Retry") {
                        isClosingSession = false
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

        case .disconnected:
            if hasInitiatedSession && !isDemoPreview && !isClosingSession {
                VStack(spacing: 14) {
                    Image(systemName: "wifi.slash")
                        .font(.system(size: 30))
                        .foregroundStyle(.white.opacity(0.8))
                    Text("Disconnected")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(host.name)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))

                    HStack(spacing: 12) {
                        Button("Close") {
                            disconnectAndClose(fromMenu: false)
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)

                        Button("Reconnect") {
                            isClosingSession = false
                            controller.reconnect()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: 300)
                .padding(24)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.16)))
            }

        case .connected:
            EmptyView()
        }
    }

    private var touchModePillForeground: Color {
        switch controller.interactionMode {
        case .scroll: return Color(red: 0.62, green: 0.94, blue: 0.98)
        case .pan: return .white
        case .mouseDrag: return Color(red: 1.0, green: 0.84, blue: 0.56)
        }
    }

    private var touchModePillBackground: Color {
        switch controller.interactionMode {
        case .scroll: return Color.teal.opacity(0.28)
        case .pan: return .white.opacity(0.13)
        case .mouseDrag: return Color.orange.opacity(0.26)
        }
    }

    private var touchModePillBorder: Color {
        switch controller.interactionMode {
        case .scroll: return Color.teal.opacity(0.55)
        case .pan: return .white.opacity(0.16)
        case .mouseDrag: return Color.orange.opacity(0.50)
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
