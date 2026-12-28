import SwiftUI

/// Full chronological "Show in Library" context view anchored around the current photo's timestamp,
/// allowing the user to inspect surrounding moments/bursts in time and delete duplicates directly.
struct LibraryTimelineSheet: View {
    @ObservedObject var controller: PhotoReviewController
    @ObservedObject var locationResolver: LocationResolver
    let anchor: PhotoItem
    @Environment(\.dismiss) private var dismiss

    @State private var radius: Int = 45
    @State private var timelineItems: [PhotoItem] = []
    @State private var focusedPhoto: PhotoItem?
    @State private var isSelecting: Bool = false
    @State private var selectedIDs: Set<String> = []
    @State private var isFocusedZoomed: Bool = false

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var columns: [GridItem] {
        let count = (horizontalSizeClass == .regular) ? 5 : 3
        return Array(repeating: GridItem(.flexible(), spacing: 3), count: count)
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
                            if canExpandRange {
                                Button {
                                    radius = min(300, radius + 60)
                                    reloadTimeline()
                                } label: {
                                    Label("Load Earlier & Later Photos", systemImage: "arrow.up.and.down.circle")
                                        .font(.subheadline.weight(.medium))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                                }
                                .padding(.horizontal, 16)
                                .padding(.top, 8)
                            }

                            ForEach(TimelineNeighborhood.groupByDay(timelineItems)) { group in
                                Section {
                                    LazyVGrid(columns: columns, spacing: 3) {
                                        ForEach(group.items) { item in
                                            timelineCell(for: item)
                                                .id(item.id)
                                        }
                                    }
                                } header: {
                                    daySectionHeader(for: group)
                                }
                            }
                        }
                        .padding(.bottom, isSelecting ? 88 : 24)
                    }
                    .onAppear {
                        reloadTimeline()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            proxy.scrollTo(anchor.id, anchor: .center)
                        }
                    }
                }

                if isSelecting && !selectedIDs.isEmpty {
                    selectionDeleteBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .background(Color(.systemBackground))
            .navigationTitle("In Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isSelecting ? "Cancel" : "Select") {
                        withAnimation(.snappy(duration: 0.2)) {
                            isSelecting.toggle()
                            if !isSelecting {
                                selectedIDs.removeAll()
                            }
                        }
                    }
                }
            }
            .fullScreenCover(item: $focusedPhoto) { item in
                timelinePhotoDetail(for: item)
            }
        }
    }

    private var canExpandRange: Bool {
        controller.unfilteredLibraryCount > timelineItems.count && radius < 300
    }

    private func reloadTimeline() {
        let fetched = controller.timelineWindow(around: anchor, radius: radius)
        timelineItems = fetched
        locationResolver.resolveBatch(fetched.compactMap(\.coordinate))
    }

    @ViewBuilder
    private func daySectionHeader(for group: TimelineDayGroup) -> some View {
        let firstCoord = group.items.compactMap(\.coordinate).first
        let place = locationResolver.placeName(for: firstCoord)

        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title)
                    .font(.subheadline.weight(.bold))
                if let place, !place.isEmpty {
                    Text(place)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text("\(group.items.count) \(group.items.count == 1 ? "photo" : "photos")")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    @ViewBuilder
    private func timelineCell(for item: PhotoItem) -> some View {
        let isAnchor = item.id == anchor.id
        let isSelected = selectedIDs.contains(item.id)
        let delta = TimelineNeighborhood.relativeDeltaText(from: anchor.creationDate, to: item.creationDate)

        Button {
            if isSelecting {
                if isSelected {
                    selectedIDs.remove(item.id)
                } else {
                    selectedIDs.insert(item.id)
                }
            } else {
                focusedPhoto = item
            }
        } label: {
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

                    // Top badges & selection ring
                    VStack {
                        HStack {
                            if isAnchor {
                                Text("Reviewing")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.yellow, in: Capsule())
                            } else if !delta.isEmpty {
                                Text(delta)
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.black.opacity(0.52), in: Capsule())
                            }
                            Spacer()
                            if isSelecting {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 21, weight: .semibold))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(isSelected ? .white : .white.opacity(0.9), isSelected ? Color.accentColor : .black.opacity(0.35))
                            }
                        }
                        .padding(6)

                        Spacer()

                        HStack(spacing: 4) {
                            Text(item.formattedTimeOnly)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.92))
                            Spacer()
                            if item.isFavorite {
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            LinearGradient(
                                colors: [.clear, .black.opacity(0.65)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                }
                .overlay {
                    if isSelected {
                        Color.black.opacity(0.22)
                    }
                }
                .overlay {
                    if isAnchor {
                        Rectangle()
                            .strokeBorder(Color.yellow, lineWidth: 3)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
        }
        .buttonStyle(.plain)
    }

    private var selectionDeleteBar: some View {
        HStack {
            Text("\(selectedIDs.count) Selected")
                .font(.subheadline.weight(.semibold))

            Spacer()

            Button(role: .destructive) {
                let toDelete = timelineItems.filter { selectedIDs.contains($0.id) }
                Task {
                    await controller.deletePhotosDirectly(toDelete, origin: .timelineNeighbor)
                    selectedIDs.removeAll()
                    isSelecting = false
                    reloadTimeline()
                }
            } label: {
                Label("Delete (\(selectedIDs.count))", systemImage: "trash.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.red, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private func timelinePhotoDetail(for item: PhotoItem) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ZoomablePhotoView(
                controller: controller,
                item: item,
                allowPinchToCollapse: true,
                isZoomedIn: $isFocusedZoomed,
                onPinchCollapse: {
                    focusedPhoto = nil
                }
            )
            .ignoresSafeArea()

            VStack {
                HStack {
                    Button {
                        focusedPhoto = nil
                    } label: {
                        Label("Timeline", systemImage: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                    }

                    Spacer()

                    VStack(spacing: 1) {
                        Text(item.formattedDateLine)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                        if let place = locationResolver.placeName(for: item.coordinate) {
                            Text(place)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }

                    Spacer()

                    Color.clear.frame(width: 82, height: 32)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer()

                HStack {
                    Spacer()
                    Button(role: .destructive) {
                        Task {
                            await controller.deletePhotosDirectly([item], origin: .timelineNeighbor)
                            focusedPhoto = nil
                            reloadTimeline()
                        }
                    } label: {
                        Label("Delete", systemImage: "trash.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background(Color.red.opacity(0.92), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.bottom, 18)
            }
            .environment(\.colorScheme, .dark)
        }
    }
}
