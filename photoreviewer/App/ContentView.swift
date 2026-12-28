import Photos
import PhotosUI
import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var controller: PhotoReviewController
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .top) {
            switch controller.authorizationState {
            case .authorized, .limited:
                activeReviewBody
            case .notDetermined:
                permissionPromptView(isDenied: false)
            case .denied:
                permissionPromptView(isDenied: true)
            }

            if controller.authorizationState.canReadPhotos && controller.zoomedPhoto == nil {
                topModeSwitcherBar
            }

            if let message = controller.statusBannerMessage {
                Text(message)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.78), in: Capsule())
                    .padding(.top, 108)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(30)
            }
        }
        .animation(.snappy(duration: 0.2), value: controller.statusBannerMessage)
        .task {
            await controller.bootIfNeeded()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task {
                    await controller.refreshAuthorizationOnForeground()
                }
            }
        }
        .sheet(item: $controller.timelineSheetAnchor) { anchor in
            LibraryTimelineSheet(
                controller: controller,
                locationResolver: controller.locationResolver,
                anchor: anchor
            )
        }
        .sheet(item: $controller.infoSheetPhoto) { photo in
            PhotoInfoSheet(
                controller: controller,
                locationResolver: controller.locationResolver,
                photo: photo,
                onOpenTimeline: {
                    controller.timelineSheetAnchor = photo
                }
            )
        }
    }

    @ViewBuilder
    private var activeReviewBody: some View {
        switch controller.mode {
        case .swipe:
            SwipeReviewView(
                controller: controller,
                locationResolver: controller.locationResolver
            )
        case .gallery:
            GalleryReviewView(
                controller: controller,
                locationResolver: controller.locationResolver
            )
        }
    }

    // MARK: - Top Mode Bar (Swipe | Gallery)

    private var topModeSwitcherBar: some View {
        let onDarkCanvas = (controller.mode == .swipe)

        return HStack(spacing: 10) {
            // Mode Picker Pill
            HStack(spacing: 2) {
                ForEach(ReviewMode.allCases) { item in
                    let isActive = (controller.mode == item)
                    Button {
                        guard controller.mode != item else { return }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.2)) {
                            controller.mode = item
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: item.symbolName)
                                .font(.system(size: 12, weight: .semibold))
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(
                            onDarkCanvas
                                ? (isActive ? Color.black : Color.white.opacity(0.90))
                                : (isActive ? Color(.systemBackground) : Color.primary.opacity(0.82))
                        )
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .background(
                            isActive
                                ? (onDarkCanvas ? Color.white : Color.primary)
                                : Color.clear,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background {
                if onDarkCanvas {
                    Capsule()
                        .fill(.black.opacity(0.42))
                        .background(.ultraThinMaterial, in: Capsule())
                        .environment(\.colorScheme, .dark)
                } else {
                    Capsule()
                        .fill(.regularMaterial)
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8))
                        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                }
            }

            Spacer()

            if controller.authorizationState == .limited {
                Button {
                    presentLimitedLibraryPicker()
                } label: {
                    Label("More", systemImage: "plus.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(onDarkCanvas ? .white : .primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background {
                            if onDarkCanvas {
                                Capsule().fill(.black.opacity(0.42)).background(.ultraThinMaterial, in: Capsule())
                            } else {
                                Capsule().fill(.regularMaterial)
                                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8))
                            }
                        }
                }
                .buttonStyle(.plain)
            }

            if controller.pendingDeleteCount > 0 {
                HStack(spacing: 4) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.2)) {
                            controller.undoLastPendingDelete()
                        }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(.white.opacity(0.20), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Undo Last Queued Delete")

                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        Task {
                            await controller.flushPendingDeletes()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "trash.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text("\(controller.pendingDeleteCount)/\(controller.deleteBatchThreshold)")
                                .font(.caption.weight(.bold).monospacedDigit())
                        }
                        .foregroundStyle(.white)
                        .padding(.leading, 4)
                        .padding(.trailing, 8)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Delete \(controller.pendingDeleteCount) Queued Photos Now")
                }
                .padding(.leading, 3)
                .background(Color.red.opacity(0.90), in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            } else if controller.deletedSessionCount > 0 || controller.effectiveLibraryCount > 0 {
                HStack(spacing: 8) {
                    if controller.deletedSessionCount > 0 {
                        Label("\(controller.deletedSessionCount)", systemImage: "trash")
                            .foregroundStyle(onDarkCanvas ? Color(red: 1.0, green: 0.52, blue: 0.48) : Color.red)
                    }
                    if controller.effectiveLibraryCount > 0 {
                        Text(controller.effectiveLibraryCount.formatted())
                            .foregroundStyle(onDarkCanvas ? .white.opacity(0.88) : .primary.opacity(0.82))
                    }
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background {
                    if onDarkCanvas {
                        Capsule()
                            .fill(.black.opacity(0.42))
                            .background(.ultraThinMaterial, in: Capsule())
                            .environment(\.colorScheme, .dark)
                    } else {
                        Capsule()
                            .fill(.regularMaterial)
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8))
                            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                    }
                }
            }
        }
        .frame(maxWidth: 720)
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .zIndex(20)
    }

    // MARK: - Authorization Onboarding / Settings Prompt

    @ViewBuilder
    private func permissionPromptView(isDenied: Bool) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.08, blue: 0.14),
                    Color(red: 0.03, green: 0.03, blue: 0.06),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 22) {
                ZStack {
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .fill(.white.opacity(0.09))
                        .frame(width: 92, height: 92)
                    Image(systemName: "photo.stack.fill")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 8) {
                    Text("Photo Reviewer")
                        .font(.title.weight(.bold))
                        .foregroundStyle(.white)

                    Text(
                        isDenied
                            ? "Photo Library access is turned off. Enable Full Access in Settings to review random photos and move unwanted shots to Recently Deleted."
                            : "Quickly review random photos whenever you have a spare moment. Swipe left or multi-select in the grid to send unwanted photos straight to Recently Deleted."
                    )
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                }

                if isDenied {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Open Settings", systemImage: "gear")
                            .font(.headline)
                            .foregroundStyle(.black)
                            .padding(.horizontal, 26)
                            .padding(.vertical, 14)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        Task {
                            await controller.requestPhotoAccess()
                        }
                    } label: {
                        Label("Allow Photo Access", systemImage: "photo.on.rectangle.angled")
                            .font(.headline)
                            .foregroundStyle(.black)
                            .padding(.horizontal, 26)
                            .padding(.vertical, 14)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(28)
        }
    }

    private func presentLimitedLibraryPicker() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first,
              let rootVC = scene.windows.first(where: \.isKeyWindow)?.rootViewController else {
            return
        }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: rootVC)
    }
}
