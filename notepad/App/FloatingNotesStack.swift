import SwiftUI
import UIKit

/// Floating stack control positioned directly above the Clear button when multiple notes exist.
/// - Tap: opens the full note list.
/// - Hold & swipe up/down (or swipe straight up): fans out notes above the icon like macOS's
///   Downloads stack, scrubbing through notes with haptics and switching on release.
struct FloatingNotesStack: View {
    let notes: [NoteItem]
    let activeNoteID: UUID
    var previewFanInitially: Bool = false
    let onSelectNote: (UUID) -> Void
    let onOpenFullList: () -> Void

    @State private var isPressing = false
    @State private var isFanOpen = false
    @State private var highlightedIndex: Int?
    @State private var holdTask: Task<Void, Never>?

    private let holdDurationNanos: UInt64 = 180_000_000
    private let swipeOpenThreshold: CGFloat = 14
    private let tapMaxDistance: CGFloat = 18
    private let scrubActivationOffset: CGFloat = 24
    private let scrubStepHeight: CGFloat = 46

    var body: some View {
        stackButton
            .overlay(alignment: .bottomTrailing) {
                if isFanOpen {
                    fannedList
                        .offset(y: -58)
                        .allowsHitTesting(false)
                        .transition(
                            .asymmetric(
                                insertion: .scale(scale: 0.85, anchor: .bottomTrailing).combined(with: .opacity),
                                removal: .scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity)
                            )
                        )
                }
            }
            .animation(.spring(response: 0.24, dampingFraction: 0.84), value: isFanOpen)
            .animation(.easeOut(duration: 0.12), value: highlightedIndex)
            .onAppear {
                if previewFanInitially && notes.count > 1 {
                    isFanOpen = true
                    highlightedIndex = min(1, notes.count - 1)
                }
            }
    }

    private var stackButton: some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: "rectangle.stack.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isFanOpen ? Color.white : Color.accentColor)
                .frame(width: 48, height: 48)
                .background {
                    if isFanOpen {
                        Circle().fill(Color.accentColor)
                    } else {
                        Circle().fill(.regularMaterial)
                    }
                }
                .overlay(
                    Circle()
                        .strokeBorder(
                            isFanOpen ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.12),
                            lineWidth: 0.75
                        )
                )
                .shadow(color: .black.opacity(0.16), radius: 8, y: 3)

            Text("\(notes.count)")
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 18)
                .background(
                    Capsule()
                        .fill(isFanOpen ? Color.primary.opacity(0.75) : Color.accentColor)
                )
                .offset(x: 4, y: -4)
        }
        .scaleEffect(isPressing ? 0.93 : 1.0)
        .animation(.easeOut(duration: 0.12), value: isPressing)
        .contentShape(Circle())
        .gesture(stackGesture)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Notes stack, \(notes.count) notes")
        .accessibilityHint("Tap to view all notes, or hold and swipe up to switch")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            onOpenFullList()
        }
        .accessibilityIdentifier("floatingNotesStackButton")
    }

    private var stackGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if !isPressing {
                    isPressing = true
                    startHoldTimer()
                }

                let upward = -value.translation.height
                if !isFanOpen && upward >= swipeOpenThreshold {
                    openFan()
                }

                if isFanOpen {
                    let next = StackScrubMath.highlightedIndex(
                        translationY: value.translation.height,
                        itemCount: notes.count,
                        activationOffset: scrubActivationOffset,
                        stepHeight: scrubStepHeight
                    )
                    if next != highlightedIndex {
                        highlightedIndex = next
                        if next != nil {
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    }
                }
            }
            .onEnded { value in
                holdTask?.cancel()
                holdTask = nil
                isPressing = false

                if isFanOpen {
                    let chosen = highlightedIndex
                    isFanOpen = false
                    highlightedIndex = nil
                    if let chosen, notes.indices.contains(chosen) {
                        let target = notes[chosen]
                        if target.id != activeNoteID {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                        onSelectNote(target.id)
                    }
                } else {
                    let dist = hypot(value.translation.width, value.translation.height)
                    if dist < tapMaxDistance {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onOpenFullList()
                    }
                }
            }
    }

    private func startHoldTimer() {
        holdTask?.cancel()
        holdTask = Task {
            try? await Task.sleep(nanoseconds: holdDurationNanos)
            guard !Task.isCancelled else { return }
            if isPressing && !isFanOpen {
                openFan()
            }
        }
    }

    private func openFan() {
        holdTask?.cancel()
        holdTask = nil
        guard !isFanOpen else { return }
        isFanOpen = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private var fannedList: some View {
        let visible = StackScrubMath.visibleIndices(
            itemCount: notes.count,
            highlightedIndex: highlightedIndex,
            maxVisible: 7
        )
        let hasMoreAbove = (visible.last ?? 0) < notes.count - 1
        let hasMoreBelow = (visible.first ?? 0) > 0

        return VStack(alignment: .trailing, spacing: 6) {
            if hasMoreAbove {
                moreIndicator(systemImage: "chevron.up", count: notes.count - 1 - (visible.last ?? 0))
            }

            // Index 0 sits at the bottom closest to the button, ascending upward like macOS Downloads stack.
            ForEach(visible.reversed(), id: \.self) { idx in
                let note = notes[idx]
                let isHighlighted = highlightedIndex == idx
                let isCurrent = note.id == activeNoteID

                HStack(spacing: 8) {
                    if isCurrent {
                        Circle()
                            .fill(isHighlighted ? Color.white : Color.accentColor)
                            .frame(width: 6, height: 6)
                    }

                    Text(note.displayTitle)
                        .font(.subheadline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(
                            isHighlighted
                                ? Color.white
                                : (note.isBlank ? Color.secondary : Color.primary)
                        )
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .frame(maxWidth: 250, alignment: .trailing)
                .background {
                    if isHighlighted {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.accentColor)
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(.regularMaterial)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isHighlighted ? Color.accentColor : Color.primary.opacity(0.1),
                            lineWidth: 0.75
                        )
                )
                .shadow(
                    color: .black.opacity(isHighlighted ? 0.2 : 0.1),
                    radius: isHighlighted ? 10 : 5,
                    y: isHighlighted ? 4 : 2
                )
                .scaleEffect(isHighlighted ? 1.04 : 1.0, anchor: .trailing)
            }

            if hasMoreBelow {
                moreIndicator(systemImage: "chevron.down", count: visible.first ?? 0)
            }
        }
        .fixedSize(horizontal: true, vertical: true)
    }

    private func moreIndicator(systemImage: String, count: Int) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.semibold))
            Text("\(count) more")
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: Capsule())
    }
}
