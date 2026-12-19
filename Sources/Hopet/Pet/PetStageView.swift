import SwiftUI

/// One pet + the column of session bubbles right above its head. The whole thing lives in PetWindow.
///
/// Bubbles stack bottom-up: the one closest to the pet is the "first bubble" (the oldest session), newer ones go higher;
/// new sessions slide in from above on top of existing bubbles, and old bubbles keep their position. The visible height is estimated from
/// `maxVisibleBubbles` default cards; beyond that the ScrollView anchors
/// the oldest bubble at the bottom, newer bubbles overflow off the top, and the PixelScrollThumb on the right hints to scroll up.
public struct PetStageView: View {
    @ObservedObject var registry: SessionRegistry
    @ObservedObject var themes: ThemeStore
    /// (sessionId, requestId, decision, reason). `reason` is non-nil only on the plan-approval card's deny path.
    let onResolvePermission: (String, String, String, String?) -> Void
    /// (sessionId, requestId, answers, cancel)
    let onResolveAskUser: (String, String, [String: String], Bool) -> Void
    /// Manual close: the user clicks the ✕ in the top-right of defaultCard as a fallback to clear zombie bubbles.
    /// A live session closed by mistake reappears on the next state event's cold start.
    let onDismiss: (String) -> Void
    /// Called when the window's required height changes (bubbles added/removed / pending expanded/collapsed). PetWindowController
    /// resizes the NSPanel accordingly while keeping origin.y fixed, so the seal's bottom stays pinned and the top grows with content.
    let onStageHeightChange: (CGFloat) -> Void
    /// Dragging the seal moves the whole window. The controller reads the global mouse location itself, so the
    /// gesture only reports phases: window-local coordinates shift as the window moves and would feed back.
    let onPetDragChanged: () -> Void
    let onPetDragEnded: () -> Void

    @State private var now: Date = Date()
    @State private var scrollMetrics = ScrollMetrics()
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private static let scrollSpaceName = "petStageScroll"

    /// Number of default cards meant to be visible at once; the 6th one starts scrolling.
    private static let maxVisibleBubbles: Int = 5
    /// Estimated height of a single default card.
    /// Actual metrics of SessionBubbleView.defaultCard:
    ///   padding 8x2 + first line ~16 + spacing 4 + second line 9pt x lineLimit(2) ~ 22
    ///   = 58; plus PixelChrome strokeInset+1 = 3x2 = 6 -> ~64.
    /// The old value 56 only covered a 1-line reply; with 2-line replies the estimate was "too short" before measurement arrived,
    /// and `.frame(minHeight: viewportHeight, alignment: .bottom)` pushed the top content out of view.
    /// 76 leaves extra buffer (mixed CJK/Latin text can reach 16pt line height) so the first frame shows everything.
    private static let defaultBubbleHeight: CGFloat = 76
    /// Conservative estimated height of expanded cards. When a pending first appears, the ScrollView still holds the old default height,
    /// so these hints must expand the viewport first; the next GeometryReader pass then measures the real height.
    private static let permissionBubbleHeight: CGFloat = 340
    private static let planApprovalBubbleHeight: CGFloat = 430
    private static let askUserBubbleHeight: CGFloat = 390
    private static let legacyQuestionBubbleHeight: CGFloat = 120
    /// Upper bound of the regular bubble visible area: about 5 default cards + spacing.
    private static let defaultBubbleAreaMaxHeight: CGFloat =
        defaultBubbleHeight * CGFloat(maxVisibleBubbles)
        + interBubbleSpacing * CGFloat(maxVisibleBubbles - 1)
        + contentVerticalPadding * 2
    /// Upper bound of the bubble visible area: the larger of "5 default cards" and "a single plan-approval card".
    /// Total window height = bubble block (<= this bound) + seal + bottom margin, shrinking dynamically with the actual bubble count,
    /// instead of a fixed 620 for the worst case; otherwise with no bubbles the top would be empty air and the seal pinned to the window
    /// bottom could never be dragged into the upper half of the screen. Bubbles beyond the bound scroll inside the ScrollView.
    static let maxBubbleViewportHeight: CGFloat =
        max(defaultBubbleAreaMaxHeight, planApprovalBubbleHeight)
    /// Top/bottom safe margin reserved for the stroke inside the ScrollView content.
    private static let contentVerticalPadding: CGFloat = 1
    /// Visual spacing between the bubble column and the top of the pet's head.
    private static let bubbleToPetGap: CGFloat = 6
    /// Vertical spacing between bubbles.
    private static let interBubbleSpacing: CGFloat = 6
    /// Margin between the pet and the window bottom. After clamping to the screen bottom, this is the safe distance between the seal and the dock.
    static let petBottomPadding: CGFloat = 30

