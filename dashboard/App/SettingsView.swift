import SwiftUI

struct SettingsView: View {
    @ObservedObject var controller: DashboardController
    @Environment(\.dismiss) private var dismiss

    @State private var editMode: EditMode = .inactive
    @State private var editingEndpoint: DashboardEndpoint?
    @State private var isAddingSingle = false
    @State private var isShowingBulkPaste = false

    var body: some View {
        NavigationStack {
            List {
                endpointsSection
                actionsSection
                linkBehaviorSection
                connectionModeSection
            }
            .navigationTitle("Dashboards")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.editMode, $editMode)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !controller.endpoints.isEmpty {
                        Button(editMode.isEditing ? "Done Reordering" : "Reorder") {
                            withAnimation {
                                editMode = editMode.isEditing ? .inactive : .active
                            }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        controller.handleEndpointsChanged()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $isAddingSingle) {
                EndpointEditorSheet(endpoint: nil) { name, rawURL in
                    try controller.store.add(name: name, rawURL: rawURL)
                    controller.handleEndpointsChanged()
                }
            }
            .sheet(item: $editingEndpoint) { endpoint in
                EndpointEditorSheet(endpoint: endpoint) { name, rawURL in
                    try controller.store.update(id: endpoint.id, name: name, rawURL: rawURL)
                    controller.handleEndpointsChanged()
                }
            }
            .sheet(isPresented: $isShowingBulkPaste) {
                BulkPasteSheet(store: controller.store) {
                    controller.handleEndpointsChanged()
                }
            }
        }
    }

    private var endpointsSection: some View {
        Section {
            if controller.endpoints.isEmpty {
                Text("No Mac dashboards added yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(controller.endpoints.enumerated()), id: \.element.id) { index, endpoint in
                    endpointRow(endpoint, isDefault: index == 0)
                }
                .onDelete { offsets in
                    controller.store.delete(at: offsets)
                    controller.handleEndpointsChanged()
                }
                .onMove { source, destination in
                    controller.store.move(from: source, to: destination)
                    controller.handleEndpointsChanged()
                }
            }
        } header: {
            Text("Mac Dashboards")
        } footer: {
            Text("The top Mac is your default. If it is offline, Auto mode automatically fails over down this list. Tap a Mac to edit its label or URL.")
        }
    }

    private func endpointRow(_ endpoint: DashboardEndpoint, isDefault: Bool) -> some View {
        Button {
            editingEndpoint = endpoint
        } label: {
            HStack(spacing: 12) {
                StatusDot(outcome: controller.endpointStatuses[endpoint.id])

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(endpoint.displayName)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)

                        if isDefault {
                            Text("Default")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15))
                                .foregroundStyle(Color.accentColor)
                                .clipShape(Capsule())
                        }

