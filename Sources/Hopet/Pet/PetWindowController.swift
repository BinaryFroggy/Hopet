import AppKit
import SwiftUI

/// Manages visibility and dragging of the single global pet window.
@MainActor
public final class PetWindowController {
    private let registry: SessionRegistry
    private let themes: ThemeStore
    private let configStore: ConfigStore
    private let inputCoordinator: InputCoordinator
    private var window: PetWindow?
    /// Where the user put the window. Stage-height changes rebuild the frame from here, so bubbles pushing the window
    /// down off the menu bar is temporary and the seal returns once they shrink. See features.md §3.3.2.
    private var anchorOrigin: CGPoint = .zero
    /// Mouse location minus window origin, captured when a drag starts; nil when no drag is in progress.
    private var dragGrabOffset: CGVector?

    public var isVisible: Bool { window?.isVisible == true }

    public init(
        registry: SessionRegistry,
        themes: ThemeStore,
        configStore: ConfigStore,
        inputCoordinator: InputCoordinator
    ) {
        self.registry = registry
        self.themes = themes
        self.configStore = configStore
        self.inputCoordinator = inputCoordinator
    }

    public func show() {
        ensureWindow().orderFrontRegardless()
    }

    public func hide() {
        window?.orderOut(nil)
    }

    public func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    public func locate() {
        let win = ensureWindow()
        win.makeKeyAndOrderFront(nil)
        // Simple "blink to locate": jiggle alpha once.
        win.alphaValue = 0.3
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.4
            win.animator().alphaValue = 1.0
        }
    }

    private func ensureWindow() -> PetWindow {
        if let existing = window { return existing }

        let origin = configStore.current.petPosition ?? Self.defaultOrigin()
        let stageView = PetStageView(
            registry: registry,
            themes: themes,
            onResolvePermission: { [weak self] sessionId, requestId, decision, reason in
                self?.inputCoordinator.resolvePermission(
                    sessionId: sessionId,
                    requestId: requestId,
                    decision: decision,
                    reason: reason
                )
            },
            onResolveAskUser: { [weak self] sessionId, requestId, answers, cancel in
                self?.inputCoordinator.resolveAskUser(
                    sessionId: sessionId,
                    requestId: requestId,
                    answers: answers,
                    cancel: cancel
                )
            },
            onDismiss: { [weak self] sessionId in
                self?.inputCoordinator.dismissSession(sessionId)
            },
            onStageHeightChange: { [weak self] height in
                self?.applyStageHeight(height)
            },
            onPetDragChanged: { [weak self] in
                self?.dragChanged()
            },
            onPetDragEnded: { [weak self] in
                self?.dragEnded()
            }
        )
        let initialHeight = PetStageView.stageHeight(sessions: registry.activeSessions)
        let hosting = FirstClickHostingView(rootView: stageView)
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: PetWindow.stageWidth, height: initialHeight))

        let win = PetWindow(contentView: hosting, initialOrigin: origin, initialHeight: initialHeight)
        // The borderless init skips constrainFrameRect; clamp explicitly in case the saved display is gone.
        win.setFrameOrigin(origin)
        anchorOrigin = win.frame.origin
        window = win
        return win
    }

    /// Bottom-right of the main screen on first launch (features.md §3.3.2); PetWindow's clamp keeps the edge inset.
    private static func defaultOrigin() -> CGPoint {
        guard let visible = NSScreen.main?.visibleFrame else { return .zero }
        return CGPoint(x: visible.maxX - PetWindow.stageWidth, y: visible.minY)
    }

    private func dragChanged() {
        guard let win = window else { return }
        let mouse = NSEvent.mouseLocation
        let offset = dragGrabOffset ?? CGVector(dx: mouse.x - win.frame.origin.x, dy: mouse.y - win.frame.origin.y)
        dragGrabOffset = offset
        win.setFrameOrigin(NSPoint(x: mouse.x - offset.dx, y: mouse.y - offset.dy))
        anchorOrigin = win.frame.origin
    }

    private func dragEnded() {
        dragGrabOffset = nil
        configStore.update { $0.petPosition = anchorOrigin }
    }

    /// Syncs the content height computed by PetStageView to the NSPanel. The seal is pinned to the window bottom, so
    /// the frame is rebuilt from anchorOrigin and only the top grows and shrinks with bubbles.
    /// setFrame re-clamps via PetWindow.constrainFrameRect; when bubbles push the top up to the menu bar,
    /// the whole window is pushed down until they shrink again.
    private func applyStageHeight(_ height: CGFloat) {
        guard let win = window, abs(win.frame.height - height) > 0.5 else { return }
        let newFrame = NSRect(origin: anchorOrigin, size: NSSize(width: PetWindow.stageWidth, height: height))
        win.setFrame(newFrame, display: true)
    }
}
