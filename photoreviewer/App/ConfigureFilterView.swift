import SwiftUI
import UIKit

/// Dedicated Configure tab for advanced photo library filtering (labels/tags + user & shared albums),
/// quick screenshot presets, saved custom filter presets, and review preferences.
struct ConfigureFilterView: View {
    @ObservedObject var controller: PhotoReviewController
    var onReturnToReview: () -> Void

    @State private var albumSearchText: String = ""
    @State private var isPresentingSaveAlert: Bool = false
    @State private var saveFilterName: String = ""

    private var filteredUserAlbums: [PhotoAlbumDescriptor] {
        filterAlbums(controller.catalog.userAlbums)
    }

    private var filteredSharedAlbums: [PhotoAlbumDescriptor] {
        filterAlbums(controller.catalog.sharedAlbums)
    }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()

            List {
                Section {
                    activeSummaryCard
                }
                .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))

                quickPresetsSection

                if !controller.savedFilters.isEmpty {
                    savedFiltersSection
                }

                labelsAndTagsSection

                albumsSection(
                    title: "My Albums",
                    albums: filteredUserAlbums,
                    showSearch: controller.catalog.albums.count > 4,
                    emptyText: controller.catalog.userAlbums.isEmpty
                        ? "No user albums with photos found."
                        : "No matching albums."
                )

                if !controller.catalog.sharedAlbums.isEmpty {
                    albumsSection(
                        title: "Shared Albums",
                        albums: filteredSharedAlbums,
                        showSearch: false,
                        emptyText: "No matching shared albums."
                    )
                }

                reviewPreferencesSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 52, for: .scrollContent)
            .frame(maxWidth: 740)
        }
        .task {
            await controller.refreshCatalogIfNeeded(force: false)
        }
        .alert("Save Custom Filter", isPresented: $isPresentingSaveAlert) {
            TextField("Filter name (e.g. Travel, No Screenshots)", text: $saveFilterName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                controller.saveCurrentFilter(named: saveFilterName)
                saveFilterName = ""
            }
        } message: {
            Text("Saved filters appear in the quick filter menu on the main screen for 2-tap switching.")
        }
    }

    // MARK: - Active Filter Status Summary

    private var activeSummaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Active Review Pool")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    Text(controller.activeFilterSummary)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if controller.isApplyingFilter || controller.isPreparingLibrary {
                    ProgressView()
                } else {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(controller.effectiveLibraryCount.formatted())
                            .font(.title3.weight(.bold).monospacedDigit())
                            .foregroundStyle(controller.effectiveLibraryCount > 0 ? Color.accentColor : Color.secondary)
                        Text("of \(controller.unfilteredLibraryCount.formatted())")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onReturnToReview()
                } label: {
                    Label("Start Reviewing", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)

                if controller.activeFilter.isCustom {
                    Button {
                        saveFilterName = ""
                        isPresentingSaveAlert = true
                    } label: {
                        Label("Save", systemImage: "bookmark")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(.secondarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if !controller.activeFilter.isUnfiltered {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task {
                            await controller.resetFilter()
                        }
                    } label: {
                        Text("Reset")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Default Screenshot Quick Presets

    private var quickPresetsSection: some View {
        Section {
            ForEach(PhotoFilterQuickPreset.allCases) { preset in
                let isSelected = (controller.activeFilter.matchedQuickPreset == preset)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task {
                        await controller.applyQuickPreset(preset)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: preset.symbolName)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.title)
                                .font(.body.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(.primary)
                            Text(preset.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Default Presets")
        } footer: {
            Text("These three presets are always 2 taps away from the filter icon on the main screen.")
        }
    }

    // MARK: - Saved Custom Filters

    private var savedFiltersSection: some View {
        Section("Saved Custom Filters") {
            ForEach(controller.savedFilters) { saved in
                let isSelected = (controller.activeFilter == saved.filter)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task {
                        await controller.applyFilter(saved.filter, announce: false)
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(saved.name)
                                .font(.body.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(.primary)
                            Text(saved.filter.humanSummary(albumsByID: controller.catalog.albumsByID))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }

                        Spacer()

                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        controller.deleteSavedFilter(id: saved.id)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
    }

    // MARK: - Labels & Tags (3-State Include / Exclude)

    private var labelsAndTagsSection: some View {
        Section {
            if controller.activeFilter.includeRuleCount >= 2 {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Include Matching", selection: Binding(
                        get: { controller.activeFilter.includeMatchMode },
                        set: { newMode in
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            Task {
                                await controller.setFilterIncludeMatchMode(newMode)
                            }
                        }
                    )) {
                        ForEach(FilterIncludeMatchMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(controller.activeFilter.includeMatchMode.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            ForEach(PhotoFilterTag.allCases) { tag in
                let state = controller.activeFilter.state(for: tag)
                let count = controller.catalog.tagCounts[tag]

                criterionRow(
                    title: tag.title,
                    symbolName: tag.symbolName,
                    count: count,
                    state: state
                ) { nextState in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task {
                        await controller.setFilterTagState(nextState, for: tag)
                    }
                }
            }
        } header: {
            Text("Photo Labels & Tags")
        } footer: {
            Text("Tap Include to keep only matching labels, or Exclude to hide them. Combine any labels and albums freely; exclusions always take precedence.")
        }
    }

    // MARK: - Albums (My Albums & Shared Albums)

    @ViewBuilder
    private func albumsSection(
        title: String,
        albums: [PhotoAlbumDescriptor],
        showSearch: Bool,
        emptyText: String
    ) -> some View {
        Section {
            if showSearch {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search albums…", text: $albumSearchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !albumSearchText.isEmpty {
                        Button {
                            albumSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if controller.isLoadingCatalog && controller.catalog.albums.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading Albums…")
                        .foregroundStyle(.secondary)
                }
            } else if albums.isEmpty {
                Text(emptyText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(albums) { album in
                    let state = controller.activeFilter.state(forAlbumID: album.id)
                    criterionRow(
                        title: album.title,
                        symbolName: album.kind.symbolName,
                        count: album.estimatedPhotoCount,
                        state: state
                    ) { nextState in
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task {
                            await controller.setFilterAlbumState(nextState, forAlbumID: album.id)
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text(title)
                Spacer()
                if title == "My Albums" {
                    Button {
                        Task {
                            await controller.refreshCatalogIfNeeded(force: true)
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Refresh Albums")
                }
            }
        }
    }

    // MARK: - Review Preferences

    private var reviewPreferencesSection: some View {
        Section("Review Preferences") {
            HStack {
                Label("Confirm Every N Deletes", systemImage: "trash")
                Spacer()
                Menu {
                    ForEach(PhotoReviewController.presetDeleteBatchSizes, id: \.self) { size in
                        Button {
                            Task {
                                await controller.setDeleteBatchThreshold(size)
                            }
                        } label: {
                            HStack {
                                Text(size == 1 ? "1 (Every photo)" : "\(size) photos")
                                if controller.deleteBatchThreshold == size {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    Button {
                        controller.isPresentingCustomBatchAlert = true
                    } label: {
                        Label("Custom Number…", systemImage: "number")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(controller.deleteBatchThreshold) photos")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .foregroundStyle(Color.accentColor)
                }
            }
        }
    }

    // MARK: - Reusable 3-State Criterion Row

    private func criterionRow(
        title: String,
        symbolName: String,
        count: Int?,
        state: FilterCriterionState,
        onChange: @escaping (FilterCriterionState) -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbolName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(iconColor(for: state))
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(state == .neutral ? .regular : .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let count {
                    Text(count == 1 ? "1 photo" : "\(count.formatted()) photos")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 6)

            HStack(spacing: 6) {
                criterionToggleChip(
                    title: "Include",
                    isActive: state == .include,
                    activeColor: .green
                ) {
                    onChange(state == .include ? .neutral : .include)
                }

                criterionToggleChip(
                    title: "Exclude",
                    isActive: state == .exclude,
                    activeColor: .red
                ) {
                    onChange(state == .exclude ? .neutral : .exclude)
                }
            }
        }
        .padding(.vertical, 1)
    }

    private func criterionToggleChip(
        title: String,
        isActive: Bool,
        activeColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isActive ? .white : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    isActive ? activeColor : Color(.tertiarySystemFill),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private func iconColor(for state: FilterCriterionState) -> Color {
        switch state {
        case .neutral: return .secondary
        case .include: return .green
        case .exclude: return .red
        }
    }

    private func filterAlbums(_ albums: [PhotoAlbumDescriptor]) -> [PhotoAlbumDescriptor] {
        let query = albumSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return albums }
        return albums.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }
}
