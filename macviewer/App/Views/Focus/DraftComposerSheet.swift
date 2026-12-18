import SwiftUI

/// Zero-latency native iPhone composer: supports dictation, Chinese IME, swipe editing, and quick replies,
/// then sends cleanly to the focused Mac window (with 1-tap escape to direct raw RFB keyboard).
struct DraftComposerSheet: View {
    @ObservedObject var controller: RemoteSessionController
    let onSwitchToDirectKeyboard: () -> Void
    let onDismiss: () -> Void

    @State private var draftText: String = ""
    @FocusState private var isEditorFocused: Bool

    private let quickReplies = ["Yes", "Continue", "Looks good", "Run tests"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let win = controller.focusedWindow {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Target: \(win.appName) — \(win.displayTitle)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                }

                TextEditor(text: $draftText)
                    .font(.body)
                    .padding(10)
                    .frame(minHeight: 120)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                    )
                    .padding(.horizontal, 16)
                    .focused($isEditorFocused)

                // Quick chips + terminal interrupts
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickReplies, id: \.self) { phrase in
                            Button(phrase) {
                                controller.sendDraftText(phrase, pressReturn: true)
                                onDismiss()
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                        }

                        Button("⌃C") {
                            controller.sendKeyCombo(modifiers: [RFBKeysym.controlLeft], keysym: UInt32(Character("c").asciiValue!))
                            controller.showToast("Sent ⌃C")
                        }
                        .font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                        .foregroundStyle(.orange)

                        Button("Esc") {
                            controller.sendKeyTap(RFBKeysym.escape)
                            controller.showToast("Sent Esc")
                        }
                        .font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                        .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 16)
                }

                // Send buttons
                HStack(spacing: 10) {
                    Button {
                        onSwitchToDirectKeyboard()
                    } label: {
                        Label("Direct Keys", systemImage: "keyboard")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        let text = draftText
                        draftText = ""
                        controller.sendDraftText(text, pressReturn: false)
                        onDismiss()
                    } label: {
                        Text("Insert")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.bordered)
                    .disabled(draftText.isEmpty)

                    Button {
                        let text = draftText
                        draftText = ""
                        controller.sendDraftText(text, pressReturn: true)
                        onDismiss()
                    } label: {
                        Label("Send ↵", systemImage: "paperplane.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(draftText.isEmpty)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Type to Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onDismiss() }
                }
            }
            .onAppear {
                isEditorFocused = true
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}
