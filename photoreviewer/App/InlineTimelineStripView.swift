import SwiftUI

/// Native Apple-Photos-style horizontal filmstrip showing chronological neighbors around the photo
/// so the user can immediately spot bursts, sharper takes, or context in time.
struct InlineTimelineStripView: View {
    @ObservedObject var controller: PhotoReviewController
    let anchor: PhotoItem
    let selectedID: String
    let neighbors: [PhotoItem]
    let onSelectNeighbor: (PhotoItem) -> Void
    let onOpenFullTimeline: () -> Void

    var body: some View {
        if neighbors.count > 1 {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))

                    Text(contextLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    Button(action: onOpenFullTimeline) {
                        HStack(spacing: 4) {
                            Text("Show in Library")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)

                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(neighbors) { item in
                                neighborTile(for: item)
                                    .id(item.id)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 2)
                    }
                    .onAppear {
                        proxy.scrollTo(anchor.id, anchor: .center)
                    }
                    .onChange(of: anchor.id) { _, newID in
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .environment(\.colorScheme, .dark)
        }
    }

    private var contextLabel: String {
        if let burst = TimelineNeighborhood.sameMomentSummary(anchor: anchor, neighbors: neighbors) {
            return "In Time · \(burst)"
        }
        let sameDay = TimelineNeighborhood.sameDayCount(anchor: anchor, neighbors: neighbors)
        if sameDay > 1 {
            return "In Time · \(sameDay) nearby that day"
        }
        return "In Library Timeline"
    }

    @ViewBuilder
    private func neighborTile(for item: PhotoItem) -> some View {
        let isAnchor = item.id == anchor.id
        let isSelected = item.id == selectedID
        let delta = TimelineNeighborhood.relativeDeltaText(from: anchor.creationDate, to: item.creationDate)

        let tileWidth: CGFloat = isSelected ? 54 : 44

        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onSelectNeighbor(item)
        } label: {
            ZStack(alignment: .bottom) {
                CachedPhotoImageView(
                    controller: controller,
                    photoID: item.id,
                    spec: .thumbnail,
                    contentMode: .fill
                )
                .frame(width: tileWidth, height: 54)
                .clipped()

                if !delta.isEmpty {
                    Text(isAnchor ? "Now" : delta)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 2)
                        .frame(width: tileWidth)
                        .background(
                            LinearGradient(
                                colors: [.clear, .black.opacity(0.78)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
            }
            .frame(width: tileWidth, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? (isAnchor ? Color.white : Color.yellow)
                            : (isAnchor ? Color.white.opacity(0.55) : Color.clear),
                        lineWidth: isSelected ? 2.2 : 1.2
                    )
            )
            .animation(.spring(response: 0.22, dampingFraction: 0.82), value: isSelected)
        }
        .buttonStyle(.plain)
    }
}
