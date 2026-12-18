import SwiftUI

/// Native searchable iOS controls sheet ("Shortcat for iPhone") listing all semantic macOS
/// Accessibility controls extracted from the frontmost window: window actions, blocking dialogs,
/// toggles/switches, and toolbar/page buttons.
struct WindowControlsSheet: View {
    @ObservedObject var controller: RemoteSessionController
    let onToggleFloatingPills: () -> Void
    let onDismiss: () -> Void

    @State private var searchText = ""

    private var allControls: [WindowControlInfo] {
        controller.effectiveWindowControls
    }

    private var filtered: [WindowControlInfo] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return allControls }
        return allControls.filter { $0.title.lowercased().contains(q) || $0.role.lowercased().contains(q) }
    }

    private var chromeControls: [WindowControlInfo] {
        filtered.filter { $0.category == .windowChrome }
    }

    private var dialogControls: [WindowControlInfo] {
        filtered.filter { $0.category == .dialog }
    }

    private var toggleControls: [WindowControlInfo] {
        filtered.filter { $0.category == .toggle }
    }

    private var actionControls: [WindowControlInfo] {
        filtered.filter { $0.category == .toolbar || $0.category == .action }
    }

    var body: some View {
        NavigationStack {
            List {
                // Quick Floating Pills toggle
                Section {
                    Button {
                        onToggleFloatingPills()
                        onDismiss()
                    } label: {
                        HStack {
                            Label(
                                controller.isFloatingControlsVisible ? "Hide Floating Pills on Screen" : "Show Floating Pills on Screen",
                                systemImage: controller.isFloatingControlsVisible ? "eye.slash" : "sparkles.rectangle.stack"
                            )
                            Spacer()
                            Text(controller.isFloatingControlsVisible ? "ON" : "OFF")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    (controller.isFloatingControlsVisible ? Color.accentColor : Color.secondary).opacity(0.18),
                                    in: Capsule()
                                )
                                .foregroundStyle(controller.isFloatingControlsVisible ? Color.accentColor : .secondary)
                        }
                    }
                }

                if !chromeControls.isEmpty {
                    Section("Window") {
                        HStack(spacing: 10) {
                            ForEach(chromeControls) { control in
                                Button {
                                    controller.performControlAction(control)
                                    onDismiss()
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: chromeIcon(for: control))
                                            .font(.caption.weight(.bold))
                                        Text(control.compactLabel)
                                            .font(.subheadline.weight(.semibold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(chromeTint(for: control).opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .foregroundStyle(chromeTint(for: control))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    }
                }

                if !dialogControls.isEmpty {
                    Section("Blocking Dialog") {
                        ForEach(dialogControls) { control in
                            controlRow(control, dismissOnTap: true)
                        }
                    }
                }

                if !toggleControls.isEmpty {
                    Section("Toggles & Switches") {
                        ForEach(toggleControls) { control in
                            controlRow(control, dismissOnTap: false)
                        }
                    }
                }

                if !actionControls.isEmpty {
                    Section("Toolbar & Controls") {
                        ForEach(actionControls) { control in
                            controlRow(control, dismissOnTap: true)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, prompt: "Filter controls…")
            .navigationTitle(controller.focusedWindow?.appName ?? "Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await controller.refreshActiveWindowControls() }
                    } label: {
                        if controller.isLoadingControls {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { onDismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .transaction { $0.animation = nil }
        .task {
            await controller.refreshActiveWindowControls()
        }
    }

    private func controlRow(_ control: WindowControlInfo, dismissOnTap: Bool) -> some View {
        Button {
            controller.performControlAction(control)
            if dismissOnTap {
                onDismiss()
            }
        } label: {
            HStack(spacing: 10) {
                Text(control.title)
                    .font(.body.weight(control.isPrimary ? .semibold : .regular))
                    .foregroundStyle(control.isDestructive ? .red : .primary)
                Spacer()
                if control.category == .toggle, let on = control.boolValue {
                    Text(on ? "ON" : "OFF")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background((on ? Color.green : Color.secondary).opacity(0.18), in: Capsule())
                        .foregroundStyle(on ? .green : .secondary)
                } else if control.isPrimary {
                    Text("Primary")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                } else {
                    Image(systemName: "hand.tap")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func chromeIcon(for control: WindowControlInfo) -> String {
        switch control.id {
        case "chrome:close", "synthetic:close": return "xmark"
        case "chrome:minimize", "synthetic:minimize": return "minus"
        default: return "arrow.up.left.and.arrow.down.right"
        }
    }

    private func chromeTint(for control: WindowControlInfo) -> Color {
        switch control.id {
        case "chrome:close", "synthetic:close": return .red
        case "chrome:minimize", "synthetic:minimize": return .orange
        default: return .green
        }
    }
}
