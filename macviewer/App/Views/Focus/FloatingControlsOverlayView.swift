import SwiftUI

/// Enlarged, thumb-friendly floating iOS pills projected directly over the frontmost Mac window's
/// semantic Accessibility controls (Close / Min / Fit, active dialog buttons, primary actions).
/// Uses collision de-overlapping so pills never stack unreadably on a 6-inch iPhone screen.
struct FloatingControlsOverlayView: View {
    @ObservedObject var controller: RemoteSessionController
    let onOpenControlsSheet: () -> Void

    var body: some View {
        GeometryReader { geo in
            let placements = computePlacements(in: geo.size)
            ZStack(alignment: .topLeading) {
                ForEach(placements, id: \.control.id) { item in
                    floatingPill(for: item.control)
                        .frame(minWidth: item.pillSize.width, minHeight: item.pillSize.height)
                        .position(item.center)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .transaction { $0.animation = nil }
    }

    private func computePlacements(in containerSize: CGSize) -> [FloatingControlPlacement] {
        let contentFrame = controller.remoteContentFrame
        let fbSize = controller.frameSize
        guard contentFrame.width > 10, contentFrame.height > 10,
              fbSize.width > 10, fbSize.height > 10 else {
            return []
        }

        let controls = controller.overlayWindowControls
        var anchored: [(WindowControlInfo, CGPoint)] = []
        for control in controls {
            guard control.bounds.width > 1, control.bounds.height > 1,
                  let fbRect = controller.framebufferRect(forDesktopBounds: control.bounds) else {
                continue
            }
            let viewX = contentFrame.minX + (fbRect.midX / fbSize.width) * contentFrame.width
            let viewY = contentFrame.minY + (fbRect.midY / fbSize.height) * contentFrame.height
            anchored.append((control, CGPoint(x: viewX, y: viewY)))
        }

        // Keep pills cleanly below the status bar area and above the bottom thumb rail + dock
        let safeRect = CGRect(
            x: 8,
            y: 20,
            width: max(80, containerSize.width - 16),
            height: max(120, containerSize.height - 164)
        )
        return WindowControlRanker.layoutOverlayPills(items: anchored, safeRect: safeRect)
    }

    private func floatingPill(for control: WindowControlInfo) -> some View {
        Button {
            controller.performControlAction(control)
        } label: {
            HStack(spacing: 5) {
                if let icon = iconName(for: control) {
                    Image(systemName: icon)
                        .font(.caption.weight(.bold))
                }
                Text(pillTitle(for: control))
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
            }
            .foregroundStyle(foregroundColor(for: control))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(backgroundColor(for: control), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(borderColor(for: control), lineWidth: 1.0)
            )
            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(control.title) button")
    }

    private func pillTitle(for control: WindowControlInfo) -> String {
        if control.category == .toggle, let on = control.boolValue {
            return "\(control.compactLabel): \(on ? "ON" : "OFF")"
        }
        return control.compactLabel
    }

    private func iconName(for control: WindowControlInfo) -> String? {
        switch control.id {
        case "chrome:close", "synthetic:close": return "xmark"
        case "chrome:minimize", "synthetic:minimize": return "minus"
        case "chrome:zoom": return "arrow.up.left.and.arrow.down.right"
        default:
            if control.category == .toggle {
                return (control.boolValue == true) ? "checkmark.circle.fill" : "circle"
            }
            return nil
        }
    }

    private func backgroundColor(for control: WindowControlInfo) -> Color {
        if control.isDestructive || control.id == "chrome:close" {
            return Color.red.opacity(0.92)
        }
        if control.id == "chrome:minimize" {
            return Color.orange.opacity(0.92)
        }
        if control.id == "chrome:zoom" {
            return Color.green.opacity(0.90)
        }
        if control.isPrimary {
            return Color.accentColor.opacity(0.95)
        }
        if control.category == .toggle, control.boolValue == true {
            return Color.green.opacity(0.88)
        }
        return Color(red: 0.08, green: 0.10, blue: 0.15).opacity(0.92)
    }

    private func foregroundColor(for control: WindowControlInfo) -> Color {
        if control.id == "chrome:minimize" || control.id == "chrome:zoom" {
            return .black
        }
        return .white
    }

    private func borderColor(for control: WindowControlInfo) -> Color {
        if control.isPrimary {
            return .white.opacity(0.65)
        }
        return .white.opacity(0.35)
    }
}
