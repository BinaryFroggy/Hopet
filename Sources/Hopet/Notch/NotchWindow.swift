import AppKit
import Combine
import SwiftUI

/// Window hosting the Dynamic Island: a transparent borderless panel extending down from the top of the screen. The window itself provides the
/// "stay at or above the menu bar" level and the ability to animate its frame between collapsed / expanded. The background is drawn in SwiftUI.
public final class NotchWindow: NSPanel {
    public init(rect: NSRect, contentView: NSView) {
        super.init(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        // Part of the notch's lower edge lies within the system menu bar area; below the menu bar level it gets covered, leaving a visible gap.
        // The window width is narrowed to the physical notch gap, so raising it to statusBar + 1 only covers the notch's center area.
        self.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        self.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        contentView.autoresizingMask = [.width, .height]
        self.contentView = contentView
        self.ignoresMouseEvents = false
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

@MainActor
public final class NotchWindowController {
    private var window: NotchWindow?
    private let registry: SessionRegistry
    private let inputCoordinator: InputCoordinator
    /// Injects the "user closed the Dynamic Island" side effect: SceneRouter writes `notch.enabled = false`
    /// to UserDefaults; the controller never touches UserDefaults itself, avoiding a loop with SceneRouter's
    /// subscription chain.
    private let onUserRequestedClose: () -> Void
    private var currentLayout: NotchDetector.Layout?

    public init(
        registry: SessionRegistry,
        inputCoordinator: InputCoordinator,
        onUserRequestedClose: @escaping () -> Void
    ) {
        self.registry = registry
        self.inputCoordinator = inputCoordinator
        self.onUserRequestedClose = onUserRequestedClose
    }

    public func show() {
        guard window == nil else { return }
        guard let layout = NotchDetector.detect() else { return }

        // Machines without a notch: the fallback top bar is hidden by default to avoid covering the menu bar.
        // It only shows after the user turns on notch.fallbackBarEnabled in the Notch preferences.
        if !layout.hasNotch {
            let fallback = UserDefaults.standard.object(forKey: "notch.fallbackBarEnabled") as? Bool ?? false
            guard fallback else {
                HopetLog.info("notch bar skipped (no notch + fallback disabled)")
                return
            }
        }

        currentLayout = layout

        // Start at the collapsed top bar size so it blends with the physical notch right at launch.
        let initialRect = topBarFrame(in: layout)

        let view = NSHostingView(rootView: NotchView(
            registry: registry,
            layout: layout,
            onResolvePermission: { [weak self] sid, rid, dec, reason in
                self?.inputCoordinator.resolvePermission(
                    sessionId: sid, requestId: rid, decision: dec, reason: reason
                )
            },
            onResolveAskUser: { [weak self] sid, rid, answers, cancel in
                self?.inputCoordinator.resolveAskUser(
                    sessionId: sid, requestId: rid, answers: answers, cancel: cancel
                )
            },
            onCloseNotch: { [weak self] in
                self?.onUserRequestedClose()
            },
            onPresentationChange: { [weak self] presentation in
                self?.applyPresentation(presentation)
            }
        ))
        view.frame = NSRect(origin: .zero, size: initialRect.size)

        let win = NotchWindow(rect: initialRect, contentView: view)
        window = win
        win.orderFrontRegardless()
        HopetLog.info("notch bar shown (hasNotch=\(layout.hasNotch))")

        // Derive a presentation from the current registry once at launch, e.g. for the edge case where
        // a pending decision already exists at launch, so we don't have to wait for the next mutation to expand.
        if currentExpandReason(registry: registry) != nil {
            applyPresentation(.expanded(height: layout.topBarRect.height))
        }
    }

    public func hide() {
        window?.orderOut(nil)
        window = nil
        currentLayout = nil
    }

    /// Switches the window frame to the collapsed / expanded size.
    /// SwiftUI content has already been laid out before the frame changes; the window animation reveals the contentView,
    /// and NSHostingView follows via autoresizingMask, visually "expanding downward and outward from the center".
    private func applyPresentation(_ presentation: NotchPresentation) {
        guard let win = window, let layout = currentLayout else { return }
        win.hasShadow = presentation != .collapsed
        let target: NSRect = switch presentation {
        case .collapsed:
            topBarFrame(in: layout)
        case let .expanded(height):
            expandedFrame(height: height, in: layout)
        }
        if NSEqualRects(win.frame, target) { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.42
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ctx.allowsImplicitAnimation = true
            win.animator().setFrame(target, display: true)
        }
    }

    /// Collapsed window frame: flush with the screen top with a notch; below the menu bar in fallback mode without one.
    private func topBarFrame(in layout: NotchDetector.Layout) -> NSRect {
        var rect = layout.topBarRect
        if !layout.hasNotch {
            rect.origin.y = layout.screen.visibleFrame.maxY - rect.height
        }
        return rect
    }

    /// Expanded window frame: horizontally centered, top anchor fixed, expanding downward by content height.
    private func expandedFrame(height: CGFloat, in layout: NotchDetector.Layout) -> NSRect {
        var rect = layout.expandedRect
        rect.size.height = min(max(height, layout.topBarRect.height), layout.expandedRect.height)
        rect.origin.y = layout.expandedRect.maxY - rect.height
        return rect
    }
}
