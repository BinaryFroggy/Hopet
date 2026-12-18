import AppKit

/// Detects whether the main screen has a notch and provides the Dynamic Island rect for the collapsed / expanded states.
public enum NotchDetector {
    public struct Layout {
        public let hasNotch: Bool
        public let screen: NSScreen
        /// Solid black reserved area at the top: on notched screens it covers from the top edge to the bottom of the system safe area,
        /// preventing a gap between the physical notch's lower edge and the bottom of the menu bar.
        public let notchReservedHeight: CGFloat
        /// Height of the bottom strip that actually carries the status text / dot in the collapsed state.
        public let collapsedStripHeight: CGFloat
        /// Collapsed state: starts at the screen's top edge with a notch; sits below the menu bar without one.
        public let topBarRect: CGRect
        /// Maximum area of the expanded state: extends down from the screen top with a notch, from below the menu bar without one.
        /// The actual height wraps the measured content and never exceeds this rect's height.
        public let expandedRect: CGRect
    }

    private struct NotchGeometry {
        let rect: CGRect
    }

    /// The collapsed state prefers to match the physical notch width, so the default doesn't become a wide capsule across the menu bar.
    private static let fallbackCollapsedWidth: CGFloat = 184
    private static let collapsedMinWidth: CGFloat = 160
    private static let collapsedMaxWidth: CGFloat = 220
    private static let collapsedNotchPadding: CGFloat = 0
    private static let collapsedStripHeight: CGFloat = 26
    /// Maximum width of the expanded state (pt). Expands to both sides from the collapsed width.
    private static let expandedMaxWidth: CGFloat = 560
    /// Minimum margin between the expanded area and the screen edge.
    private static let expandedSideMargin: CGFloat = 48

    public static func detect() -> Layout? {
        guard let screen = preferredScreen() else { return nil }
        let safeTop = screen.safeAreaInsets.top
        let frame = screen.frame
        let visible = screen.visibleFrame
        let hasNotch = safeTop > 0
        let topAnchorY = hasNotch ? frame.maxY : visible.maxY
        let notchReservedHeight = hasNotch ? safeTop : 0

        let collapsedWidth = Self.collapsedWidth(for: screen, hasNotch: hasNotch)
        let collapsedHeight = notchReservedHeight + Self.collapsedStripHeight
        let topBar = CGRect(
            x: frame.midX - collapsedWidth / 2,
            y: topAnchorY - collapsedHeight,
            width: collapsedWidth,
            height: collapsedHeight
        )

        let expandedWidth = min(expandedMaxWidth, max(320, visible.width - expandedSideMargin * 2))
        let expandedHeight = min(frame.height / 4, max(120, visible.height - 40))
        let expanded = CGRect(
            x: frame.midX - expandedWidth / 2,
            y: topAnchorY - expandedHeight,
            width: expandedWidth,
            height: expandedHeight
        )

        return Layout(
            hasNotch: hasNotch,
            screen: screen,
            notchReservedHeight: notchReservedHeight,
            collapsedStripHeight: Self.collapsedStripHeight,
            topBarRect: topBar,
            expandedRect: expanded
        )
    }

    private static func preferredScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
    }

    private static func collapsedWidth(for screen: NSScreen, hasNotch: Bool) -> CGFloat {
        guard hasNotch, let notchWidth = notchGeometry(on: screen)?.rect.width else {
            return fallbackCollapsedWidth
        }
        return min(collapsedMaxWidth, max(collapsedMinWidth, notchWidth + collapsedNotchPadding))
    }

    /// `auxiliaryTop*Area` is Swift-private in the SDK, so use KVC to read the
    /// ObjC properties and infer the notch gap between the two menu bar
    /// auxiliary areas. See DevDocs/features.md §3.2.
    private static func notchGeometry(on screen: NSScreen) -> NotchGeometry? {
        guard let leftValue = screen.value(forKey: "auxiliaryTopLeftArea") as? NSValue,
              let rightValue = screen.value(forKey: "auxiliaryTopRightArea") as? NSValue else {
            return nil
        }
        let left = leftValue.rectValue
        let right = rightValue.rectValue
        let gap = right.minX - left.maxX
        guard gap > 0 else { return nil }

        let top = max(left.maxY, right.maxY)
        let bottom = min(left.minY, right.minY)
        let height = top - bottom
        guard height > 0 else { return nil }
        return NotchGeometry(rect: CGRect(x: left.maxX, y: bottom, width: gap, height: height))
    }
}
