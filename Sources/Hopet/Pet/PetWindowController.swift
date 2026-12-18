import AppKit
import SwiftUI

/// Manages visibility and dragging of the single global pet window.
@MainActor
public final class PetWindowController {
    private let registry: SessionRegistry
    private let themes: ThemeStore
    private let inputCoordinator: InputCoordinator
    private var window: PetWindow?

    public var isVisible: Bool { window?.isVisible == true }

    public init(
        registry: SessionRegistry,
        themes: ThemeStore,
        inputCoordinator: InputCoordinator
    ) {
        self.registry = registry
        self.themes = themes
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

        let origin = registry.pet.screenPosition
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
            }
        )
        let initialHeight = PetStageView.stageHeight(sessions: registry.activeSessions)
        let hosting = FirstClickHostingView(rootView: stageView)
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: PetWindow.stageWidth, height: initialHeight))

        let win = PetWindow(contentView: hosting, initialOrigin: origin, initialHeight: initialHeight)
        window = win
        return win
    }

    /// Syncs the content height computed by PetStageView to the NSPanel. The seal is pinned to the window bottom, so
    /// origin.y stays fixed and only height changes: the window top grows and shrinks with bubbles while the seal's screen position stays constant.
    /// setFrame re-clamps via PetWindow.constrainFrameRect; when bubbles push the top up to the menu bar,
    /// the whole window is pushed down.
    private func applyStageHeight(_ height: CGFloat) {
        guard let win = window else { return }
        let current = win.frame
        guard abs(current.height - height) > 0.5 else { return }
        let newFrame = NSRect(x: current.origin.x, y: current.origin.y,
                              width: PetWindow.stageWidth, height: height)
        win.setFrame(newFrame, display: true)
    }
}
