import SwiftUI
import UIKit

private struct GalleryCellFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

/// Mode 2: Random multi-photo grid for iPhone & iPad.
/// Supports direct multi-select (tap or drag across cells) + one-tap Delete,
/// OR tapping any photo to open full-screen Zoomed-In mode (Delete button + pinch-in back to grid).
struct GalleryReviewView: View {
    @ObservedObject var controller: PhotoReviewController
    @ObservedObject var locationResolver: LocationResolver

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var compactColumns: Int = 3
    @State private var regularColumns: Int = 5
    @State private var cellFrames: [String: CGRect] = [:]
    @State private var dragPaintTargetState: Bool?
    @State private var dragVisitedIDs: Set<String> = []
    @State private var lastPinchThresholdScale: CGFloat = 1.0

    private var activeColumnCount: Int {
        horizontalSizeClass == .regular ? regularColumns : compactColumns
    }

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 2), count: activeColumnCount)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color(.systemBackground).ignoresSafeArea()

            if controller.galleryPhotos.isEmpty && (controller.isPreparingLibrary || controller.isApplyingFilter) {
                ProgressView(controller.isApplyingFilter ? "Applying Filter…" : "Loading Random Gallery…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if controller.galleryPhotos.isEmpty {
                let isFiltered = !controller.activeFilter.isUnfiltered
                VStack(spacing: 12) {
                    Image(systemName: isFiltered ? "line.3.horizontal.decrease.circle" : "square.grid.3x3")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(isFiltered ? "No Matching Photos" : "No Photos in Library")
                        .font(.title3.weight(.semibold))
                    if isFiltered {
                        Text("No photos match \"\(controller.activeFilterSummary)\".")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 36)

                        HStack(spacing: 10) {
                            Button {
                                Task {
                                    await controller.resetFilter()
                                }
                            } label: {
                                Text("Show All Photos")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                                    .background(Color.accentColor, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    controller.mode = .configure
                                }
                            } label: {
                                Label("Configure", systemImage: "slider.horizontal.3")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                                    .background(Color(.secondarySystemFill), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        galleryActionHeader
                            .padding(.horizontal, 14)
                            .padding(.top, 58)

                        LazyVGrid(columns: gridColumns, spacing: 2) {
                            ForEach(controller.galleryPhotos) { item in
                                galleryTile(for: item)
                                    .onAppear {
                                        controller.loadMoreGalleryPhotosIfNeeded(appearingItem: item)
                                    }
                            }
                        }
                    }
                    .padding(.bottom, controller.isSelecting ? 96 : 24)
                }
                .coordinateSpace(name: "GalleryGridSpace")
                .onPreferenceChange(GalleryCellFramePreferenceKey.self) { updated in
                    cellFrames = updated
                }
                .simultaneousGesture(
                    controller.isSelecting ? dragPaintSelectionGesture : nil
                )
                .simultaneousGesture(gridColumnPinchGesture)
            }

            if controller.isSelecting {
                multiSelectActionBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Full-screen Zoomed-In Photo Overlay (pinch inward <1x returns smoothly to grid)
            if let zoomed = controller.zoomedPhoto {
                GalleryZoomView(
                    controller: controller,
                    locationResolver: locationResolver,
                    photo: zoomed
                )
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .zIndex(10)
            }
        }
        .animation(.snappy(duration: 0.22), value: controller.zoomedPhoto?.id != nil)
    }

    // MARK: - Header Controls

    private var galleryActionHeader: some View {
        HStack(spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.2)) {
                    controller.shuffleRandomPhotos()
                }
            } label: {
                Label("Shuffle", systemImage: "shuffle")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color(.secondarySystemFill), in: Capsule())
            }
            .buttonStyle(.plain)

            // Column density adjustment for both iPhone & iPad
            HStack(spacing: 0) {
                Button {
                    stepColumns(by: 1) // denser (more columns, smaller tiles)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .disabled(!canIncreaseColumns)

                Divider().frame(height: 16)

                Button {
                    stepColumns(by: -1) // larger tiles (fewer columns)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .disabled(!canDecreaseColumns)
            }
            .background(Color(.secondarySystemFill), in: Capsule())
            .buttonStyle(.plain)

            Spacer()

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.2)) {
                    if controller.isSelecting {
                        controller.clearGallerySelection()
                    } else {
                        controller.isSelecting = true
                    }
                }
            } label: {
                Text(controller.isSelecting ? "Done" : "Select")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(controller.isSelecting ? .white : .primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        controller.isSelecting ? Color.accentColor : Color(.secondarySystemFill),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Grid Tile

    @ViewBuilder
    private func galleryTile(for item: PhotoItem) -> some View {
        let isSelected = controller.selectedIDs.contains(item.id)

        GeometryReader { geo in
            ZStack {
                CachedPhotoImageView(
                    controller: controller,
                    photoID: item.id,
                    spec: .thumbnail,
                    contentMode: .fill
                )
                .frame(width: geo.size.width, height: geo.size.width)
                .clipped()

                // Subtle native metadata badges & selection checkmark
                VStack {
                    HStack(spacing: 4) {
                        if item.isLivePhoto {
                            Image(systemName: "livephoto")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.55), radius: 2)
                        }
                        if item.isScreenshot {
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.55), radius: 2)
                        }
                        Spacer()
                        if controller.isSelecting {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 22, weight: .semibold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(
                                    isSelected ? .white : .white.opacity(0.92),
                                    isSelected ? Color.accentColor : .black.opacity(0.35)
                                )
                        }
                    }
                    .padding(6)

                    Spacer()

                    if item.isFavorite {
                        HStack {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.6), radius: 2)
                            Spacer()
                        }
                        .padding(6)
                    }
                }

                if isSelected {
                    Color.white.opacity(0.18)
                    Rectangle()
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
            .contentShape(Rectangle())
            .background(
                GeometryReader { frameProxy in
                    Color.clear.preference(
                        key: GalleryCellFramePreferenceKey.self,
                        value: [item.id: frameProxy.frame(in: .named("GalleryGridSpace"))]
                    )
                }
            )
            .onTapGesture {
                if controller.isSelecting {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    controller.toggleGallerySelection(for: item)
                } else {
                    controller.openZoom(for: item)
                }
            }
            .onLongPressGesture(minimumDuration: 0.28) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withAnimation(.snappy(duration: 0.18)) {
                    if !controller.isSelecting {
                        controller.isSelecting = true
                    }
                    controller.toggleGallerySelection(for: item)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    // MARK: - Multi-Select Floating Bar (Zero Extra Confirmation Delete)

    private var multiSelectActionBar: some View {
        let count = controller.selectedIDs.count

        return HStack(spacing: 12) {
            if count > 0 {
                Button("Deselect") {
                    controller.selectedIDs.removeAll()
                }
                .font(.subheadline.weight(.medium))
            } else {
                Text("Tap or drag to select")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(role: .destructive) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                Task {
                    await controller.deleteSelectedGalleryPhotos()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash.fill")
                    Text(count > 0 ? "Delete (\(count))" : "Delete")
                }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(count > 0 ? Color.red : Color.gray.opacity(0.45), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(count == 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
        .frame(maxWidth: 520)
        .padding(.horizontal, 18)
        .padding(.bottom, 12)
    }

    // MARK: - Drag-Paint Multi-Select & Pinch Column Density

    private var dragPaintSelectionGesture: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .named("GalleryGridSpace"))
            .onChanged { value in
                // Only engage paint-select on predominantly horizontal starts so vertical scroll remains natural
                if dragPaintTargetState == nil {
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                }
                guard let hitID = cellFrames.first(where: { $0.value.contains(value.location) })?.key else {
                    return
                }
                guard dragVisitedIDs.insert(hitID).inserted else { return }
                let targetState: Bool
                if let established = dragPaintTargetState {
                    targetState = established
                } else {
                    let next = !controller.selectedIDs.contains(hitID)
                    dragPaintTargetState = next
                    targetState = next
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.65)
                controller.setGallerySelection(targetState, for: hitID)
            }
            .onEnded { _ in
                dragPaintTargetState = nil
                dragVisitedIDs.removeAll()
            }
    }

    private var gridColumnPinchGesture: some Gesture {
        MagnificationGesture()
            .onChanged { scale in
                let ratio = scale / lastPinchThresholdScale
                if ratio > 1.32 && canDecreaseColumns {
                    lastPinchThresholdScale = scale
                    stepColumns(by: -1)
                } else if ratio < 0.74 && canIncreaseColumns {
                    lastPinchThresholdScale = scale
                    stepColumns(by: 1)
                }
            }
            .onEnded { _ in
                lastPinchThresholdScale = 1.0
            }
    }

    private var minColumns: Int { horizontalSizeClass == .regular ? 3 : 2 }
    private var maxColumns: Int { horizontalSizeClass == .regular ? 8 : 5 }
    private var canDecreaseColumns: Bool { activeColumnCount > minColumns }
    private var canIncreaseColumns: Bool { activeColumnCount < maxColumns }

    private func stepColumns(by delta: Int) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.22)) {
            if horizontalSizeClass == .regular {
                regularColumns = min(maxColumns, max(minColumns, regularColumns + delta))
            } else {
                compactColumns = min(maxColumns, max(minColumns, compactColumns + delta))
            }
        }
    }
}