                        if controller.activeEndpoint?.id == endpoint.id {
                            Text("Active")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.16))
                                .foregroundStyle(.green)
                                .clipShape(Capsule())
                        }
                    }

                    Text(endpoint.urlString)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let status = controller.endpointStatuses[endpoint.id] {
                        Text(status.shortDescription)
                            .font(.caption2)
                            .foregroundStyle(status.isHealthy ? Color.green : Color.orange)
                    }
                }

                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !isDefault {
                Button {
                    withAnimation {
                        controller.store.makeDefault(id: endpoint.id)
                        controller.handleEndpointsChanged()
                    }
                } label: {
                    Label("Make Default", systemImage: "star.fill")
                }
                .tint(.accentColor)
            }
        }
        .contextMenu {
            if !isDefault {
                Button {
                    controller.store.makeDefault(id: endpoint.id)
                    controller.handleEndpointsChanged()
                } label: {
                    Label("Make Default", systemImage: "star")
                }
            }
            Button {
                controller.connectManual(endpoint: endpoint)
                dismiss()
            } label: {
                Label("Connect Now", systemImage: "bolt.horizontal")
            }
            Button {
                editingEndpoint = endpoint
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            Button(role: .destructive) {
                controller.store.delete(id: endpoint.id)
                controller.handleEndpointsChanged()
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var actionsSection: some View {
        Section {
            Button {
                isAddingSingle = true
            } label: {
                Label("Add Mac URL", systemImage: "plus.circle")
            }

            Button {
                isShowingBulkPaste = true
            } label: {
                Label("Paste Multiple URLs", systemImage: "doc.on.clipboard")
            }

            if !controller.endpoints.isEmpty {
                Button {
                    controller.refreshAllStatuses()
                } label: {
                    HStack {
                        Label("Test All Connections", systemImage: "antenna.radiowaves.left.and.right")
                        Spacer()
                        if controller.isCheckingStatuses {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(controller.isCheckingStatuses)
            }
        }
    }

    private var linkBehaviorSection: some View {
        Section {
            Picker("Open App Links In", selection: Binding(
                get: { controller.store.linkOpenBehavior },
                set: { controller.store.linkOpenBehavior = $0 }
            )) {
                ForEach(LinkOpenBehavior.allCases) { behavior in
                    Text(behavior.title).tag(behavior)
                }
            }
        } header: {
            Text("App Links")
        } footer: {
            Text(controller.store.linkOpenBehavior.subtitle)
        }
    }

    private var connectionModeSection: some View {
        Section {
            HStack {
                Text("Mode")
                Spacer()
                if controller.connectionMode.isAuto {
                    Text("Auto (Default first)")
                        .foregroundStyle(.secondary)
                } else if let id = controller.connectionMode.manualEndpointID,
                          let endpoint = controller.store.endpoint(withID: id) {
                    Text("Manual · \(endpoint.displayName)")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Manual")
                        .foregroundStyle(.secondary)
                }
            }

            if !controller.connectionMode.isAuto && !controller.endpoints.isEmpty {
                Button {
                    controller.connectAuto()
                    dismiss()
                } label: {
                    Label("Switch Back to Auto Failover", systemImage: "arrow.triangle.2.circlepath")
                }
            }
        } header: {
            Text("Connection")
        }
    }
}

struct EndpointEditorSheet: View {
    let endpoint: DashboardEndpoint?
    let onSave: (String, String) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var rawURL: String
    @State private var errorMessage: String?

    init(endpoint: DashboardEndpoint?, onSave: @escaping (String, String) throws -> Void) {
        self.endpoint = endpoint
        self.onSave = onSave
        _name = State(initialValue: endpoint?.name ?? "")
        _rawURL = State(initialValue: endpoint?.urlString ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("https://mac.example.ts.net/", text: $rawURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.system(.body, design: .monospaced))

                        PasteButton(payloadType: String.self) { items in
                            if let pasted = items.first {
                                rawURL = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                                errorMessage = nil
                            }
                        }
                        .labelStyle(.iconOnly)
                        .controlSize(.small)
                    }

                    TextField("Label (optional, e.g. Mac Mini)", text: $name)
                } header: {
                    Text("Dashboard Details")
                } footer: {
                    Text("If you leave the label blank, the Mac's hostname is used automatically.")
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle(endpoint == nil ? "Add Mac URL" : "Edit Mac URL")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try onSave(name, rawURL)
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct BulkPasteSheet: View {
    @ObservedObject var store: EndpointStore
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var feedback: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("One URL per line")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        PasteButton(payloadType: String.self) { items in
                            if let pasted = items.first {
                                text = text.isEmpty ? pasted : text + "\n" + pasted
                                feedback = nil
                            }
                        }
                        .controlSize(.small)
                    }

                    TextEditor(text: $text)
                        .font(.system(.callout, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .frame(minHeight: 150)
                } header: {
                    Text("Paste URLs")
                } footer: {
                    Text("Accepts bare URLs or labeled lines like `Mac Mini: https://mac-a.example.ts.net/`. Duplicates are skipped automatically.")
                }

                if let feedback {
                    Section {
                        Text(feedback)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Paste Multiple URLs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let result = store.addBulk(text)
                        if !result.added.isEmpty {
                            onSaved()
                            dismiss()
                        } else if !result.invalidLines.isEmpty {
                            feedback = "Could not parse: \(result.invalidLines[0])"
                        } else if result.duplicatesSkipped > 0 {
                            feedback = "All pasted URLs are already in your list."
                        } else {
                            feedback = "No valid URLs found."
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct StatusDot: View {
    let outcome: ProbeOutcome?

    private var color: Color {
        switch outcome {
        case .healthy:
            return .green
        case .unreachable:
            return .orange
        case nil:
            return Color(.tertiaryLabel)
        }
    }

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .accessibilityHidden(true)
    }
}
