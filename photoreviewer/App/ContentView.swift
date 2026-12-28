import Photos
import PhotosUI
import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var controller: PhotoReviewController
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var customBatchInput: String = ""
    @State private var lastReviewMode: ReviewMode = .swipe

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
        .onChange(of: controller.mode) { _, newMode in
            if newMode == .swipe || newMode == .gallery {
                lastReviewMode = newMode
            }
        }
        .onChange(of: controller.isPresentingCustomBatchAlert) { _, isPresented in
            if isPresented {
                customBatchInput = "\(controller.deleteBatchThreshold)"
            }
        }
        .alert("Photos per Delete Prompt", isPresented: $controller.isPresentingCustomBatchAlert) {
            TextField("Batch size (1–500)", text: $customBatchInput)
                .keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let digits = customBatchInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsed = Int(digits), parsed >= 1 {
                    Task {
                        await controller.setDeleteBatchThreshold(parsed)
                    }
                }
            }
        } message: {
            Text("Choose how many swipe or zoomed-in delete decisions to queue before showing a single Apple Photos confirmation (1–500).")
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
        case .configure:
            ConfigureFilterView(
                controller: controller,
                onReturnToReview: {
                    withAnimation(.snappy(duration: 0.2)) {
                        controller.mode = lastReviewMode
                    }
                }
            )
        }
    }

    // MARK: - Top Mode Bar (Swipe | Gallery | Configure)

    private var topModeSwitcherBar: some View {
        let onDarkCanvas = (controller.mode == .swipe)
        let isCompact = (horizontalSizeClass == .compact)
        let showFilterPill = (controller.mode != .configure)

        return HStack(spacing: 6) {
            // Mode Picker Pill (Configure stays a subtle compact icon on iPhone)
            HStack(spacing: 2) {
                ForEach(ReviewMode.allCases) { item in
                    let isActive = (controller.mode == item)
                    let showLabel = !isCompact || item != .configure
                    let showCustomDot = (item == .configure && !isActive && controller.activeFilter.isCustom)

                    Button {
                        guard controller.mode != item else { return }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.2)) {
                            controller.mode = item
                        }
                    } label: {
                        HStack(spacing: showLabel ? 4 : 0) {
                            Image(systemName: item.symbolName)
                                .font(.system(size: 12, weight: .semibold))
                                .overlay(alignment: .topTrailing) {
                                    if showCustomDot {
                                        Circle()
                                            .fill(Color.accentColor)
                                            .frame(width: 6, height: 6)
                                            .offset(x: 3, y: -2)
                                    }
                                }
                            if showLabel {
                                Text(item.title)
                                    .font((isCompact ? Font.footnote : Font.subheadline).weight(.semibold))
                                    .lineLimit(1)
                            }
                        }
                        .foregroundStyle(
                            onDarkCanvas
                                ? (isActive ? Color.black : Color.white.opacity(0.90))
                                : (isActive ? Color(.systemBackground) : Color.primary.opacity(0.82))
                        )
                        .padding(.horizontal, showLabel ? (isCompact ? 9 : 13) : 9)
                        .padding(.vertical, 6)
                        .background(
                            isActive
                                ? (onDarkCanvas ? Color.white : Color.primary)
                                : Color.clear,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.title)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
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

            Spacer(minLength: 4)

            if controller.authorizationState == .limited {
                Button {
                    presentLimitedLibraryPicker()
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(onDarkCanvas ? .white : .primary)
                        .padding(.horizontal, 9)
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
                .accessibilityLabel("Select More Photos")
            }

            if showFilterPill {
                QuickFilterToolbarPill(
                    controller: controller,
                    onDarkCanvas: onDarkCanvas,
                    isCompactWidth: isCompact
                )
            }

            BatchDeleteToolbarPill(
                controller: controller,
                onDarkCanvas: onDarkCanvas,
                compact: isCompact && showFilterPill && controller.pendingDeleteCount > 0,
                showLibraryCount: !isCompact || controller.activeFilter.isUnfiltered || controller.mode == .configure
            )
        }
        .frame(maxWidth: 740)
        .padding(.horizontal, isCompact ? 10 : 14)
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
