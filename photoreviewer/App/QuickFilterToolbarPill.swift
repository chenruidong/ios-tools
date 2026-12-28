import SwiftUI
import UIKit

/// Unobtrusive top-bar filter control for Swipe and Gallery modes.
/// - On the default "All Photos" filter: renders as a quiet frosted filter button (non-distracting on the photo canvas).
/// - On any active filter (Screenshots Only, All Except Screenshots, or Custom): shows a compact tinted badge so the active scope is unmistakable.
/// - Tapping opens a native 1-tap menu for the three default screenshot modes, saved custom filters, and a shortcut to the Configure tab.
struct QuickFilterToolbarPill: View {
    @ObservedObject var controller: PhotoReviewController
    var onDarkCanvas: Bool = true
    var isCompactWidth: Bool = false

    private var isFiltered: Bool {
        !controller.activeFilter.isUnfiltered
    }

    private var activeSymbolName: String {
        switch controller.activeFilter.matchedQuickPreset {
        case .allPhotos:
            return "line.3.horizontal.decrease"
        case .screenshotsOnly:
            return "camera.viewfinder"
        case .excludeScreenshots:
            return "nosign"
        case nil:
            return "line.3.horizontal.decrease.circle.fill"
        }
    }

    private var pillLabelText: String? {
        if !isFiltered {
            return isCompactWidth ? nil : "All"
        }
        // Keep compact top bar crisp when queued delete buttons are also visible on narrow phones
        if isCompactWidth && controller.pendingDeleteCount > 0 {
            switch controller.activeFilter.matchedQuickPreset {
            case .screenshotsOnly:
                return "Scr."
            case .excludeScreenshots:
                return "No Scr."
            case .allPhotos:
                return nil
            case nil:
                return "\(controller.activeFilter.activeRuleCount)"
            }
        }
        if isCompactWidth {
            let label: String
            switch controller.activeFilter.matchedQuickPreset {
            case .screenshotsOnly:
                label = "Screens"
            case .excludeScreenshots:
                label = "No Scr."
            case .allPhotos:
                return nil
            case nil:
                label = controller.activeFilterCompactLabel
            }
            if label.count > 9 {
                return String(label.prefix(8)) + "…"
            }
            return label
        }
        let label = controller.activeFilterCompactLabel
        if label.count > 20 {
            return String(label.prefix(19)) + "…"
        }
        return label
    }

    var body: some View {
        Menu {
            Section("Quick Filter") {
                ForEach(PhotoFilterQuickPreset.allCases) { preset in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task {
                            await controller.applyQuickPreset(preset)
                        }
                    } label: {
                        HStack {
                            Label(preset.title, systemImage: preset.symbolName)
                            if controller.activeFilter.matchedQuickPreset == preset {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            if !controller.savedFilters.isEmpty {
                Section("Saved Filters") {
                    ForEach(controller.savedFilters) { saved in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            Task {
                                await controller.applyFilter(saved.filter, announce: true)
                            }
                        } label: {
                            HStack {
                                Label(saved.name, systemImage: "line.3.horizontal.decrease.circle")
                                if controller.activeFilter == saved.filter {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }

            Divider()

            if controller.activeFilter.isCustom {
                Text(controller.activeFilterSummary)
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.2)) {
                    controller.mode = .configure
                }
            } label: {
                Label("Configure Custom Filter…", systemImage: "slider.horizontal.3")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: activeSymbolName)
                    .font(.system(size: 11, weight: .semibold))

                if let text = pillLabelText {
                    Text(text)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if pillLabelText != nil {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .opacity(0.75)
                }
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, pillLabelText == nil ? 9 : 9)
            .padding(.vertical, 7)
            .background {
                pillBackground
            }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Photo Filter: \(controller.activeFilterSummary)")
    }

    private var foregroundColor: Color {
        if isFiltered {
            return .white
        }
        return onDarkCanvas ? .white.opacity(0.88) : .primary.opacity(0.82)
    }

    @ViewBuilder
    private var pillBackground: some View {
        if isFiltered {
            Capsule()
                .fill(Color.accentColor.opacity(onDarkCanvas ? 0.88 : 0.94))
                .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
        } else if onDarkCanvas {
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