    public init(
        registry: SessionRegistry,
        themes: ThemeStore,
        onResolvePermission: @escaping (String, String, String, String?) -> Void,
        onResolveAskUser: @escaping (String, String, [String: String], Bool) -> Void,
        onDismiss: @escaping (String) -> Void = { _ in },
        onStageHeightChange: @escaping (CGFloat) -> Void = { _ in },
        onPetDragChanged: @escaping () -> Void = {},
        onPetDragEnded: @escaping () -> Void = {}
    ) {
        self.registry = registry
        self.themes = themes
        self.onResolvePermission = onResolvePermission
        self.onResolveAskUser = onResolveAskUser
        self.onDismiss = onDismiss
        self.onStageHeightChange = onStageHeightChange
        self.onPetDragChanged = onPetDragChanged
        self.onPetDragEnded = onPetDragEnded
    }

    private var pet: PetInstance {
        registry.pet
    }

    /// Sessions in the list (across all AI tools): sorted by `startedAt` descending, newest at the head of the array, oldest at the end.
    /// The last VStack item (array end) = oldest session = right above the pet's head; new sessions are inserted at the top.
    private var sessions: [Session] {
        registry.activeSessions
            .sorted { $0.startedAt > $1.startedAt }
    }

    /// Viewport height: fully determined by the estimate, **no longer using measured feedback**.
    /// The old `min(max(measured, estimated), maxHeight)` combined with `.frame(minHeight: viewportHeight)`
    /// formed a loop where measured and viewport drove each other; once the estimate was low (e.g. 2-line reply > 1-line estimate),
    /// the viewport stayed at the old value for a frame and the content top was pushed out of the ScrollView by alignment .bottom,
    /// visually showing "the bubble is taller than the viewport and cut off".
    /// Now one-way: session shape changes -> estimate recomputed -> viewport synced directly; measured is only used for the scroll bar.
    static func bubbleViewportHeight(sessions: [Session]) -> CGFloat {
        guard !sessions.isEmpty else { return 0 }
        let estimated = estimatedBubbleContentHeight(sessions: sessions)
        return min(estimated, maxBubbleViewportHeight)
    }

    /// Total window height: bubble block (0 when empty) + seal + bottom margin. Used by PetWindowController
    /// to set the NSPanel height dynamically, keeping origin.y fixed so the seal's bottom stays put and no empty space piles up on top.
    static func stageHeight(sessions: [Session]) -> CGFloat {
        let viewport = bubbleViewportHeight(sessions: sessions)
        let bubbleBlock = sessions.isEmpty ? 0 : viewport + bubbleToPetGap
        return bubbleBlock + PetBadgeView.renderedSize + petBottomPadding
    }

    private static func estimatedBubbleContentHeight(sessions: [Session]) -> CGFloat {
        let bubblesHeight = sessions.reduce(CGFloat(0)) { partial, session in
            partial + estimatedBubbleHeight(session)
        }
        let spacingCount = max(sessions.count - 1, 0)
        return bubblesHeight
            + PetStageView.interBubbleSpacing * CGFloat(spacingCount)
            + PetStageView.contentVerticalPadding * 2
    }

    private static func estimatedBubbleHeight(_ session: Session) -> CGFloat {
        switch session.pendingKind {
        case .permission: return PetStageView.permissionBubbleHeight
        case .planApproval: return PetStageView.planApprovalBubbleHeight
        case .askUser: return PetStageView.askUserBubbleHeight
        case .legacyQuestion: return PetStageView.legacyQuestionBubbleHeight
        case .none: return PetStageView.defaultBubbleHeight
        }
    }

