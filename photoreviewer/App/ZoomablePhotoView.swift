import Photos
import PhotosUI
import SwiftUI
import UIKit

/// Native UIKit UIScrollView + UIImageView + PHLivePhotoView canvas providing Apple-Photos-grade
/// 1x–6x hardware pinch-zoom, double-tap zoom at tap point, HDR EDR rendering, Live Photo long-press playback,
/// and interactive <1x pinch-in collapse back to the Gallery grid.
struct ZoomablePhotoView: UIViewRepresentable {
    let controller: PhotoReviewController
    let item: PhotoItem
    var allowPinchToCollapse: Bool = false
    @Binding var isZoomedIn: Bool
    var onSingleTap: (() -> Void)? = nil
    var onPinchScaleChange: ((CGFloat) -> Void)? = nil
    var onPinchCollapse: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> NativeZoomPhotoContainerView {
        let view = NativeZoomPhotoContainerView()
        view.coordinator = context.coordinator
        context.coordinator.attach(to: view)
        context.coordinator.configure(for: item, allowCollapse: allowPinchToCollapse)
        return view
    }

    func updateUIView(_ uiView: NativeZoomPhotoContainerView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.configure(for: item, allowCollapse: allowPinchToCollapse)
    }

    static func dismantleUIView(_ uiView: NativeZoomPhotoContainerView, coordinator: Coordinator) {
        coordinator.cancelRequests()
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomablePhotoView
        weak var containerView: NativeZoomPhotoContainerView?

        private var currentItemID: String?
        private var imageRequestID: Int32?
        private var hasRequestedFullRes = false
        private var livePhotoTask: Task<Void, Never>?

        init(parent: ZoomablePhotoView) {
            self.parent = parent
        }

        func attach(to view: NativeZoomPhotoContainerView) {
            self.containerView = view
            view.scrollView.delegate = self

            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
            doubleTap.numberOfTapsRequired = 2
            view.scrollView.addGestureRecognizer(doubleTap)

            let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
            singleTap.numberOfTapsRequired = 1
            singleTap.require(toFail: doubleTap)
            view.scrollView.addGestureRecognizer(singleTap)
        }

        func configure(for item: PhotoItem, allowCollapse: Bool) {
            guard let view = containerView else { return }
            view.scrollView.minimumZoomScale = allowCollapse ? 0.56 : 1.0
            view.scrollView.maximumZoomScale = 6.0

            guard currentItemID != item.id else { return }
            cancelRequests()
            currentItemID = item.id
            hasRequestedFullRes = false

            // Reset zoom state cleanly for the new photo
            view.scrollView.setZoomScale(1.0, animated: false)
            parent.isZoomedIn = false
            parent.onPinchScaleChange?(1.0)
            view.livePhotoView.livePhoto = nil
            view.livePhotoView.isHidden = true

            // Synchronously display cached preview/thumbnail if already warm so swiping has 0ms flash
            if let hit = parent.controller.immediateImage(for: item.id, tier: .preview) {
                view.setImage(hit.image)
            } else {
                view.setImage(nil)
            }

            let targetID = item.id
            imageRequestID = parent.controller.loadImage(for: targetID, spec: .screenPreview) { [weak self] image, _ in
                guard let self, self.currentItemID == targetID else { return }
                self.containerView?.setImage(image)
            }

            if item.isLivePhoto {
                let targetSize = CGSize(width: 1600, height: 1600)
                livePhotoTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    let live = await self.parent.controller.backend.requestLivePhoto(
                        for: targetID,
                        targetPixelSize: targetSize
                    )
                    guard !Task.isCancelled, self.currentItemID == targetID, let live else { return }
                    self.containerView?.setLivePhoto(live)
                }
            }
        }

        func cancelRequests() {
            if let requestID = imageRequestID {
                parent.controller.backend.cancelImageRequest(requestID)
                imageRequestID = nil
            }
            livePhotoTask?.cancel()
            livePhotoTask = nil
        }

        private func upgradeToFullResolutionIfNeeded() {
            guard !hasRequestedFullRes, let targetID = currentItemID else { return }
            hasRequestedFullRes = true
            imageRequestID = parent.controller.loadImage(for: targetID, spec: .fullResolution) { [weak self] image, isFinal in
                guard let self, self.currentItemID == targetID, isFinal else { return }
                self.containerView?.replaceImagePreservingZoom(image)
            }
        }

