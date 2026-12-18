import SwiftUI

struct OnboardingView: View {
    @ObservedObject var controller: DashboardController
    @State private var rawInput = ""
    @State private var errorMessage: String?
    @FocusState private var isEditorFocused: Bool

    private var previewResult: BulkParseResult {
        EndpointURLNormalizer.parseBulkInput(rawInput)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    inputCard
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    if !previewResult.valid.isEmpty {
                        previewList
                    }
                    connectButton
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { isEditorFocused = false }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 56, height: 56)
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            Text("Apps Dashboard")
                .font(.title.bold())

            Text("Paste the dashboard URLs for your Macs (one per line). The first URL is your default — if it's offline, the app automatically connects to the next responsive Mac.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Label("URLs stay private on this device and are never synced or hardcoded.", systemImage: "lock.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Mac Dashboard URLs")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                PasteButton(payloadType: String.self) { items in
                    guard let pasted = items.first, !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        return
                    }
                    if rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        rawInput = pasted
                    } else {
                        rawInput += "\n" + pasted
                    }
                    errorMessage = nil
                }
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }

            ZStack(alignment: .topLeading) {
                if rawInput.isEmpty {
                    Text(verbatim: "https://mac-a.example.ts.net/\nhttps://mac-b.example.ts.net/\n\nOptional labels:\nMac Mini: https://mac-a.example.ts.net/")
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $rawInput)
                    .font(.system(.callout, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .focused($isEditorFocused)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 132)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.5), lineWidth: 1)
            )
            .onChange(of: rawInput) { _, _ in
                errorMessage = nil
            }
        }
    }

    private var previewList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Priority Order")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            VStack(spacing: 0) {
                ForEach(Array(previewResult.valid.enumerated()), id: \.offset) { index, item in
                    let temp = DashboardEndpoint(name: item.name, urlString: item.normalizedURL)
                    HStack(spacing: 10) {
                        Text("\(index + 1)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(temp.displayName)
                                    .font(.subheadline.weight(.medium))
                                if index == 0 {
                                    Text("Default")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.15))
                                        .foregroundStyle(Color.accentColor)
                                        .clipShape(Capsule())
                                }
                            }
                            Text(item.normalizedURL)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    if index < previewResult.valid.count - 1 {
                        Divider().padding(.leading, 40)
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var connectButton: some View {
        Button {
            saveAndConnect()
        } label: {
            Text("Save & Connect")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
        .disabled(rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func saveAndConnect() {
        let result = controller.store.addBulk(rawInput)
        if !result.invalidLines.isEmpty && result.added.isEmpty {
            errorMessage = "Could not parse URL: \(result.invalidLines[0])"
            return
        }
        if result.added.isEmpty {
            errorMessage = "Enter at least one valid https:// or http:// dashboard URL."
            return
        }
        isEditorFocused = false
        controller.handleEndpointsChanged()
    }
}