    public var body: some View {
        let sessions = self.sessions
        let ids = sessions.map(\.id)
        let pendingSig = pendingSignature(of: sessions)
        let viewportHeight = PetStageView.bubbleViewportHeight(sessions: sessions)
        let stageH = PetStageView.stageHeight(sessions: sessions)

        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: PetStageView.interBubbleSpacing) {
                        ForEach(sessions) { session in
                            SessionBubbleView(
                                bubble: makeBubble(session: session),
                                isLeader: pet.drivenBySessionId == session.id,
                                stateDurationPhrase: session.stateDurationPhrase(now: now),
                                onResolvePermission: { decision, reason in
                                    guard let pp = session.pendingPermission else { return }
                                    onResolvePermission(session.id, pp.requestId, decision, reason)
                                },
                                onResolveAskUser: { answers, cancel in
                                    guard let pa = session.pendingAskUser else { return }
                                    onResolveAskUser(session.id, pa.requestId, answers, cancel)
                                },
                                onDismiss: { onDismiss(session.id) }
                            )
                            .id(session.id)
                            .transition(.asymmetric(
                                insertion: .move(edge: .top).combined(with: .opacity),
                                removal: .opacity
                            ))
                        }
                    }
                    // Keep the 1px stroke from being clipped by the ScrollView.
                    .padding(.vertical, PetStageView.contentVerticalPadding)
                    // When a pending popup temporarily enlarges the viewport but the content is shorter than one screen,
                    // keep the bubbles growing upward from the seal's head instead of snapping to the top of the ScrollView.
                    .frame(minHeight: viewportHeight, alignment: .bottom)
                    .background(
                        GeometryReader { inner in
                            Color.clear
                                .preference(
                                    key: ScrollMetricsKey.self,
                                    value: ScrollMetrics(
                                        contentHeight: inner.size.height,
                                        offset: -inner.frame(in: .named(PetStageView.scrollSpaceName)).minY
                                    )
                                )
                        }
                    )
                }
                .coordinateSpace(name: PetStageView.scrollSpaceName)
                .frame(height: viewportHeight)
                .overlay(alignment: .trailing) {
                    PixelScrollThumb(
                        contentHeight: scrollMetrics.contentHeight,
                        viewportHeight: viewportHeight,
                        offset: scrollMetrics.offset
                    )
                    .padding(.trailing, 2)
                }
                .padding(.bottom, sessions.isEmpty ? 0 : PetStageView.bubbleToPetGap)
                .animation(.spring(response: 0.32, dampingFraction: 0.82), value: ids)
                .onPreferenceChange(ScrollMetricsKey.self) { metrics in
                    let previousContentHeight = scrollMetrics.contentHeight
                    scrollMetrics = metrics
                    guard abs(metrics.contentHeight - previousContentHeight) > 1 else { return }
                    DispatchQueue.main.async {
                        scrollToFocus(proxy: proxy, animated: true)
                    }
                }
                .onAppear {
                    scrollToFocus(proxy: proxy, animated: false)
                }
                .onChange(of: ids) { _, _ in
                    scrollToFocus(proxy: proxy, animated: true)
                }
                // When a single session switches between default <-> permission / plan-approval / askUser,
                // the ids don't change but the card height jumps from ~56 to ~395. The viewport cap can fit the large card,
                // but the ScrollView position doesn't realign itself; an explicit scrollTo is needed to show the popup fully.
                .onChange(of: pendingSig) { _, _ in
                    scrollToFocus(proxy: proxy, animated: true)
                }
            }

            PetBadgeView(
                state: pet.aggregatedState,
                theme: themes.activeTheme
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { _ in onPetDragChanged() }
                    .onEnded { _ in onPetDragEnded() }
            )

            Spacer().frame(height: PetStageView.petBottomPadding)
        }
        .frame(width: PetWindow.stageWidth, height: stageH, alignment: .bottom)
        .onReceive(timer) { now = $0 }
        .onAppear { onStageHeightChange(stageH) }
        .onChange(of: stageH) { _, newHeight in onStageHeightChange(newHeight) }
    }

    /// The session id in the current list that "should be auto-focused": the first one showing a large pending card.
    /// When several are pending, take the first in sessions order (newest sessions are at the front, so the user sees the latest notification first).
    private func pendingFocusId(in sessions: [Session]) -> String? {
        sessions.first { $0.pendingKind != nil }?.id
    }

    /// Pending state digest: used only for onChange equality. It must capture "which session entered/left pending"
    /// as well as pending kind changes; permission <-> planApproval <-> askUser differ a lot in expanded height
    /// and must trigger realignment, so the digest includes kind.rawValue.
    private func pendingSignature(of sessions: [Session]) -> [String] {
        sessions.compactMap { s in
            s.pendingKind.map { "\(s.id):\($0.rawValue)" }
        }
    }

    /// Scrolls the ScrollView to the bubble that "should be focused", so neither popups nor the default anchor get clipped.
    /// Priority: large pending card > oldest default anchor. Cards near the edges use .top / .bottom anchors;
    /// otherwise SwiftUI's default minimal-scroll behavior leaves large cards half visible.
    private func scrollToFocus(proxy: ScrollViewProxy, animated: Bool) {
        let snap = self.sessions
        guard !snap.isEmpty else { return }

        let targetId: String
        let anchor: UnitPoint
        if let pendingId = pendingFocusId(in: snap),
           let idx = snap.firstIndex(where: { $0.id == pendingId }) {
            targetId = pendingId
            if idx == 0 {
                anchor = .top
            } else if idx == snap.count - 1 {
                anchor = .bottom
            } else {
                anchor = .center
            }
        } else {
            targetId = snap[snap.count - 1].id
            anchor = .bottom
        }

        let scroll = { proxy.scrollTo(targetId, anchor: anchor) }
        if animated {
            withAnimation(.easeOut(duration: 0.25)) { scroll() }
        } else {
            scroll()
        }
    }

    private func makeBubble(session: Session) -> SessionBubble {
        SessionBubble(
            id: session.id,
            tool: session.tool,
            displayTitle: session.displayTitle,
            hasTitle: session.title != nil,
            displayCwd: session.cwdLastComponent,
            state: session.currentState,
            lastAssistantMessage: session.lastAssistantMessage,
            pendingQuestion: session.pendingQuestion,
            pendingAskUser: session.pendingAskUser,
            pendingPermission: session.pendingPermission
        )
    }
}

