import SwiftUI

/// Smoothly scrollable More Actions sheet (replaces the overflowing bottom-anchored SwiftUI Menu).
/// Places Close & Lock Mac right at the top and groups Touch Mode, Input, Display/Zoom, and Mac Screen
/// actions cleanly so every action is always reachable on both iPhone and iPad.
struct MoreActionsSheet: View {
    @ObservedObject var controller: RemoteSessionController
    let hostName: String
    let isCompactPhone: Bool
    let isSidePanel: Bool
    let canToggleDockMode: Bool
    let isPadControlRailVisible: Bool
    let onToggleDockMode: (() -> Void)?
    let onTogglePadControlRail: () -> Void
    let onOpenKeyboard: () -> Void
    let onOpenComposer: () -> Void
    let onOpenControls: () -> Void
    let onOpenReader: () -> Void
    let onPreviousWindow: () -> Void
    let onIssueZoomCommand: (ZoomCommand) -> Void
    let onUnlockSavedPassword: () -> Void
    let onLockMacNow: () -> Void
    let onCloseAndLock: () -> Void
    let onDisconnectOnly: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                // 1. Connection (always visible first — never clipped or buried!)
                Section {
                    Button(role: .destructive) {
                        onCloseAndLock()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "lock.fill")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(Color.red, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Close Connection & Lock Mac")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.red)
                                Text("Locks \(hostName) and returns to Mac list")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)

                    Button {
                        onDisconnectOnly()
                    } label: {
                        Label("Disconnect Only (Keep Mac Unlocked)", systemImage: "xmark.circle")
                            .foregroundStyle(.primary)
                    }
                    .tint(.primary)
                } header: {
                    Text("Connection")
                }

                // 2. Touch & 1-Finger App Scroll Mode
                Section {
                    ForEach(TouchInteractionMode.allCases, id: \.self) { mode in
                        Button {
                            controller.interactionMode = mode
                            controller.showToast(mode.toastSummary)
                            if !isSidePanel {
                                onDismiss()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: mode.systemImage)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(controller.interactionMode == mode ? Color.accentColor : .secondary)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.menuTitle)
                                        .font(.body.weight(controller.interactionMode == mode ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                    Text(mode.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                if controller.interactionMode == mode {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Scroll Speed")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(controller.scrollSpeedPreset.descriptionText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Picker("Scroll Speed", selection: $controller.scrollSpeedPreset) {
                            ForEach(ScrollSpeedPreset.allCases, id: \.self) { preset in
                                Text(preset.shortLabel).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("One-Finger Touch Mode")
                }

                // 3. Input & Window Tools
                Section {
                    Button {
                        onOpenKeyboard()
                    } label: {
                        Label(
                            controller.isKeyboardVisible ? "Hide Keyboard" : "Keyboard (Type)",
                            systemImage: "keyboard"
                        )
                    }

                    Button {
                        onOpenComposer()
                    } label: {
                        Label("Draft & Send Text…", systemImage: "text.bubble")
                    }

                    Button {
                        onOpenControls()
                    } label: {
                        Label("All Window Controls…", systemImage: "slider.horizontal.3")
                    }

                    if !isCompactPhone {
                        Button {
                            onOpenReader()
                        } label: {
                            Label("Read Active Window", systemImage: "doc.plaintext")
                        }

                        Button {
                            onPreviousWindow()
                        } label: {
                            Label("Previous Window", systemImage: "arrow.uturn.backward")
                        }

                        Button {
                            onTogglePadControlRail()
                        } label: {
                            Label(
                                isPadControlRailVisible ? "Hide Window Control Rail" : "Show Window Control Rail",
                                systemImage: isPadControlRailVisible ? "rectangle.bottomhalf.inset.filled" : "rectangle.split.1x2"
                            )
                        }
                    }

                    Toggle(isOn: $controller.isAutoKeyboardOnTextFieldEnabled) {
                        Label("Auto-Keyboard on Text Fields", systemImage: "keyboard.badge.eye")
                    }
                } header: {
                    Text("Input & Windows")
                }

                // 4. Display & Zoom
                Section {
                    if let win = controller.focusedWindow, let rect = controller.framebufferRect(for: win) {
                        Button {
                            onIssueZoomCommand(.frameRect(rect))
                            if !isSidePanel { onDismiss() }
                        } label: {
                            Label("Frame \(win.appName)", systemImage: "macwindow")
                        }
                    }

                    Button {
                        onIssueZoomCommand(.applyMode(.fit))
                        if !isSidePanel { onDismiss() }
                    } label: {
                        Label("Fit Whole Desktop", systemImage: "viewfinder")
                    }

                    HStack(spacing: 12) {
                        Button {
                            onIssueZoomCommand(.zoomOut)
                        } label: {
                            Label("Zoom Out", systemImage: "minus.magnifyingglass")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Text("\(controller.currentZoomPercent)%")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 46)

                        Button {
                            onIssueZoomCommand(.zoomIn)
                        } label: {
                            Label("Zoom In", systemImage: "plus.magnifyingglass")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 2)

                    ForEach(DisplayScaleMode.allCases, id: \.self) { mode in
                        Button {
                            controller.displayScaleMode = mode
                            onIssueZoomCommand(.applyMode(mode))
                            if !isSidePanel { onDismiss() }
                        } label: {
                            HStack {
                                Label(mode.title, systemImage: mode.systemImage)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if controller.displayScaleMode == mode {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Display & Zoom")
                }

                // 5. Mac Screen Actions
                Section {
                    Button {
                        onLockMacNow()
                    } label: {
                        Label("Lock Mac Screen", systemImage: "lock")
                    }

                    if controller.hasSavedSessionPassword {
                        Button {
                            onUnlockSavedPassword()
                        } label: {
                            Label("Unlock Mac (Saved Password)", systemImage: "lock.open")
                        }
                    }

                    Button {
                        controller.requestRefresh()
                        if !isSidePanel { onDismiss() }
                    } label: {
                        Label("Refresh Screen", systemImage: "arrow.clockwise")
                    }
                } header: {
                    Text("Mac Screen")
                }
            }
            .listStyle(.insetGrouped)
            .tint(.primary)
            .navigationTitle("More")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if canToggleDockMode, let onToggleDockMode {
                        Button {
                            onToggleDockMode()
                        } label: {
                            Image(systemName: isSidePanel ? "arrow.up.left.and.arrow.down.right" : "sidebar.right")
                        }
                        .accessibilityLabel(isSidePanel ? "Expand to sheet" : "Dock to side panel")
                    }
                    Button("Done") {
                        onDismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}
