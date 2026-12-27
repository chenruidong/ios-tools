import SwiftUI
import UIKit

enum ZoomCommand: Equatable {
    case applyMode(DisplayScaleMode)
    case frameRect(CGRect)
    case zoomIn
    case zoomOut
}

struct RemoteDesktopCanvasView: UIViewRepresentable {
    let image: CGImage?
    let frameSize: CGSize
    let frameVersion: UInt64
    let interactionMode: TouchInteractionMode
    let displayScaleMode: DisplayScaleMode
    let remoteBackingScale: CGFloat
    let scrollSpeedMultiplier: CGFloat
    let isTapToReadArmed: Bool
    let bottomChromeInset: CGFloat
    @Binding var isKeyboardVisible: Bool
    let zoomCommand: ZoomCommand?
    let zoomCommandToken: Int

    let onTap: (CGPoint, Int) -> Void
    let onTapOutsideScreen: (CGPoint) -> Void
    let onTapToRead: (CGPoint) -> Void
    let onRightClick: (CGPoint) -> Void
    let onDragBegan: (CGPoint) -> Void
    let onDragMoved: (CGPoint) -> Void
    let onDragEnded: (CGPoint) -> Void
    let onScroll: (CGPoint, Int, Int) -> Void
    let onTextInput: (String, [UInt32]) -> Void
    let onKeyTap: (UInt32, [UInt32]) -> Void
    let onPasteClipboard: (String) -> Void
    let onOpenDraftComposer: () -> Void
    let onZoomPercentChanged: (Int) -> Void
    let onVisibleRemoteRectChanged: (CGRect) -> Void
    let onRemoteContentFrameChanged: (CGRect) -> Void
    let onKeyboardOverlapChanged: (CGFloat) -> Void

    func makeUIView(context: Context) -> RemoteDesktopContainerView {
        let view = RemoteDesktopContainerView()
        view.onTap = onTap
        view.onTapOutsideScreen = onTapOutsideScreen
        view.onTapToRead = onTapToRead
        view.onRightClick = onRightClick
        view.onDragBegan = onDragBegan
        view.onDragMoved = onDragMoved
        view.onDragEnded = onDragEnded
        view.onScroll = onScroll
        view.onTextInput = onTextInput
        view.onKeyTap = onKeyTap
        view.onPasteClipboard = onPasteClipboard
        view.onOpenDraftComposer = onOpenDraftComposer
        view.onZoomPercentChanged = onZoomPercentChanged
        view.onVisibleRemoteRectChanged = onVisibleRemoteRectChanged
        view.onRemoteContentFrameChanged = onRemoteContentFrameChanged
        view.onKeyboardOverlapChanged = onKeyboardOverlapChanged
        view.preferredScaleMode = displayScaleMode
        view.remoteBackingScale = remoteBackingScale
        view.scrollSpeedMultiplier = scrollSpeedMultiplier
        view.isTapToReadArmed = isTapToReadArmed
        view.bottomChromeInset = bottomChromeInset
        view.onKeyboardVisibilityChanged = { visible in
            DispatchQueue.main.async {
                context.coordinator.lastKeyboardVisible = visible
                if self.isKeyboardVisible != visible {
                    self.isKeyboardVisible = visible
                }
            }
        }
        return view
    }

