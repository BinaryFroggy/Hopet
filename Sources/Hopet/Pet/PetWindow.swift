import AppKit
import SwiftUI

/// Non-activating, all-Spaces, floating NSPanel hosting the single pet.
public final class PetWindow: NSPanel {
    /// Pet stage width. The seal (128px) is pinned to the window bottom and bubbles stack upward from above its head;
    /// the width fits the widest bubble card (plan-approval = 320) plus margin. The window height is no longer fixed; instead
    /// PetStageView computes it from the actual bubble count (see `stageHeight(sessions:)`) and
    /// PetWindowController applies it to the frame dynamically. With no bubbles the window only fits the seal, avoiding empty space on top
    /// and a seal pinned to the window bottom that can't be dragged into the upper half of the screen.
    /// Dragging is constrained to screen.visibleFrame via constrainFrameRect, so it never leaves the screen.
    public static let stageWidth: CGFloat = 380

    public init(contentView: NSView, initialOrigin: CGPoint, initialHeight: CGFloat) {
        let frame = NSRect(origin: initialOrigin, size: NSSize(width: PetWindow.stageWidth, height: initialHeight))
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.level = NSWindow.Level(Int(CGWindowLevelForKey(.floatingWindow)) + 1)
        self.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        self.isMovableByWindowBackground = true
        self.hidesOnDeactivate = false
        self.contentView = contentView
        self.title = "Hopet"
        self.titlebarAppearsTransparent = true
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    /// Both dragging and programmatic frame changes pass through here. Fully constrains the window to the current screen's visibleFrame (minus menu bar / dock).
    /// An extra `horizontalEdgeInset` margin is kept horizontally so the seal has some breathing room from the screen edge.
    /// When the window is larger than visibleFrame it no longer insists on fitting, only on staying in bounds.
    private static let horizontalEdgeInset: CGFloat = 30

    /// Pure clamp function: given a rect and visibleFrame, locks the rect into the visible area using horizontalEdgeInset.
    /// AppKit coordinates have y pointing up: visible.minY is the top of the dock, maxY is the bottom of the menu bar.
    private static func clamp(_ rect: NSRect, into visible: NSRect) -> NSRect {
        var r = rect
        if r.width + horizontalEdgeInset * 2 <= visible.width {
            r.origin.x = min(max(r.origin.x, visible.minX + horizontalEdgeInset),
                             visible.maxX - horizontalEdgeInset - r.width)
        }
        if r.height <= visible.height {
            r.origin.y = min(max(r.origin.y, visible.minY), visible.maxY - r.height)
        }
        return r
    }

    /// isMovableByWindowBackground dragging calls setFrameOrigin directly, bypassing constrainFrameRect,
    /// so it must be intercepted here for all four sides to be clamped.
    public override func setFrameOrigin(_ point: NSPoint) {
        super.setFrameOrigin(constrainFrameRect(NSRect(origin: point, size: frame.size), to: self.screen).origin)
    }

    public override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(constrainFrameRect(frameRect, to: self.screen), display: flag)
    }

    /// System paths (zoom / display switching / NSWindowRestoration) + setFrame/setFrameOrigin all go through this.
    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        let target = screen ?? self.screen ?? NSScreen.main
        guard let visible = target?.visibleFrame else { return frameRect }
        return PetWindow.clamp(frameRect, into: visible)
    }
}

/// `NSHostingView` subclass: delivers the first click straight to the button while the window isn't key,
/// instead of macOS swallowing it to "activate the window" (typical case: the user is in the Claude terminal,
/// switches to the pet bubble and clicks "Allow", and the first click seems to do nothing).
public final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
