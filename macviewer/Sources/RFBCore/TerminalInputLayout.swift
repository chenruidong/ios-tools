import CoreGraphics
import Foundation

/// Computed layout metrics for the adaptive terminal command input box.
public struct TerminalCommandLayoutMetrics: Equatable, Sendable {
    /// Target height of the word-wrapped text editor area.
    public let editorHeight: CGFloat
    /// Maximum allowed editor height in the current mode (adaptive vs manually expanded).
    public let maxEditorHeight: CGFloat
    /// True when the command wraps across 2+ lines or contains explicit newlines.
    public let isMultiline: Bool
    /// True when the input should render as the larger framed, word-wrapped command window.
    public let isLargeWindow: Bool
    /// True when the measured text exceeds `maxEditorHeight` and should scroll vertically inside the editor.
    public let shouldScroll: Bool
    /// Estimated number of visual/explicit lines currently in the command.
    public let estimatedLineCount: Int
    /// Whether the Expand/Compact window button should be shown.
    public let showExpandToggle: Bool

    public init(
        editorHeight: CGFloat,
        maxEditorHeight: CGFloat,
        isMultiline: Bool,
        isLargeWindow: Bool,
        shouldScroll: Bool,
        estimatedLineCount: Int,
        showExpandToggle: Bool
    ) {
        self.editorHeight = editorHeight
        self.maxEditorHeight = maxEditorHeight
        self.isMultiline = isMultiline
        self.isLargeWindow = isLargeWindow
        self.shouldScroll = shouldScroll
        self.estimatedLineCount = estimatedLineCount
        self.showExpandToggle = showExpandToggle
    }
}

/// Pure, cross-platform layout calculations for the adaptive terminal command prompt.
public enum TerminalInputLayout {
    public static let defaultFontSize: CGFloat = 15
    public static let singleLineHeight: CGFloat = 34
    public static let longCharacterThreshold: Int = 56
    public static let editorVerticalInset: CGFloat = 14 // 7pt top + 7pt bottom

    /// Computes adaptive height and large-window presentation metrics for a terminal command input.
    ///
    /// - Short single-line commands remain compact (`singleLineHeight`).
    /// - Commands that wrap past one line, contain newlines, or exceed `longCharacterThreshold`
    ///   automatically transition into a larger framed word-wrapped window growing smoothly up to
    ///   a viewport-proportional ceiling (~40% on iPad / ~34% on iPhone).
    /// - Manually expanding (`isManuallyExpanded = true`) enlarges the window further (~60% on iPad / ~50% on iPhone).
    public static func metrics(
        text: String,
        measuredTextHeight: CGFloat,
        availableHeight: CGFloat,
        isRegularWidth: Bool,
        isManuallyExpanded: Bool,
        fontSize: CGFloat = defaultFontSize
    ) -> TerminalCommandLayoutMetrics {
        let safeAvailable = max(240, availableHeight)
        let lineHeight = max(18, ceil(fontSize * 1.32))
        let minSingleLine = max(singleLineHeight, ceil(lineHeight + editorVerticalInset))

        let adaptiveCeiling: CGFloat = isRegularWidth
            ? min(240, max(128, floor(safeAvailable * 0.40)))
            : min(168, max(104, floor(safeAvailable * 0.34)))

        let expandedCeiling: CGFloat = isRegularWidth
            ? min(400, max(220, floor(safeAvailable * 0.60)))
            : min(290, max(172, floor(safeAvailable * 0.50)))

        let expandedFloor: CGFloat = isRegularWidth
            ? min(expandedCeiling, 180)
            : min(expandedCeiling, 140)

        let rawHeight = max(minSingleLine, ceil(measuredTextHeight))
        let hasExplicitNewline = text.contains("\n") || text.contains("\r")
        let wrapsBeyondSingleLine = !text.isEmpty && rawHeight > (minSingleLine + lineHeight * 0.45)
        let isMultiline = hasExplicitNewline || wrapsBeyondSingleLine
        let isLongText = text.count >= longCharacterThreshold
        let isLargeWindow = isManuallyExpanded || isMultiline || isLongText

        let estimatedLines: Int
        if text.isEmpty {
            estimatedLines = 1
        } else {
            let contentHeight = max(lineHeight, rawHeight - editorVerticalInset)
            let visualLines = max(1, Int(round(contentHeight / lineHeight)))
            let explicitLines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
            estimatedLines = max(visualLines, explicitLines)
        }

        let maxEditorHeight = isManuallyExpanded ? expandedCeiling : adaptiveCeiling
        let desiredHeight: CGFloat
        if isManuallyExpanded {
            desiredHeight = max(expandedFloor, min(rawHeight, expandedCeiling))
        } else if isLargeWindow {
            let largeWindowMin = min(maxEditorHeight, ceil(lineHeight * 2 + editorVerticalInset))
            desiredHeight = max(largeWindowMin, min(rawHeight, maxEditorHeight))
        } else {
            desiredHeight = minSingleLine
        }

        let shouldScroll = rawHeight > (maxEditorHeight + 1)
        let showExpandToggle = isLargeWindow || shouldScroll

        return TerminalCommandLayoutMetrics(
            editorHeight: desiredHeight,
            maxEditorHeight: maxEditorHeight,
            isMultiline: isMultiline,
            isLargeWindow: isLargeWindow,
            shouldScroll: shouldScroll,
            estimatedLineCount: estimatedLines,
            showExpandToggle: showExpandToggle
        )
    }
}