    func updateUIView(_ uiView: RemoteDesktopContainerView, context: Context) {
        uiView.onTap = onTap
        uiView.onTapOutsideScreen = onTapOutsideScreen
        uiView.onTapToRead = onTapToRead
        uiView.onRightClick = onRightClick
        uiView.onDragBegan = onDragBegan
        uiView.onDragMoved = onDragMoved
        uiView.onDragEnded = onDragEnded
        uiView.onScroll = onScroll
        uiView.onTextInput = onTextInput
        uiView.onKeyTap = onKeyTap
        uiView.onPasteClipboard = onPasteClipboard
        uiView.onOpenDraftComposer = onOpenDraftComposer
        uiView.onZoomPercentChanged = onZoomPercentChanged
        uiView.onVisibleRemoteRectChanged = onVisibleRemoteRectChanged
        uiView.onRemoteContentFrameChanged = onRemoteContentFrameChanged
        uiView.onKeyboardOverlapChanged = onKeyboardOverlapChanged
        uiView.preferredScaleMode = displayScaleMode
        uiView.remoteBackingScale = remoteBackingScale
        uiView.scrollSpeedMultiplier = scrollSpeedMultiplier
        uiView.isTapToReadArmed = isTapToReadArmed
        let chromeInsetChanged = abs(uiView.bottomChromeInset - bottomChromeInset) > 0.5
        uiView.bottomChromeInset = bottomChromeInset
        if chromeInsetChanged {
            uiView.refreshChromeInsets()
        }

        uiView.updateFrame(image: image, size: frameSize, version: frameVersion)
        uiView.setInteractionMode(interactionMode)

        // Only trigger responder transitions when the desired keyboard state actually changed.
        // Never hammer becomeFirstResponder() synchronously inside updateUIView on every RFB frame.
        if context.coordinator.lastKeyboardVisible != isKeyboardVisible {
            context.coordinator.lastKeyboardVisible = isKeyboardVisible
            uiView.setKeyboardVisible(isKeyboardVisible)
        }

        if context.coordinator.lastZoomCommandToken != zoomCommandToken, let cmd = zoomCommand {
            context.coordinator.lastZoomCommandToken = zoomCommandToken
            switch cmd {
            case .applyMode(let mode):
                uiView.applyScaleMode(mode, animated: false, recenter: true)
            case .frameRect(let rect):
                uiView.frameRemoteRect(rect, animated: false)
            case .zoomIn:
                uiView.stepZoom(factor: 1.25, animated: false)
            case .zoomOut:
                uiView.stepZoom(factor: 0.80, animated: false)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var lastZoomCommandToken: Int = 0
        var lastKeyboardVisible: Bool = false
    }
}

// MARK: - Container UIView (Scroll/Zoom + Gestures + Keyboard)

final class RemoteDesktopContainerView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var onTap: ((CGPoint, Int) -> Void)?
    var onTapOutsideScreen: ((CGPoint) -> Void)?
    var onTapToRead: ((CGPoint) -> Void)?
    var onRightClick: ((CGPoint) -> Void)?
    var onDragBegan: ((CGPoint) -> Void)?
    var onDragMoved: ((CGPoint) -> Void)?
    var onDragEnded: ((CGPoint) -> Void)?
    var onScroll: ((CGPoint, Int, Int) -> Void)?
    var onTextInput: ((String, [UInt32]) -> Void)?
    var onKeyTap: ((UInt32, [UInt32]) -> Void)?
    var onPasteClipboard: ((String) -> Void)?
    var onOpenDraftComposer: (() -> Void)?
    var onKeyboardVisibilityChanged: ((Bool) -> Void)?
    var onKeyboardOverlapChanged: ((CGFloat) -> Void)?
    var onZoomPercentChanged: ((Int) -> Void)?
    var onVisibleRemoteRectChanged: ((CGRect) -> Void)?
    var onRemoteContentFrameChanged: ((CGRect) -> Void)?
    var preferredScaleMode: DisplayScaleMode = .readable
    var remoteBackingScale: CGFloat = 1.0
    var scrollSpeedMultiplier: CGFloat = 1.0
    var isTapToReadArmed: Bool = false
    var bottomChromeInset: CGFloat = 0

    private let scrollView = UIScrollView()
    private let screenView = UIView()
    private let keyboardInputView = RFBKeyboardInputView()

    private var remoteSize: CGSize = .zero
    private var lastFrameVersion: UInt64 = 0
    private var hasInitializedZoom = false
    private var currentMode: TouchInteractionMode = .pan
    private var hasAppliedInitialInteractionMode = false
    private var keyboardBottomInset: CGFloat = 0
    private var desiredKeyboardVisible: Bool = false
    private var keyboardTransitionWorkItem: DispatchWorkItem?
    private var lastReportedZoomPercent: Int = -1
    private var lastReportedVisibleRemoteRect: CGRect = .null
    private var lastReportedContentFrame: CGRect = .null
    private var lastTappedRemotePoint: CGPoint?

    // Rapid tap tracking for 0ms single-click + native double-click
    private var lastTapTime: CFTimeInterval = 0
    private var lastTapViewPoint: CGPoint = .zero

    private lazy var singleTapRecognizer: UITapGestureRecognizer = {
        let gr = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        gr.numberOfTapsRequired = 1
        gr.numberOfTouchesRequired = 1
        gr.cancelsTouchesInView = false
        gr.delegate = self
        return gr
    }()

    private lazy var twoFingerTapRecognizer: UITapGestureRecognizer = {
        let gr = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        gr.numberOfTapsRequired = 1
        gr.numberOfTouchesRequired = 2
        gr.delegate = self
        return gr
    }()

    private lazy var twoFingerDoubleTapRecognizer: UITapGestureRecognizer = {
        let gr = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerDoubleTap(_:)))
        gr.numberOfTapsRequired = 2
        gr.numberOfTouchesRequired = 2
        gr.delegate = self
        return gr
    }()

    private lazy var longPressRecognizer: UILongPressGestureRecognizer = {
        let gr = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        gr.minimumPressDuration = 0.45
        gr.allowableMovement = 12
        gr.delegate = self
        return gr
    }()

    private lazy var oneFingerScrollRecognizer: UIPanGestureRecognizer = {
        let gr = UIPanGestureRecognizer(target: self, action: #selector(handleOneFingerScroll(_:)))
        gr.minimumNumberOfTouches = 1
        gr.maximumNumberOfTouches = 1
        gr.isEnabled = false
        gr.delegate = self
        return gr
    }()

    private lazy var mouseDragRecognizer: UIPanGestureRecognizer = {
        let gr = UIPanGestureRecognizer(target: self, action: #selector(handleMouseDrag(_:)))
        gr.minimumNumberOfTouches = 1
        gr.maximumNumberOfTouches = 1
        gr.isEnabled = false
        gr.delegate = self
        return gr
    }()

    private lazy var twoFingerScrollRecognizer: UIPanGestureRecognizer = {
        let gr = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerScroll(_:)))
        gr.minimumNumberOfTouches = 2
        gr.maximumNumberOfTouches = 2
        gr.delegate = self
        return gr
    }()

    private var oneFingerScrollAccumulator = TouchScrollStepAccumulator(
        macPointsPerVerticalStep: TouchScrollStepAccumulator.defaultOneFingerMacPointsPerVerticalStep,
        macPointsPerHorizontalStep: TouchScrollStepAccumulator.defaultOneFingerMacPointsPerHorizontalStep
    )
    private var twoFingerScrollAccumulator = TouchScrollStepAccumulator(
        macPointsPerVerticalStep: 9.0,
        macPointsPerHorizontalStep: 10.0
    )
    private var activeOneFingerScrollAnchor: CGPoint?
    private var activeTwoFingerScrollAnchor: CGPoint?
    private var scrollMomentum = TouchScrollMomentum()
    private var momentumDisplayLink: CADisplayLink?
    private var lastMomentumTimestamp: CFTimeInterval = 0

    var isOneFingerScrollEnabledForTesting: Bool { oneFingerScrollRecognizer.isEnabled }
    var isTwoFingerScrollEnabledForTesting: Bool { twoFingerScrollRecognizer.isEnabled }
    var isMouseDragEnabledForTesting: Bool { mouseDragRecognizer.isEnabled }
    var scrollViewPanMinTouchesForTesting: Int { scrollView.panGestureRecognizer.minimumNumberOfTouches }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.04, green: 0.05, blue: 0.07, alpha: 1)
        setupScrollView()
        setupKeyboardInput()
        setupGestures()
        observeKeyboard()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stopScrollMomentum()
        NotificationCenter.default.removeObserver(self)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopScrollMomentum()
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        stopScrollMomentum()
        super.touchesBegan(touches, with: event)
    }

    private func setupScrollView() {
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.backgroundColor = .clear
        scrollView.bounces = true
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceHorizontal = true
        scrollView.alwaysBounceVertical = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.decelerationRate = .fast
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.maximumZoomScale = 6.0
        scrollView.minimumZoomScale = 0.1

        screenView.backgroundColor = .black
        screenView.layer.contentsGravity = .resize
        screenView.layer.magnificationFilter = .linear
        screenView.layer.minificationFilter = .trilinear
        screenView.layer.allowsEdgeAntialiasing = false
        scrollView.addSubview(screenView)

        addSubview(scrollView)
    }

    private func setupKeyboardInput() {
        // Keep the UIKeyInput responder visible (non-hidden) so UIKit on iOS/iPadOS reliably
        // activates the keyboard scene without failing or stalling responder transitions.
        keyboardInputView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        keyboardInputView.isHidden = false
        keyboardInputView.alpha = 0.01
        keyboardInputView.backgroundColor = .clear
        keyboardInputView.isUserInteractionEnabled = false
        keyboardInputView.onTextInput = { [weak self] text, mods in
            self?.onTextInput?(text, mods)
        }
        keyboardInputView.onKeyTap = { [weak self] keysym, mods in
            self?.onKeyTap?(keysym, mods)
        }
        keyboardInputView.onPasteClipboard = { [weak self] text in
            self?.onPasteClipboard?(text)
        }
        keyboardInputView.onOpenDraftComposer = { [weak self] in
            self?.setKeyboardVisible(false)
            self?.onKeyboardVisibilityChanged?(false)
            self?.onOpenDraftComposer?()
        }
        keyboardInputView.onDismissRequested = { [weak self] in
            self?.setKeyboardVisible(false)
            self?.onKeyboardVisibilityChanged?(false)
        }
        keyboardInputView.onDidResignFirstResponder = { [weak self] in
            guard let self else { return }
            if self.desiredKeyboardVisible {
                self.desiredKeyboardVisible = false
                self.keyboardTransitionWorkItem?.cancel()
                self.keyboardTransitionWorkItem = nil
                self.updateKeyboardOverlap(0)
                self.onKeyboardVisibilityChanged?(false)
            }
        }
        addSubview(keyboardInputView)
    }

    private func setupGestures() {
        scrollView.addGestureRecognizer(singleTapRecognizer)
        scrollView.addGestureRecognizer(twoFingerTapRecognizer)
        scrollView.addGestureRecognizer(twoFingerDoubleTapRecognizer)
        scrollView.addGestureRecognizer(longPressRecognizer)
        scrollView.addGestureRecognizer(oneFingerScrollRecognizer)
        scrollView.addGestureRecognizer(mouseDragRecognizer)
        scrollView.addGestureRecognizer(twoFingerScrollRecognizer)
        twoFingerTapRecognizer.require(toFail: twoFingerDoubleTapRecognizer)
        if let pinch = scrollView.pinchGestureRecognizer {
            twoFingerScrollRecognizer.require(toFail: pinch)
        }
    }

    private func observeKeyboard() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardFrameChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
        updateZoomBounds(preserveCurrentZoom: hasInitializedZoom)
        centerContent()
    }

    // MARK: - Public Updates

    func updateFrame(image: CGImage?, size: CGSize, version: UInt64) {
        let sizeChanged = size != remoteSize && size.width > 0 && size.height > 0
        if sizeChanged {
            remoteSize = size
            screenView.transform = .identity
            screenView.frame = CGRect(origin: .zero, size: size)
            scrollView.contentSize = size
            hasInitializedZoom = false
            updateZoomBounds(preserveCurrentZoom: false)
            centerContent()
        }

        if version != lastFrameVersion || sizeChanged {
            lastFrameVersion = version
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            screenView.layer.contents = image
            CATransaction.commit()
        }
    }

    func setInteractionMode(_ mode: TouchInteractionMode) {
        guard mode != currentMode || !hasAppliedInitialInteractionMode else { return }
        stopScrollMomentum()
        hasAppliedInitialInteractionMode = true
        currentMode = mode
        switch mode {
        case .scroll:
            scrollView.isScrollEnabled = true
            scrollView.panGestureRecognizer.minimumNumberOfTouches = 2
            scrollView.panGestureRecognizer.maximumNumberOfTouches = 2
            oneFingerScrollRecognizer.isEnabled = true
            twoFingerScrollRecognizer.isEnabled = false
            mouseDragRecognizer.isEnabled = false
        case .pan:
            scrollView.isScrollEnabled = true
            scrollView.panGestureRecognizer.minimumNumberOfTouches = 1
            scrollView.panGestureRecognizer.maximumNumberOfTouches = Int.max
            oneFingerScrollRecognizer.isEnabled = false
            twoFingerScrollRecognizer.isEnabled = true
            mouseDragRecognizer.isEnabled = false
        case .mouseDrag:
            scrollView.isScrollEnabled = true
            scrollView.panGestureRecognizer.minimumNumberOfTouches = 2
            scrollView.panGestureRecognizer.maximumNumberOfTouches = 2
            oneFingerScrollRecognizer.isEnabled = false
            twoFingerScrollRecognizer.isEnabled = false
            mouseDragRecognizer.isEnabled = true
        }
    }

    func setKeyboardVisible(_ visible: Bool) {
        desiredKeyboardVisible = visible
        keyboardTransitionWorkItem?.cancel()
        keyboardTransitionWorkItem = nil

        // Defer responder transitions off the active SwiftUI updateUIView / UIMenu / sheet dismissal pass.
        let work = DispatchWorkItem { [weak self] in
            self?.applyDesiredKeyboardVisibility(remainingRetries: visible ? 3 : 0)
        }
        keyboardTransitionWorkItem = work
        DispatchQueue.main.async(execute: work)
    }

    private func applyDesiredKeyboardVisibility(remainingRetries: Int) {
        if desiredKeyboardVisible {
            guard window != nil else {
                if remainingRetries > 0 {
                    scheduleKeyboardRetry(remainingRetries: remainingRetries - 1)
                } else {
                    desiredKeyboardVisible = false
                    updateKeyboardOverlap(0)
                    onKeyboardVisibilityChanged?(false)
                }
                return
            }
            if keyboardInputView.isFirstResponder {
                return
            }
            let activated = keyboardInputView.becomeFirstResponder()
            if !activated {
                if remainingRetries > 0 {
                    scheduleKeyboardRetry(remainingRetries: remainingRetries - 1)
                } else {
                    desiredKeyboardVisible = false
                    updateKeyboardOverlap(0)
                    onKeyboardVisibilityChanged?(false)
                }
            }
        } else {
            if keyboardInputView.isFirstResponder {
                keyboardInputView.resignFirstResponder()
            }
            updateKeyboardOverlap(0)
        }
    }

    private func scheduleKeyboardRetry(remainingRetries: Int) {
        keyboardTransitionWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.applyDesiredKeyboardVisibility(remainingRetries: remainingRetries)
        }
        keyboardTransitionWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    var isKeyboardInputFirstResponder: Bool {
        keyboardInputView.isFirstResponder
    }

    func refreshChromeInsets() {
        centerContent()
        reportVisibleRemoteRect()
    }

    func applyScaleMode(_ mode: DisplayScaleMode, animated: Bool, recenter: Bool) {
        preferredScaleMode = mode
        guard remoteSize.width > 0, remoteSize.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let vp = usableViewportSize()
        let fit = DisplayViewportMath.fitScale(remoteSize: remoteSize, viewportSize: vp)
        let maxScale = DisplayViewportMath.maxZoomScale(remoteSize: remoteSize, viewportSize: vp)
        let target = DisplayViewportMath.targetScale(
            mode: mode,
            remoteSize: remoteSize,
            viewportSize: vp,
            isCompactPhone: UIDevice.current.userInterfaceIdiom == .phone
        )

        scrollView.minimumZoomScale = fit
        scrollView.maximumZoomScale = maxScale

        let apply = {
            self.scrollView.zoomScale = target
            self.centerContent()
            if recenter {
                if target > fit + 0.01 {
                    let offset = DisplayViewportMath.initialContentOffset(
                        remoteSize: self.remoteSize,
                        zoomScale: target,
                        viewportSize: vp
                    )
                    self.scrollView.contentOffset = offset
                } else {
                    self.scrollView.contentOffset = self.centeredFitOffset(viewportSize: vp)
                }
            }
        }

        apply()
        reportZoomPercent()
        reportVisibleRemoteRect()
    }

    func stepZoom(factor: CGFloat, animated: Bool) {
        guard remoteSize.width > 0, remoteSize.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let clamped = max(scrollView.minimumZoomScale, min(scrollView.maximumZoomScale, scrollView.zoomScale * factor))
        scrollView.setZoomScale(clamped, animated: false)
        centerContent()
        reportZoomPercent()
        reportVisibleRemoteRect()
    }

    /// Instantly frames a specific Mac window rectangle cleanly on the iPhone/iPad screen.
    func frameRemoteRect(_ targetRect: CGRect, animated: Bool) {
        guard remoteSize.width > 0, remoteSize.height > 0,
              bounds.width > 0, bounds.height > 0,
              !targetRect.isNull, targetRect.width > 16, targetRect.height > 16 else { return }

        let vp = usableViewportSize()
        let placement = WindowViewportMath.placement(
            forTargetRect: targetRect,
            remoteSize: remoteSize,
            viewportSize: vp,
            bottomChromeInset: keyboardBottomInset > 0 ? 0 : bottomChromeInset,
            isCompactPhone: UIDevice.current.userInterfaceIdiom == .phone
        )

        scrollView.zoomScale = placement.zoomScale
        centerContent()
        scrollView.contentOffset = placement.contentOffset
        reportZoomPercent()
        reportVisibleRemoteRect()
    }

    // MARK: - Zoom & Centering

    private func usableViewportSize() -> CGSize {
        CGSize(width: bounds.width, height: max(120, bounds.height - keyboardBottomInset))
    }

    private func updateZoomBounds(preserveCurrentZoom: Bool) {
        guard remoteSize.width > 0, remoteSize.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let vp = usableViewportSize()
        let oldMin = scrollView.minimumZoomScale
        let wasAtFit = preserveCurrentZoom && abs(scrollView.zoomScale - oldMin) < 0.02

        let fit = DisplayViewportMath.fitScale(remoteSize: remoteSize, viewportSize: vp)
        let maxScale = DisplayViewportMath.maxZoomScale(remoteSize: remoteSize, viewportSize: vp)
        scrollView.minimumZoomScale = fit
        scrollView.maximumZoomScale = maxScale

        if !preserveCurrentZoom {
            let target = DisplayViewportMath.targetScale(
                mode: preferredScaleMode,
                remoteSize: remoteSize,
                viewportSize: vp,
                isCompactPhone: UIDevice.current.userInterfaceIdiom == .phone
            )
            scrollView.zoomScale = target
            hasInitializedZoom = true
            centerContent()
            if target > fit + 0.01 {
                scrollView.contentOffset = DisplayViewportMath.initialContentOffset(
                    remoteSize: remoteSize,
                    zoomScale: target,
                    viewportSize: vp
                )
            } else {
                scrollView.contentOffset = centeredFitOffset(viewportSize: vp)
            }
            reportZoomPercent()
            reportVisibleRemoteRect()
        } else if wasAtFit || scrollView.zoomScale < fit {
            scrollView.zoomScale = fit
            reportZoomPercent()
        }
    }

    private func reportZoomPercent() {
        guard remoteSize.width > 0 else { return }
        let backing = DisplayViewportMath.estimatedBackingScale(for: remoteSize)
        let pct = max(10, Int((scrollView.zoomScale * backing * 100.0).rounded()))
        if pct != lastReportedZoomPercent {
            lastReportedZoomPercent = pct
            DispatchQueue.main.async { [weak self] in
                self?.onZoomPercentChanged?(pct)
            }
        }
    }

    private func centeredFitOffset(viewportSize vp: CGSize) -> CGPoint {
        let usableH = max(120, vp.height - (keyboardBottomInset > 0 ? 0 : bottomChromeInset))
        let x = (scrollView.contentSize.width - vp.width) * 0.5
        let y = (scrollView.contentSize.height - usableH) * 0.5
        return CGPoint(x: x, y: y)
    }

    private func centerContent() {
        let visibleHeight = max(120, scrollView.bounds.height - keyboardBottomInset)
        let centerHorizontal = max(0, (scrollView.bounds.width - scrollView.contentSize.width) * 0.5)
        let centerVertical = max(0, (visibleHeight - scrollView.contentSize.height) * 0.5)

        // Allow dragging the remote desktop well past all 4 screen edges so edge elements
        // (menu bar, traffic lights, Dock, side scrollbars) can be pulled effortlessly into thumb reach.
        let overscrollX = max(centerHorizontal, scrollView.bounds.width * 0.42)
        let overscrollTop = max(centerVertical, max(120, visibleHeight * 0.28))
        let overscrollBottom = max(centerVertical, bottomChromeInset + max(120, visibleHeight * 0.24))

        scrollView.contentInset = UIEdgeInsets(
            top: overscrollTop,
            left: overscrollX,
            bottom: overscrollBottom + keyboardBottomInset,
            right: overscrollX
        )
    }

    // MARK: - UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        screenView
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        stopScrollMomentum()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        stopScrollMomentum()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        reportZoomPercent()
        reportVisibleRemoteRect()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        reportVisibleRemoteRect()
    }

    private func reportVisibleRemoteRect() {
        guard remoteSize.width > 0, remoteSize.height > 0, scrollView.zoomScale > 0 else { return }
        let visibleInScreen = scrollView.convert(scrollView.bounds, to: screenView)
        let clamped = visibleInScreen.intersection(CGRect(origin: .zero, size: remoteSize))
        let contentFrame = screenView.convert(CGRect(origin: .zero, size: remoteSize), to: self)
        guard !clamped.isNull else { return }

        let visibleChanged = lastReportedVisibleRemoteRect.isNull
            || abs(lastReportedVisibleRemoteRect.origin.x - clamped.origin.x) > 1.0
            || abs(lastReportedVisibleRemoteRect.origin.y - clamped.origin.y) > 1.0
            || abs(lastReportedVisibleRemoteRect.width - clamped.width) > 1.0
            || abs(lastReportedVisibleRemoteRect.height - clamped.height) > 1.0
        let frameChanged = lastReportedContentFrame.isNull
            || abs(lastReportedContentFrame.origin.x - contentFrame.origin.x) > 0.5
            || abs(lastReportedContentFrame.origin.y - contentFrame.origin.y) > 0.5
            || abs(lastReportedContentFrame.width - contentFrame.width) > 0.5
            || abs(lastReportedContentFrame.height - contentFrame.height) > 0.5

        guard visibleChanged || frameChanged else { return }
        lastReportedVisibleRemoteRect = clamped
        lastReportedContentFrame = contentFrame

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if visibleChanged {
                self.onVisibleRemoteRectChanged?(clamped)
            }
            if frameChanged {
                self.onRemoteContentFrameChanged?(contentFrame)
            }
        }
    }

    // MARK: - Coordinate Mapping & Feedback

    private func remotePoint(for recognizer: UIGestureRecognizer) -> CGPoint? {
        guard remoteSize.width > 0, remoteSize.height > 0 else { return nil }
        let local = recognizer.location(in: screenView)
        guard local.x >= -12, local.y >= -12,
              local.x <= remoteSize.width + 12, local.y <= remoteSize.height + 12 else {
            return nil
        }
        return CGPoint(
            x: max(0, min(remoteSize.width - 1, local.x)),
            y: max(0, min(remoteSize.height - 1, local.y))
        )
    }

    private func showTapRipple(at viewPoint: CGPoint, color: UIColor = UIColor.systemBlue) {
        let size: CGFloat = 20
        let ring = UIView(frame: CGRect(x: viewPoint.x - size / 2, y: viewPoint.y - size / 2, width: size, height: size))
        ring.layer.cornerRadius = size / 2
        ring.layer.borderWidth = 2.0
        ring.layer.borderColor = color.withAlphaComponent(0.9).cgColor
        ring.backgroundColor = color.withAlphaComponent(0.22)
        ring.isUserInteractionEnabled = false
        addSubview(ring)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            ring.removeFromSuperview()
        }
    }

    // MARK: - Gesture Actions

    @objc private func handleSingleTap(_ gr: UITapGestureRecognizer) {
        stopScrollMomentum()
        let viewPt = gr.location(in: self)
        let local = gr.location(in: screenView)
        if OutsideCloseOverlayMath.isOutsideRemoteScreen(localPoint: local, remoteSize: remoteSize) {
            onTapOutsideScreen?(viewPt)
            return
        }
        guard let pt = remotePoint(for: gr) else { return }
        lastTappedRemotePoint = pt

        if isTapToReadArmed {
            let feedback = UIImpactFeedbackGenerator(style: .light)
            feedback.impactOccurred()
            showTapRipple(at: viewPt, color: .systemCyan)
            onTapToRead?(pt)
            return
        }

        let now = CACurrentMediaTime()
        let dist = hypot(viewPt.x - lastTapViewPoint.x, viewPt.y - lastTapViewPoint.y)
        let isRapidSecondTap = (now - lastTapTime) < 0.32 && dist < 28
        lastTapTime = now
        lastTapViewPoint = viewPt

        showTapRipple(at: viewPt, color: isRapidSecondTap ? .systemTeal : .systemBlue)
        // Send 1 click per physical tap so single-click has 0ms delay and rapid double-tap registers naturally on macOS.
        onTap?(pt, 1)
    }

    @objc private func handleTwoFingerTap(_ gr: UITapGestureRecognizer) {
        guard let pt = remotePoint(for: gr) else { return }
        let feedback = UIImpactFeedbackGenerator(style: .light)
        feedback.impactOccurred()
        showTapRipple(at: gr.location(in: self), color: .systemOrange)
        onRightClick?(pt)
    }

    @objc private func handleTwoFingerDoubleTap(_ gr: UITapGestureRecognizer) {
        guard remoteSize.width > 0, remoteSize.height > 0 else { return }
        let vp = usableViewportSize()
        let fit = DisplayViewportMath.fitScale(remoteSize: remoteSize, viewportSize: vp)
        let readable = DisplayViewportMath.targetScale(
            mode: .readable,
            remoteSize: remoteSize,
            viewportSize: vp,
            isCompactPhone: UIDevice.current.userInterfaceIdiom == .phone
        )

        if abs(scrollView.zoomScale - fit) < 0.04 {
            // Zoom smoothly into the tapped region at Readable scale
            let tapInScreen = gr.location(in: screenView)
            let zoomRectW = vp.width / readable
            let zoomRectH = vp.height / readable
            let zoomRect = CGRect(
                x: tapInScreen.x - zoomRectW * 0.5,
                y: tapInScreen.y - zoomRectH * 0.5,
                width: zoomRectW,
                height: zoomRectH
            )
            scrollView.zoom(to: zoomRect, animated: false)
        } else {
            applyScaleMode(.fit, animated: false, recenter: false)
        }
    }

    @objc private func handleLongPress(_ gr: UILongPressGestureRecognizer) {
        guard gr.state == .began, let pt = remotePoint(for: gr) else { return }
        let feedback = UIImpactFeedbackGenerator(style: .medium)
        feedback.impactOccurred()
        showTapRipple(at: gr.location(in: self), color: .systemOrange)
        onRightClick?(pt)
    }

    @objc private func handleMouseDrag(_ gr: UIPanGestureRecognizer) {
        guard let pt = remotePoint(for: gr) else { return }
        switch gr.state {
        case .began:
            onDragBegan?(pt)
        case .changed:
            onDragMoved?(pt)
        case .ended, .cancelled, .failed:
            onDragEnded?(pt)
        default:
            break
        }
    }

    private func effectiveRemoteBackingScale() -> CGFloat {
        if remoteBackingScale >= 0.5 {
            return remoteBackingScale
        }
        return DisplayViewportMath.estimatedBackingScale(for: remoteSize)
    }

    private func startScrollMomentum(velocity: CGPoint, anchor: CGPoint) {
        stopScrollMomentum()
        guard scrollMomentum.start(velocityX: velocity.x, velocityY: velocity.y, anchorRemotePoint: anchor) else {
            return
        }
        lastMomentumTimestamp = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(handleMomentumTick(_:)))
        link.add(to: .main, forMode: .common)
        momentumDisplayLink = link
    }

    private func stopScrollMomentum() {
        momentumDisplayLink?.invalidate()
        momentumDisplayLink = nil
        scrollMomentum.stop()
    }

    @objc private func handleMomentumTick(_ link: CADisplayLink) {
        guard currentMode == .scroll, scrollMomentum.isActive else {
            stopScrollMomentum()
            return
        }
        let now = link.timestamp > 0 ? link.timestamp : CACurrentMediaTime()
        let dt = CGFloat(max(0.004, min(0.05, now - lastMomentumTimestamp)))
        lastMomentumTimestamp = now

        let anchor = scrollMomentum.anchorRemotePoint
        guard let delta = scrollMomentum.step(dt: dt) else {
            stopScrollMomentum()
            return
        }
        let steps = oneFingerScrollAccumulator.consumeViewDelta(
            dx: delta.dx,
            dy: delta.dy,
            zoomScale: scrollView.zoomScale,
            remoteBackingScale: effectiveRemoteBackingScale(),
            speedMultiplier: scrollSpeedMultiplier
        )
        if steps.verticalSteps != 0 || steps.horizontalSteps != 0 {
            onScroll?(anchor, steps.verticalSteps, steps.horizontalSteps)
        }
        if !scrollMomentum.isActive {
            stopScrollMomentum()
        }
    }

    @objc private func handleOneFingerScroll(_ gr: UIPanGestureRecognizer) {
        switch gr.state {
        case .began:
            stopScrollMomentum()
            oneFingerScrollAccumulator.reset()
            activeOneFingerScrollAnchor = remotePoint(for: gr)
        case .changed:
            guard let pt = remotePoint(for: gr) ?? activeOneFingerScrollAnchor else { return }
            activeOneFingerScrollAnchor = pt
            let translation = gr.translation(in: self)
            gr.setTranslation(.zero, in: self)
            let steps = oneFingerScrollAccumulator.consumeViewDelta(
                dx: translation.x,
                dy: translation.y,
                zoomScale: scrollView.zoomScale,
                remoteBackingScale: effectiveRemoteBackingScale(),
                speedMultiplier: scrollSpeedMultiplier
            )
            if steps.verticalSteps != 0 || steps.horizontalSteps != 0 {
                onScroll?(pt, steps.verticalSteps, steps.horizontalSteps)
            }
        case .ended:
            if let anchor = remotePoint(for: gr) ?? activeOneFingerScrollAnchor {
                let velocity = gr.velocity(in: self)
                startScrollMomentum(velocity: velocity, anchor: anchor)
            } else {
                oneFingerScrollAccumulator.reset()
            }
            activeOneFingerScrollAnchor = nil
        default:
            stopScrollMomentum()
            oneFingerScrollAccumulator.reset()
            activeOneFingerScrollAnchor = nil
        }
    }

    @objc private func handleTwoFingerScroll(_ gr: UIPanGestureRecognizer) {
        switch gr.state {
        case .began:
            stopScrollMomentum()
            twoFingerScrollAccumulator.reset()
            activeTwoFingerScrollAnchor = remotePoint(for: gr)
        case .changed:
            guard let pt = remotePoint(for: gr) ?? activeTwoFingerScrollAnchor else { return }
            let translation = gr.translation(in: self)
            gr.setTranslation(.zero, in: self)
            let steps = twoFingerScrollAccumulator.consumeViewDelta(
                dx: translation.x,
                dy: translation.y,
                zoomScale: scrollView.zoomScale,
                remoteBackingScale: effectiveRemoteBackingScale(),
                speedMultiplier: scrollSpeedMultiplier
            )
            if steps.verticalSteps != 0 || steps.horizontalSteps != 0 {
                onScroll?(pt, steps.verticalSteps, steps.horizontalSteps)
            }
        default:
            twoFingerScrollAccumulator.reset()
            activeTwoFingerScrollAnchor = nil
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer == oneFingerScrollRecognizer {
            return currentMode == .scroll && remotePoint(for: gestureRecognizer) != nil
        }
        if gestureRecognizer == mouseDragRecognizer {
            return currentMode == .mouseDrag && remotePoint(for: gestureRecognizer) != nil
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer == twoFingerScrollRecognizer && otherGestureRecognizer == scrollView.pinchGestureRecognizer {
            return false
        }
        return false
    }

    // MARK: - Keyboard Inset Handling

    private func updateKeyboardOverlap(_ overlap: CGFloat) {
        let clamped = max(0, overlap)
        guard abs(keyboardBottomInset - clamped) > 0.5 else { return }
        keyboardBottomInset = clamped
        centerContent()
        DispatchQueue.main.async { [weak self] in
            self?.onKeyboardOverlapChanged?(clamped)
        }
    }

    @objc private func handleKeyboardFrameChange(_ note: Notification) {
        // Ignore keyboard notifications belonging to presented modal sheets (e.g. DraftComposerSheet)
        // when our canvas keyboard responder is not active.
        guard keyboardInputView.isFirstResponder || desiredKeyboardVisible || keyboardBottomInset > 0 else {
            return
        }
        guard let userInfo = note.userInfo,
              let endFrame = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let localEnd = convert(endFrame, from: nil)
        let overlap = keyboardInputView.isFirstResponder ? max(0, bounds.maxY - localEnd.minY) : 0
        updateKeyboardOverlap(overlap)

        // Keep the last tapped remote text field visible above the keyboard
        if overlap > 80, keyboardInputView.isFirstResponder, let pt = lastTappedRemotePoint, remoteSize.width > 0 {
            let visibleH = max(120, bounds.height - overlap)
            let zoom = scrollView.zoomScale
            let targetY = max(0, pt.y * zoom - visibleH * 0.45)
            let maxY = max(0, scrollView.contentSize.height - visibleH)
            var offset = scrollView.contentOffset
            offset.y = min(maxY, targetY)
            scrollView.contentOffset = offset
        }
    }

    @objc private func handleKeyboardWillHide(_ note: Notification) {
        guard keyboardInputView.isFirstResponder || desiredKeyboardVisible || keyboardBottomInset > 0 else {
            return
        }
        updateKeyboardOverlap(0)
        if !keyboardInputView.isFirstResponder {
            desiredKeyboardVisible = false
            onKeyboardVisibilityChanged?(false)
        }
    }
}

// MARK: - UIKeyInput Keyboard Bridge + macOS Modifier Bar

final class RFBKeyboardInputView: UIView, UIKeyInput, UITextInputTraits {
    var onTextInput: ((String, [UInt32]) -> Void)?
    var onKeyTap: ((UInt32, [UInt32]) -> Void)?
    var onPasteClipboard: ((String) -> Void)?
    var onOpenDraftComposer: (() -> Void)?
    var onDismissRequested: (() -> Void)?
    var onDidResignFirstResponder: (() -> Void)?

    private var activeModifiers: Set<UInt32> = []
    private lazy var accessoryBar = RFBKeyboardAccessoryView()

    // UITextInputTraits: keep raw input clean for macOS apps, passwords & terminals
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var inlinePredictionType: UITextInlinePredictionType = .no
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var returnKeyType: UIReturnKeyType = .default

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Avoid stacking a duplicate iPadOS shortcut bar above our custom macOS modifier accessory bar.
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        pasteConfiguration = ClipboardTextExtractor.makePasteConfiguration()

        accessoryBar.pasteTarget = self
        accessoryBar.onKeyTap = { [weak self] keysym in
            guard let self else { return }
            let mods = self.consumeModifiers()
            self.onKeyTap?(keysym, mods)
        }
        accessoryBar.onModifierToggle = { [weak self] mod in
            guard let self else { return }
            if self.activeModifiers.contains(mod) {
                self.activeModifiers.remove(mod)
            } else {
                self.activeModifiers.insert(mod)
            }
            self.accessoryBar.updateActiveModifiers(self.activeModifiers)
        }
        accessoryBar.onDraft = { [weak self] in
            self?.onOpenDraftComposer?()
        }
        accessoryBar.onDismiss = { [weak self] in
            self?.onDismissRequested?()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFirstResponder: Bool { window != nil }

    override func resignFirstResponder() -> Bool {
        let didResign = super.resignFirstResponder()
        if didResign {
            activeModifiers.removeAll()
            accessoryBar.updateActiveModifiers(activeModifiers)
            onDidResignFirstResponder?()
        }
        return didResign
    }

    override var inputAccessoryView: UIView? { accessoryBar }

    var hasText: Bool { true }

    override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
        ClipboardTextExtractor.canExtractText(from: itemProviders)
    }

    override func paste(itemProviders: [NSItemProvider]) {
        ClipboardTextExtractor.loadText(from: itemProviders) { [weak self] text in
            guard let text, !text.isEmpty else { return }
            self?.onPasteClipboard?(text)
        }
    }

    func insertText(_ text: String) {
        let mods = consumeModifiers()
        onTextInput?(text, mods)
    }

    func deleteBackward() {
        let mods = consumeModifiers()
        onKeyTap?(RFBKeysym.backSpace, mods)
    }

    /// Supports iPad Magic Keyboard / Bluetooth hardware keyboards cleanly.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            var mods: [UInt32] = []
            if key.modifierFlags.contains(.command) { mods.append(RFBKeysym.commandLeft) }
            if key.modifierFlags.contains(.control) { mods.append(RFBKeysym.controlLeft) }
            if key.modifierFlags.contains(.alternate) { mods.append(RFBKeysym.optionLeft) }

            switch key.keyCode {
            case .keyboardEscape:
                onKeyTap?(RFBKeysym.escape, mods); handled = true
            case .keyboardTab:
                onKeyTap?(RFBKeysym.tab, mods); handled = true
            case .keyboardReturnOrEnter, .keypadEnter:
                onKeyTap?(RFBKeysym.returnKey, mods); handled = true
            case .keyboardDeleteOrBackspace:
                onKeyTap?(RFBKeysym.backSpace, mods); handled = true
            case .keyboardDeleteForward:
                onKeyTap?(RFBKeysym.delete, mods); handled = true
            case .keyboardLeftArrow:
                onKeyTap?(RFBKeysym.left, mods); handled = true
            case .keyboardRightArrow:
                onKeyTap?(RFBKeysym.right, mods); handled = true
            case .keyboardUpArrow:
                onKeyTap?(RFBKeysym.up, mods); handled = true
            case .keyboardDownArrow:
                onKeyTap?(RFBKeysym.down, mods); handled = true
            case .keyboardHome:
                onKeyTap?(RFBKeysym.home, mods); handled = true
            case .keyboardEnd:
                onKeyTap?(RFBKeysym.end, mods); handled = true
            case .keyboardPageUp:
                onKeyTap?(RFBKeysym.pageUp, mods); handled = true
            case .keyboardPageDown:
                onKeyTap?(RFBKeysym.pageDown, mods); handled = true
            default:
                if !mods.isEmpty && !key.charactersIgnoringModifiers.isEmpty {
                    onTextInput?(key.charactersIgnoringModifiers, mods)
                    handled = true
                }
            }
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    private func consumeModifiers() -> [UInt32] {
        guard !activeModifiers.isEmpty else { return [] }
        let mods = Array(activeModifiers)
        activeModifiers.removeAll()
        accessoryBar.updateActiveModifiers(activeModifiers)
        return mods
    }
}

// MARK: - Compact macOS Accessory Bar above iOS/iPadOS Keyboard

final class RFBKeyboardAccessoryView: UIInputView {
    var onKeyTap: ((UInt32) -> Void)?
    var onModifierToggle: ((UInt32) -> Void)?
    var onDraft: (() -> Void)?
    var onDismiss: (() -> Void)?

    weak var pasteTarget: UIPasteConfigurationSupporting? {
        didSet {
            pasteControl.target = pasteTarget
        }
    }

    let pasteControl: UIPasteControl
    private var modifierButtons: [UInt32: UIButton] = [:]

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 46)
    }

    init() {
        let pasteConfig = UIPasteControl.Configuration()
        pasteConfig.displayMode = .iconAndLabel
        pasteConfig.cornerStyle = .fixed
        pasteConfig.cornerRadius = 8
        pasteConfig.baseForegroundColor = .white
        pasteConfig.baseBackgroundColor = UIColor(red: 0.23, green: 0.25, blue: 0.30, alpha: 1.0)
        self.pasteControl = UIPasteControl(configuration: pasteConfig)

        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 46), inputViewStyle: .keyboard)
        autoresizingMask = [.flexibleWidth]
        backgroundColor = UIColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 0.98)

        let topBorder = UIView()
        topBorder.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        topBorder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topBorder)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        let dismissBtn = makeButton(title: nil, systemImage: "keyboard.chevron.compact.down", width: 42)
        dismissBtn.addAction(UIAction { [weak self] _ in self?.onDismiss?() }, for: .touchUpInside)
        dismissBtn.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dismissBtn)

        // Essential macOS keys
        stack.addArrangedSubview(makeKeyButton(title: "Esc", keysym: RFBKeysym.escape))
        stack.addArrangedSubview(makeKeyButton(title: "Tab", keysym: RFBKeysym.tab))
        stack.addArrangedSubview(makeModButton(title: "⌘", modifier: RFBKeysym.commandLeft))
        stack.addArrangedSubview(makeModButton(title: "⌃", modifier: RFBKeysym.controlLeft))
        stack.addArrangedSubview(makeModButton(title: "⌥", modifier: RFBKeysym.optionLeft))
        stack.addArrangedSubview(makeKeyButton(title: "←", keysym: RFBKeysym.left))
        stack.addArrangedSubview(makeKeyButton(title: "↓", keysym: RFBKeysym.down))
        stack.addArrangedSubview(makeKeyButton(title: "↑", keysym: RFBKeysym.up))
        stack.addArrangedSubview(makeKeyButton(title: "→", keysym: RFBKeysym.right))

        pasteControl.translatesAutoresizingMaskIntoConstraints = false
        pasteControl.setContentHuggingPriority(.required, for: .horizontal)
        pasteControl.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.addArrangedSubview(pasteControl)

        let draftBtn = makeButton(title: "Draft", systemImage: nil, width: nil)
        draftBtn.addAction(UIAction { [weak self] _ in self?.onDraft?() }, for: .touchUpInside)
        stack.addArrangedSubview(draftBtn)

        NSLayoutConstraint.activate([
            topBorder.topAnchor.constraint(equalTo: topAnchor),
            topBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBorder.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBorder.heightAnchor.constraint(equalToConstant: 0.5),

            dismissBtn.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
            dismissBtn.centerYAnchor.constraint(equalTo: centerYAnchor),

            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: dismissBtn.leadingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateActiveModifiers(_ active: Set<UInt32>) {
        for (mod, btn) in modifierButtons {
            let isOn = active.contains(mod)
            btn.backgroundColor = isOn ? UIColor.systemBlue : UIColor.white.withAlphaComponent(0.14)
        }
    }

    private func makeKeyButton(title: String, keysym: UInt32) -> UIButton {
        let btn = makeButton(title: title, systemImage: nil, width: nil)
        btn.addAction(UIAction { [weak self] _ in self?.onKeyTap?(keysym) }, for: .touchUpInside)
        return btn
    }

    private func makeModButton(title: String, modifier: UInt32) -> UIButton {
        let btn = makeButton(title: title, systemImage: nil, width: 38)
        btn.addAction(UIAction { [weak self] _ in self?.onModifierToggle?(modifier) }, for: .touchUpInside)
        modifierButtons[modifier] = btn
        return btn
    }

    private func makeButton(title: String?, systemImage: String?, width: CGFloat?) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.baseForegroundColor = .white
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        if let title {
            var attrs = AttributeContainer()
            attrs.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
            config.attributedTitle = AttributedString(title, attributes: attrs)
        }
        if let systemImage {
            config.image = UIImage(systemName: systemImage)
        }
        let btn = UIButton(configuration: config)
        btn.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        btn.layer.cornerRadius = 8
        btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
        if let width {
            btn.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        return btn
    }
}
