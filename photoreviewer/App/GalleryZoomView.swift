import SwiftUI
import UIKit

/// Full-screen native photo viewer opened by tapping a photo in Gallery mode.
/// Features a prominent Delete button (no extra confirmation), pinch-in (<1x) or pull-down
/// to collapse back to the Gallery grid, horizontal paging across gallery items, and timeline context.
struct GalleryZoomView: View {
    @ObservedObject var controller: PhotoReviewController
    @ObservedObject var locationResolver: LocationResolver
    let photo: PhotoItem

    @State private var isZoomedIn: Bool = false
    @State private var pinchCollapseScale: CGFloat = 1.0
    @State private var dragOffset: CGSize = .zero
    @State private var showChrome: Bool = true

    private var galleryIndex: Int? {
        controller.galleryPhotos.firstIndex(where: { $0.id == photo.id })
    }

    private var hasPrevious: Bool {
        guard let idx = galleryIndex else { return false }
        return idx > 0
    }

    private var hasNext: Bool {
        guard let idx = galleryIndex else { return false }
        return idx + 1 < controller.galleryPhotos.count
    }

    var body: some View {
        let verticalDismissProgress = min(1.0, max(0.0, dragOffset.height / 240.0))
        let backdropOpacity = Double(pinchCollapseScale * pinchCollapseScale) * (1.0 - Double(verticalDismissProgress) * 0.65)

        ZStack {
            Color.black
                .opacity(max(0.15, backdropOpacity))
                .ignoresSafeArea()

            ZoomablePhotoView(
                controller: controller,
                item: photo,
                allowPinchToCollapse: true,
                isZoomedIn: $isZoomedIn,
                onSingleTap: {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showChrome.toggle()
                    }
                },
                onPinchScaleChange: { scale in
                    pinchCollapseScale = scale
                },
                onPinchCollapse: {
                    controller.closeZoom()
                }
            )
            .id(photo.id)
            .offset(x: dragOffset.width, y: max(0, dragOffset.height))
            .scaleEffect(1.0 - verticalDismissProgress * 0.14)
            .ignoresSafeArea()
            .simultaneousGesture(pageOrDismissDragGesture)

            if showChrome && pinchCollapseScale > 0.90 && verticalDismissProgress < 0.15 {
                zoomChrome
                    .transition(.opacity)
            }
        }
        .onChange(of: photo.id) { _, _ in
            dragOffset = .zero
            pinchCollapseScale = 1.0
            isZoomedIn = false
        }
    }

    private var zoomChrome: some View {
        let place = locationResolver.placeName(for: photo.coordinate)

        return VStack(spacing: 0) {
            // Top bar: Back to Grid, Date/Location, Favorite, Timeline, Info
            HStack(spacing: 10) {
                Button {
                    controller.closeZoom()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.bold))
                        Text("Grid")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.white.opacity(0.15), in: Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])

                Spacer(minLength: 6)

                Button {
                    controller.infoSheetPhoto = photo
                } label: {
                    VStack(spacing: 1) {
                        Text(photo.formattedDateLine)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let place, !place.isEmpty {
                            HStack(spacing: 3) {
                                Image(systemName: "location.fill")
                                    .font(.system(size: 9))
                                Text(place)
                                    .lineLimit(1)
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.80))
                        } else {
                            Text("Pinch in to return to grid")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.58))
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    if controller.pendingDeleteCount > 0 {
                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            Task {
                                await controller.flushPendingDeletes()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "trash.fill")
                                    .font(.system(size: 10, weight: .bold))
                                Text("\(controller.pendingDeleteCount)/\(controller.deleteBatchThreshold)")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(Color.red.opacity(0.90), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task {
                            await controller.toggleFavorite(for: photo)
                        }
                    } label: {
                        Image(systemName: photo.isFavorite ? "heart.fill" : "heart")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(photo.isFavorite ? Color.pink : .white)
                            .frame(width: 34, height: 34)
                            .background(.white.opacity(0.15), in: Circle())
                    }

                    Button {
                        controller.timelineSheetAnchor = photo
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.white.opacity(0.15), in: Circle())
                    }

                    Button {
                        controller.infoSheetPhoto = photo
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.white.opacity(0.15), in: Circle())
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .frame(maxWidth: 720)
            .padding(.horizontal, 14)
            .padding(.top, 56)

            Spacer()

            // Bottom timeline context strip + dedicated Delete button + Previous/Next paging
            VStack(spacing: 10) {
                InlineTimelineStripView(
                    controller: controller,
                    anchor: photo,
                    selectedID: photo.id,
                    neighbors: controller.activeInlineNeighbors,
                    onSelectNeighbor: { _ in
                        controller.timelineSheetAnchor = photo
                    },
                    onOpenFullTimeline: {
                        controller.timelineSheetAnchor = photo
                    }
                )
                .frame(maxWidth: 680)

                HStack(spacing: 14) {
                    Button {
                        controller.stepZoom(by: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white.opacity(hasPrevious ? 1.0 : 0.35))
                            .frame(width: 46, height: 46)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasPrevious)
                    .keyboardShortcut(.leftArrow, modifiers: [])

                    Button(role: .destructive) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        Task {
                            await controller.deleteZoomedPhoto()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "trash.fill")
                            Text("Delete")
                        }
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.red.opacity(0.92), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.delete, modifiers: [])

                    Button {
                        controller.stepZoom(by: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white.opacity(hasNext ? 1.0 : 0.35))
                            .frame(width: 46, height: 46)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasNext)
                    .keyboardShortcut(.rightArrow, modifiers: [])
                }
                .frame(maxWidth: 460)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .environment(\.colorScheme, .dark)
    }

    /// When at 1.0x zoom: horizontal swipe pages across gallery photos; downward drag returns to grid;
    /// upward swipe opens Photo Info & Location Map.
    private var pageOrDismissDragGesture: some Gesture {
        DragGesture(minimumDistance: 18)
            .onChanged { value in
                guard !isZoomedIn else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                if dy > 0 && abs(dy) > abs(dx) {
                    dragOffset = CGSize(width: dx * 0.25, height: dy)
                } else if abs(dx) > abs(dy) {
                    dragOffset = CGSize(width: dx * 0.55, height: 0)
                }
            }
            .onEnded { value in
                guard !isZoomedIn else { return }
                let dx = value.translation.width
                let dy = value.translation.height

                if dy > 115 && abs(dy) > abs(dx) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    controller.closeZoom()
                    return
                }
                if dy < -90 && abs(dy) > abs(dx) * 1.3 {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                        dragOffset = .zero
                    }
                    controller.infoSheetPhoto = photo
                    return
                }
                if dx < -75 && hasNext {
                    withAnimation(.snappy(duration: 0.18)) {
                        dragOffset = .zero
                        controller.stepZoom(by: 1)
                    }
                    return
                }
                if dx > 75 && hasPrevious {
                    withAnimation(.snappy(duration: 0.18)) {
                        dragOffset = .zero
                        controller.stepZoom(by: -1)
                    }
                    return
                }
                withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                    dragOffset = .zero
                }
            }
    }
}