/// Scroll metrics: total content height + current downward offset (distance from content top to viewport top; grows when scrolling down).
private struct ScrollMetrics: Equatable {
    var contentHeight: CGFloat = 0
    var offset: CGFloat = 0
}

private struct ScrollMetricsKey: PreferenceKey {
    static let defaultValue = ScrollMetrics()
    static func reduce(value: inout ScrollMetrics, nextValue: () -> ScrollMetrics) {
        value = nextValue()
    }
}

/// Pixel-style scroll bar thumb: shown only when the content exceeds the viewport.
/// Colors follow colorScheme to match PixelChrome; non-interactive (it doesn't handle dragging).
private struct PixelScrollThumb: View {
    @Environment(\.colorScheme) private var colorScheme
    let contentHeight: CGFloat
    let viewportHeight: CGFloat
    let offset: CGFloat

    private static let pixel: CGFloat = 2
    private static let thumbWidth: CGFloat = 6
    private static let minThumbHeight: CGFloat = 14

    var body: some View {
        GeometryReader { proxy in
            let trackHeight = proxy.size.height
            let overflow = max(0, contentHeight - viewportHeight)
            if overflow > 1 {
                let ratio = max(0, min(1, viewportHeight / max(contentHeight, 1)))
                let thumbH = max(PixelScrollThumb.minThumbHeight, Self.quantize(trackHeight * ratio))
                let normalized = min(max(offset / overflow, 0), 1)
                let thumbY = Self.quantize((trackHeight - thumbH) * normalized)
                let isDark = colorScheme == .dark
                let bodyFill: Color = isDark
                    ? Color(red: 0.32, green: 0.32, blue: 0.36)
                    : Color(red: 0.86, green: 0.86, blue: 0.90)
                let highlight: Double = isDark ? 0.30 : 0.70

                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(Color.black.opacity(0.25))
                        .frame(width: PixelScrollThumb.thumbWidth, height: thumbH)
                        .offset(x: PixelScrollThumb.pixel, y: PixelScrollThumb.pixel)
                    Rectangle()
                        .fill(bodyFill)
                        .frame(width: PixelScrollThumb.thumbWidth, height: thumbH)
                        .overlay(alignment: .top) {
                            Rectangle()
                                .fill(Color.white.opacity(highlight))
                                .frame(height: PixelScrollThumb.pixel)
                        }
                        .overlay(Rectangle().stroke(Color.black.opacity(0.85), lineWidth: 1))
                        .offset(y: thumbY)
                }
                .animation(.easeOut(duration: 0.12), value: [thumbH, thumbY])
            }
        }
        .frame(width: PixelScrollThumb.thumbWidth + PixelScrollThumb.pixel)
        .allowsHitTesting(false)
    }

    /// Snaps to a 2px grid so the pixel grain isn't blurred by sub-pixel antialiasing.
    private static func quantize(_ value: CGFloat) -> CGFloat {
        (value / pixel).rounded() * pixel
    }
}