        // MARK: - UIScrollViewDelegate

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            containerView?.zoomContentView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            containerView?.centerContentIfNeeded()
            let scale = scrollView.zoomScale
            let zoomed = scale > 1.03
            if parent.isZoomedIn != zoomed {
                parent.isZoomedIn = zoomed
            }
            if scale > 1.25 {
                upgradeToFullResolutionIfNeeded()
            }
            if parent.allowPinchToCollapse {
                parent.onPinchScaleChange?(min(1.0, max(0.5, scale)))
            }
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            if parent.allowPinchToCollapse && scale < 1.0 {
                if scale < 0.84 {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    parent.onPinchCollapse?()
                } else {
                    scrollView.setZoomScale(1.0, animated: true)
                    parent.onPinchScaleChange?(1.0)
                }
            }
            let zoomed = scrollView.zoomScale > 1.03
            if parent.isZoomedIn != zoomed {
                parent.isZoomedIn = zoomed
            }
        }

        // MARK: - Tap Gestures

        @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let view = containerView else { return }
            let scrollView = view.scrollView
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = recognizer.location(in: view.zoomContentView)
                let targetScale: CGFloat = 2.6
                let width = scrollView.bounds.width / targetScale
                let height = scrollView.bounds.height / targetScale
                let zoomRect = CGRect(
                    x: point.x - width * 0.5,
                    y: point.y - height * 0.5,
                    width: width,
                    height: height
                )
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }

        @objc private func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
            parent.onSingleTap?()
        }
    }
}

final class NativeZoomPhotoContainerView: UIView {
    let scrollView = UIScrollView()
    let zoomContentView = UIView()
    let imageView = UIImageView()
    let livePhotoView = PHLivePhotoView()

    weak var coordinator: ZoomablePhotoView.Coordinator?
    private var currentImageSize: CGSize = .zero
    private var lastBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.decelerationRate = .fast
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.backgroundColor = .clear
        addSubview(scrollView)

        zoomContentView.backgroundColor = .clear
        scrollView.addSubview(zoomContentView)

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.preferredImageDynamicRange = .high
        zoomContentView.addSubview(imageView)

        livePhotoView.contentMode = .scaleAspectFit
        livePhotoView.isHidden = true
        zoomContentView.addSubview(livePhotoView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if scrollView.frame != bounds || bounds.size != lastBoundsSize {
            let wasAtBaseZoom = scrollView.zoomScale <= 1.02
            lastBoundsSize = bounds.size
            scrollView.frame = bounds
            if wasAtBaseZoom {
                updateBaseContentFrame()
            } else {
                centerContentIfNeeded()
            }
        }
    }

    func setImage(_ image: UIImage?) {
        imageView.image = image
        currentImageSize = image?.size ?? .zero
        if scrollView.zoomScale <= 1.02 {
            updateBaseContentFrame()
        }
    }

    func replaceImagePreservingZoom(_ image: UIImage) {
        imageView.image = image
        if currentImageSize == .zero {
            currentImageSize = image.size
            updateBaseContentFrame()
        }
    }

    func setLivePhoto(_ livePhoto: PHLivePhoto) {
        livePhotoView.livePhoto = livePhoto
        livePhotoView.isHidden = false
    }

    private func updateBaseContentFrame() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        scrollView.zoomScale = 1.0

        let fittedSize: CGSize
        if currentImageSize.width > 0 && currentImageSize.height > 0 {
            let scale = min(bounds.width / currentImageSize.width, bounds.height / currentImageSize.height)
            fittedSize = CGSize(
                width: max(1, round(currentImageSize.width * scale)),
                height: max(1, round(currentImageSize.height * scale))
            )
        } else {
            fittedSize = bounds.size
        }

        zoomContentView.frame = CGRect(origin: .zero, size: fittedSize)
        imageView.frame = zoomContentView.bounds
        livePhotoView.frame = zoomContentView.bounds
        scrollView.contentSize = fittedSize
        centerContentIfNeeded()
    }

    func centerContentIfNeeded() {
        let boundsSize = scrollView.bounds.size
        let contentFrame = zoomContentView.frame
        let offsetX = max((boundsSize.width - scrollView.contentSize.width) * 0.5, 0)
        let offsetY = max((boundsSize.height - scrollView.contentSize.height) * 0.5, 0)
        zoomContentView.center = CGPoint(
            x: scrollView.contentSize.width * 0.5 + offsetX,
            y: scrollView.contentSize.height * 0.5 + offsetY
        )
        _ = contentFrame
    }
}
