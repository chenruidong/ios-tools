import MapKit
import SwiftUI

/// Native Apple-Photos-style Info & Map inspector (`ⓘ` button or swipe-up).
struct PhotoInfoSheet: View {
    @ObservedObject var controller: PhotoReviewController
    @ObservedObject var locationResolver: LocationResolver
    let photo: PhotoItem
    let onOpenTimeline: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var exif = PhotoExifSummary()
    @State private var isLoadingExif = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(photo.formattedDayTitle)
                            .font(.headline)
                        Text(photo.formattedDateLine)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        if !photo.activeBadgeLabels.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(photo.activeBadgeLabels, id: \.label) { badge in
                                    Label(badge.label, systemImage: badge.symbol)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color(.tertiarySystemFill), in: Capsule())
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                    .padding(.vertical, 4)

                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            onOpenTimeline()
                        }
                    } label: {
                        Label("Show in Library Timeline", systemImage: "clock.arrow.circlepath")
                            .fontWeight(.medium)
                    }
                }

                Section("Camera & File") {
                    if let cameraLine = exif.cameraHeadline {
                        LabeledContent("Device", value: cameraLine)
                    }
                    if let exposureLine = exif.exposureHeadline {
                        LabeledContent("Settings", value: exposureLine)
                    }
                    LabeledContent(
                        "Resolution",
                        value: [photo.megapixelsText, photo.dimensionsText]
                            .compactMap { $0 }
                            .joined(separator: " · ")
                    )
                    if let fileLine = exif.fileHeadline {
                        LabeledContent("File", value: fileLine)
                    } else if isLoadingExif {
                        HStack {
                            Text("Reading EXIF…")
                                .foregroundStyle(.secondary)
                            Spacer()
                            ProgressView()
                        }
                    }
                }

                if let coord = photo.coordinate {
                    Section("Location") {
                        let region = MKCoordinateRegion(
                            center: coord.clCoordinate,
                            span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
                        )
                        Map(initialPosition: .region(region), interactionModes: [.pan, .zoom]) {
                            Marker(
                                locationResolver.placeName(for: coord) ?? "Photo Location",
                                coordinate: coord.clCoordinate
                            )
                        }
                        .frame(height: 195)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))

                        if let place = locationResolver.placeName(for: coord), !place.isEmpty {
                            LabeledContent("Place", value: place)
                        }
                        LabeledContent("Coordinates", value: coord.formattedCoordinates)

                        Button {
                            let mapItem = MKMapItem(placemark: MKPlacemark(coordinate: coord.clCoordinate))
                            mapItem.name = locationResolver.placeName(for: coord) ?? photo.formattedDateLine
                            mapItem.openInMaps()
                        } label: {
                            Label("Open in Apple Maps", systemImage: "map.fill")
                        }
                    }
                } else {
                    Section("Location") {
                        Text("No GPS location recorded for this photo")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Photo Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .task(id: photo.id) {
                locationResolver.resolveIfNeeded(photo.coordinate)
                isLoadingExif = true
                exif = await controller.backend.fetchExifSummary(for: photo.id)
                isLoadingExif = false
            }
        }
        .presentationDetents([.medium, .large])
    }
}
