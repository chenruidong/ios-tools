import SwiftUI
import UIKit

/// Reusable top-bar control displaying the current delete batch progress (`0/10` or `3/10`)
/// where tapping the batch number opens a quick preset/custom batch-size selector,
/// tapping the queued count flushes immediately, and `↶` undoes the last swipe-delete.
struct BatchDeleteToolbarPill: View {
    @ObservedObject var controller: PhotoReviewController
    var onDarkCanvas: Bool = true
    var compact: Bool = false
    var showLibraryCount: Bool = true

    var body: some View {
        if controller.pendingDeleteCount > 0 {
            queuedActivePill
                .fixedSize(horizontal: true, vertical: false)
        } else {
            idleBatchSizePill
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    // MARK: - Queued State (`[↶] [🗑 3] [/10▾]` or compact menu pill)

    @ViewBuilder
    private var queuedActivePill: some View {
        if compact {
            Menu {
                Button(role: .destructive) {
                    Task {
                        await controller.flushPendingDeletes()
                    }
                } label: {
                    Label("Delete \(controller.pendingDeleteCount) Queued Now", systemImage: "trash.fill")
                }

                Button {
                    controller.undoLastPendingDelete()
                } label: {
                    Label("Undo Last Queued Photo", systemImage: "arrow.uturn.backward")
                }

                Divider()
                batchSizeMenuOptions
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text("\(controller.pendingDeleteCount)/\(controller.deleteBatchThreshold)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .heavy))
                        .opacity(0.85)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color.red.opacity(0.90), in: Capsule())
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 3) {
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
                    HStack(spacing: 3) {
                        Image(systemName: "trash.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text("\(controller.pendingDeleteCount)")
                            .font(.caption.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, 5)
                    .padding(.trailing, 4)
                    .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete \(controller.pendingDeleteCount) Queued Photos Now")

                Menu {
                    Button(role: .destructive) {
                        Task {
                            await controller.flushPendingDeletes()
                        }
                    } label: {
                        Label("Delete \(controller.pendingDeleteCount) Queued Now", systemImage: "trash.fill")
                    }
                    Divider()
                    batchSizeMenuOptions
                } label: {
                    HStack(spacing: 2) {
                        Text("/\(controller.deleteBatchThreshold)")
                            .font(.caption.weight(.bold).monospacedDigit())
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .heavy))
                            .opacity(0.88)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.22), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Change Delete Batch Size, currently \(controller.deleteBatchThreshold)")
            }
            .padding(.leading, 3)
            .padding(.trailing, 3)
            .padding(.vertical, 2)
            .background(Color.red.opacity(0.90), in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }
    }

    // MARK: - Idle State (`0/10▾`, always tappable to adjust batch size)

    private var idleBatchSizePill: some View {
        Menu {
            batchSizeMenuOptions
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "trash")
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .foregroundStyle(
                        controller.deletedSessionCount > 0
                            ? (onDarkCanvas ? Color(red: 1.0, green: 0.52, blue: 0.48) : Color.red)
                            : (onDarkCanvas ? .white.opacity(0.82) : .primary.opacity(0.75))
                    )

                Text("0/\(controller.deleteBatchThreshold)")
                    .font((compact ? Font.caption2 : Font.caption).weight(.semibold).monospacedDigit())
                    .foregroundStyle(onDarkCanvas ? .white.opacity(0.92) : .primary.opacity(0.88))

                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(onDarkCanvas ? .white.opacity(0.70) : .secondary)

                if !compact && showLibraryCount && controller.effectiveLibraryCount > 0 {
                    Text("·")
                        .foregroundStyle(onDarkCanvas ? .white.opacity(0.45) : .secondary)
                    Text(controller.effectiveLibraryCount.formatted())
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(onDarkCanvas ? .white.opacity(0.78) : .secondary)
                }
            }
            .padding(.horizontal, compact ? 9 : 11)
            .padding(.vertical, compact ? 7 : 6)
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
        .buttonStyle(.plain)
        .accessibilityLabel("Delete Batch Size \(controller.deleteBatchThreshold)")
    }

    // MARK: - Preset & Custom Menu Items

    @ViewBuilder
    private var batchSizeMenuOptions: some View {
        Section("Confirm Every N Deletes") {
            let presets = PhotoReviewController.presetDeleteBatchSizes
            ForEach(presets, id: \.self) { size in
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task {
                        await controller.setDeleteBatchThreshold(size)
                    }
                } label: {
                    HStack {
                        Text(presetLabel(for: size))
                        if controller.deleteBatchThreshold == size {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }

            if !presets.contains(controller.deleteBatchThreshold) {
                Button {
                    // Already active custom value
                } label: {
                    Label("\(controller.deleteBatchThreshold) photos (Custom)", systemImage: "checkmark")
                }
            }

            Button {
                controller.isPresentingCustomBatchAlert = true
            } label: {
                Label("Custom Number…", systemImage: "number")
            }
        }
    }

    private func presetLabel(for size: Int) -> String {
        switch size {
        case 1:
            return "1 (Every photo)"
        case PhotoReviewController.defaultDeleteBatchSize:
            return "10 photos (Default)"
        default:
            return "\(size) photos"
        }
    }
}
