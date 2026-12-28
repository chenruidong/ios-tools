import SwiftUI
import UIKit

/// Mode 1: Single-photo full-screen review deck.
/// Swipe Left = Delete directly to Apple Photos Recently Deleted (no extra confirmation).
/// Swipe Right = Keep / Save (no library action, move to next pre-cached random photo).
struct SwipeReviewView: View {
    @ObservedObject var controller: PhotoReviewController
    @ObservedObject var locationResolver: LocationResolver

    @State private var dragOffset: CGSize = .zero
    @State private var isZoomedIn: Bool = false
    @State private var isAnimatingCommit: Bool = false
    @State private var showChrome: Bool = true

    private let commitThreshold: CGFloat = 102

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                if let activeAnchor = controller.currentSwipePhoto,
                   let displayed = controller.displayedSwipePhoto {
                    // Back layer: Next random photo pre-rendered underneath for zero-flash 120fps transition
                    if let next = controller.nextSwipePhoto,
                       controller.inspectedTimelineNeighbor == nil {
                        let progress = min(1.0, abs(dragOffset.width) / commitThreshold)
                        CachedPhotoImageView(
                            controller: controller,
                            photoID: next.id,
                            spec: .screenPreview,
                            contentMode: .fit
                        )
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(0.95 + 0.05 * progress)
                        .opacity(0.32 + 0.68 * progress)
                        .allowsHitTesting(false)
                    }

                    // Front layer: Native zoomable photo canvas (HDR + Live Photo + double-tap/pinch zoom)
                    ZoomablePhotoView(
                        controller: controller,
                        item: displayed,
                        allowPinchToCollapse: false,
                        isZoomedIn: $isZoomedIn,
                        onSingleTap: {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                showChrome.toggle()
                            }
                        }
                    )
                    .id(displayed.id)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .offset(x: dragOffset.width, y: dragOffset.height)
                    .rotationEffect(.degrees(Double(dragOffset.width / 32.0)))
                    .overlay(alignment: .topLeading) {
                        if dragOffset.width > 24 {
                            swipeStamp(
                                label: "KEEP",
                                symbol: "checkmark.circle.fill",
                                color: .green,
                                progress: min(1.0, (dragOffset.width - 20) / 90)
                            )
                            .padding(.leading, 26)
                            .padding(.top, 118)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if dragOffset.width < -24 {
                            swipeStamp(
                                label: "DELETE",
                                symbol: "trash.fill",
                                color: .red,
                                progress: min(1.0, (-dragOffset.width - 20) / 90)
                            )
                            .padding(.trailing, 26)
                            .padding(.top, 118)
                        }
                    }
                    .simultaneousGesture(swipeDecisionGesture(in: geo.size))

                    if showChrome {
                        chromeOverlay(anchor: activeAnchor, displayed: displayed)
                            .transition(.opacity)
                    }
                } else if controller.isPreparingLibrary || controller.isApplyingFilter {
                    ProgressView(controller.isApplyingFilter ? "Applying Filter…" : "Loading Photo Library…")
                        .tint(.white)
                        .foregroundStyle(.white.opacity(0.8))
                } else {
                    emptyLibraryState
                }
            }
        }
        .onChange(of: controller.currentSwipePhoto?.id) { _, _ in
            dragOffset = .zero
            isZoomedIn = false
        }
    }

    // MARK: - Native Metadata & Controls Chrome

    @ViewBuilder
    private func chromeOverlay(anchor: PhotoItem, displayed: PhotoItem) -> some View {
        let isInspectingNeighbor = (displayed.id != anchor.id)
        let place = locationResolver.placeName(for: displayed.coordinate)

        VStack(spacing: 0) {
            // Top metadata bar (below ContentView's mode switcher)
            VStack(spacing: 6) {
                HStack(alignment: .center, spacing: 10) {
                    Button {
                        controller.infoSheetPhoto = displayed
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(displayed.formattedDateLine)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)

                                ForEach(displayed.activeBadgeLabels.prefix(2), id: \.label) { badge in
                                    Text(badge.label)
                                        .font(.system(size: 10, weight: .bold, design: .rounded))
                                        .foregroundStyle(.white.opacity(0.92))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(.white.opacity(0.18), in: Capsule())
                                }
                            }

                            if let place, !place.isEmpty {
                                HStack(spacing: 3) {
                                    Image(systemName: "location.fill")
                                        .font(.system(size: 10))
                                    Text(place)
                                        .lineLimit(1)
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.82))
                            } else if let coord = displayed.coordinate {
                                HStack(spacing: 3) {
                                    Image(systemName: "location")
                                        .font(.system(size: 10))
                                    Text(coord.formattedCoordinates)
                                        .lineLimit(1)
                                }
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.70))
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 8)

                    HStack(spacing: 8) {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            Task {
                                await controller.toggleFavorite(for: displayed)
                            }
                        } label: {
                            Image(systemName: displayed.isFavorite ? "heart.fill" : "heart")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(displayed.isFavorite ? Color.pink : .white)
                                .frame(width: 36, height: 36)
                                .background(.white.opacity(0.14), in: Circle())
                        }
                        .accessibilityLabel(displayed.isFavorite ? "Unfavorite" : "Favorite")

                        Button {
                            controller.timelineSheetAnchor = displayed
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(.white.opacity(0.14), in: Circle())
                        }
                        .accessibilityLabel("Show in Library Timeline")

                        Button {
                            controller.infoSheetPhoto = displayed
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(.white.opacity(0.14), in: Circle())
                        }
                        .accessibilityLabel("Photo Info and Location")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .frame(maxWidth: 680)

                if isInspectingNeighbor {
                    let delta = TimelineNeighborhood.relativeDeltaText(
                        from: anchor.creationDate,
                        to: displayed.creationDate
                    )
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            controller.inspectedTimelineNeighbor = nil
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                            Text("Viewing neighbor (\(delta)) · Tap to return to random card")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.yellow, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 58)

            Spacer()

            // Bottom timeline context strip + ergonomic Delete / Shuffle / Keep buttons
            VStack(spacing: 10) {
                InlineTimelineStripView(
                    controller: controller,
                    anchor: anchor,
                    selectedID: displayed.id,
                    neighbors: controller.activeInlineNeighbors,
                    onSelectNeighbor: { tapped in
                        withAnimation(.snappy(duration: 0.18)) {
                            if tapped.id == anchor.id {
                                controller.inspectedTimelineNeighbor = nil
                            } else {
                                controller.inspectedTimelineNeighbor = tapped
                                locationResolver.resolveIfNeeded(tapped.coordinate)
                            }
                        }
                    },
                    onOpenFullTimeline: {
                        controller.timelineSheetAnchor = displayed
                    }
                )
                .frame(maxWidth: 680)

                HStack(spacing: 14) {
                    Button {
                        triggerAnimatedSwipe(delete: true, containerWidth: 420)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "trash.fill")
                            Text(isInspectingNeighbor ? "Delete Neighbor" : "Delete")
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.red.opacity(0.88), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.leftArrow, modifiers: [])

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.22)) {
                            controller.shuffleRandomPhotos()
                        }
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Shuffle Random Photos")
                    .keyboardShortcut("r", modifiers: [])

                    Button {
                        if isInspectingNeighbor {
                            withAnimation(.snappy(duration: 0.18)) {
                                controller.inspectedTimelineNeighbor = nil
                            }
                        } else {
                            triggerAnimatedSwipe(delete: false, containerWidth: 420)
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Text(isInspectingNeighbor ? "Back" : "Keep")
                            Image(systemName: isInspectingNeighbor ? "arrow.uturn.backward" : "checkmark")
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.green.opacity(0.82), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.rightArrow, modifiers: [])
                }
                .frame(maxWidth: 520)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Swipe Gesture & Commit Animation

    private func swipeDecisionGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .local)
            .onChanged { value in
                guard !isZoomedIn, !isAnimatingCommit else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                // Only capture horizontal drags so vertical swipe-up can open Info cleanly
                if abs(dx) > abs(dy) * 0.65 {
                    dragOffset = CGSize(width: dx, height: dy * 0.20)
                }
            }
            .onEnded { value in
                guard !isZoomedIn, !isAnimatingCommit else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                let predictedX = value.predictedEndTranslation.width

                // Swipe up opens native Photo Info & Location Map sheet (just like Apple Photos)
                if dy < -80 && abs(dy) > abs(dx) * 1.35 {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                        dragOffset = .zero
                    }
                    if let displayed = controller.displayedSwipePhoto {
                        controller.infoSheetPhoto = displayed
                    }
                    return
                }

                if dx < -commitThreshold || predictedX < -240 {
                    triggerAnimatedSwipe(delete: true, containerWidth: size.width)
                } else if dx > commitThreshold || predictedX > 240 {
                    if controller.inspectedTimelineNeighbor != nil {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                            dragOffset = .zero
                            controller.inspectedTimelineNeighbor = nil
                        }
                    } else {
                        triggerAnimatedSwipe(delete: false, containerWidth: size.width)
                    }
                } else {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.80)) {
                        dragOffset = .zero
                    }
                }
            }
    }

    private func triggerAnimatedSwipe(delete: Bool, containerWidth: CGFloat) {
        guard !isAnimatingCommit, controller.displayedSwipePhoto != nil else { return }
        isAnimatingCommit = true
        UIImpactFeedbackGenerator(style: delete ? .medium : .light).impactOccurred()

        let flyDistance = max(420, containerWidth * 1.2)
        withAnimation(.easeIn(duration: 0.16)) {
            dragOffset = CGSize(width: delete ? -flyDistance : flyDistance, height: 18)
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 155_000_000)
            dragOffset = .zero
            isAnimatingCommit = false
            if delete {
                await controller.deleteCurrentSwipePhoto()
            } else {
                controller.keepCurrentSwipePhoto()
            }
        }
    }

    @ViewBuilder
    private func swipeStamp(label: String, symbol: String, color: Color, progress: CGFloat) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(label)
        }
        .font(.headline.weight(.heavy))
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(color.opacity(0.90), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.45), lineWidth: 1.5))
        .scaleEffect(0.85 + 0.20 * progress)
        .opacity(Double(min(1.0, max(0.0, progress))))
        .allowsHitTesting(false)
    }

    private var emptyLibraryState: some View {
        let isFiltered = !controller.activeFilter.isUnfiltered

        return VStack(spacing: 14) {
            Image(systemName: isFiltered ? "line.3.horizontal.decrease.circle" : "photo.on.rectangle.angled")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(.white.opacity(0.6))
            Text(isFiltered ? "No Matching Photos" : "No Photos to Review")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            Text(
                isFiltered
                    ? "No photos match \"\(controller.activeFilterSummary)\"."
                    : "Your photo library currently has no images available."
            )
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.65))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 36)

            if isFiltered {
                HStack(spacing: 10) {
                    Button {
                        Task {
                            await controller.resetFilter()
                        }
                    } label: {
                        Text("Show All Photos")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            controller.mode = .configure
                        }
                    } label: {
                        Label("Configure", systemImage: "slider.horizontal.3")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.white.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
        }
    }
}
