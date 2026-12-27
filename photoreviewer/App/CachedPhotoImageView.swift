import SwiftUI
import UIKit

/// Fast cached image view backed by PhotoReviewController's 3-tier cache.
/// Renders synchronously on frame 0 whenever the thumbnail or preview is already warm in memory.
struct CachedPhotoImageView: View {
    @ObservedObject var controller: PhotoReviewController
    let photoID: String
    let spec: PhotoImageSpec
    var contentMode: ContentMode = .fill

    @State private var loadedImage: UIImage?
    @State private var loadedID: String?
    @State private var activeRequestID: Int32?

    private var preferredTier: CachedImageTier {
        spec == .thumbnail ? .thumbnail : .preview
    }

    var body: some View {
        let immediate = (loadedID == photoID ? loadedImage : nil)
            ?? controller.immediateImage(for: photoID, tier: preferredTier)?.image

        ZStack {
            if let uiImage = immediate {
                Image(uiImage: uiImage)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Rectangle()
                    .fill(Color(white: 0.14))
            }
        }
        .onAppear {
            startLoadIfNeeded()
        }
        .onChange(of: photoID) { _, _ in
            cancelInFlight()
            loadedImage = nil
            loadedID = nil
            startLoadIfNeeded()
        }
        .onDisappear {
            cancelInFlight()
        }
    }

    private func startLoadIfNeeded() {
        let targetID = photoID
        if let hit = controller.immediateImage(for: targetID, tier: preferredTier), hit.isFullTier {
            loadedImage = hit.image
            loadedID = targetID
            return
        }

        cancelInFlight()
        activeRequestID = controller.loadImage(for: targetID, spec: spec) { image, _ in
            guard targetID == photoID else { return }
            loadedImage = image
            loadedID = targetID
        }
    }

    private func cancelInFlight() {
        if let requestID = activeRequestID {
            controller.backend.cancelImageRequest(requestID)
            activeRequestID = nil
        }
    }
}
