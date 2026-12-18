import SwiftUI

/// Semantic source for the Dynamic Island's expanded content. Any non-nil value triggers expansion; priority matches SessionBubbleView:
/// permission/planApproval > askUser > completed. All decisions derive from registry state;
/// there is no separate state machine: once PermissionPrompter clears pendingPermission, the reason disappears,
/// SwiftUI recomputes, and the Dynamic Island returns to collapsed.
public enum ExpandReason: Equatable {
    case permission(Session, PendingPermission)
    case planApproval(Session, PendingPermission)
    case askUser(Session, PendingAskUser)
    case completed(Session)
    case details(Session?)
}

public enum NotchPresentation: Equatable {
    case collapsed
    case expanded(height: CGFloat)
}

/// Derives the current expansion reason. `completedSuppressedSessionId` supports "auto-collapse the session summary after 3s":
/// the card uses Task.sleep to ask the container to add that session id to the suppression set, so the next recompute skips completed.
@MainActor
public func currentExpandReason(
    registry: SessionRegistry,
    completedSuppressedSessionId: String? = nil
) -> ExpandReason? {
    guard let sid = registry.pet.drivenBySessionId,
          let session = registry.session(sid) else {
        return nil
    }

    if let pp = session.pendingPermission {
        return pp.isPlanApproval ? .planApproval(session, pp) : .permission(session, pp)
    }
    if let ask = session.pendingAskUser {
        return .askUser(session, ask)
    }
    if registry.pet.aggregatedState == .completed,
       completedSuppressedSessionId != session.id {
        return .completed(session)
    }
    return nil
}

/// Dynamic Island SwiftUI view. `collapsed` is a 28pt top bar; `expanded` is a drop-down card occupying layout.expandedRect.
/// Window size changes are reported to NotchWindowController via `onPresentationChange`.
public struct NotchView: View {
    @ObservedObject var registry: SessionRegistry
    let layout: NotchDetector.Layout
    let onResolvePermission: (_ sessionId: String, _ requestId: String, _ decision: String, _ reason: String?) -> Void
    let onResolveAskUser: (_ sessionId: String, _ requestId: String, _ answers: [String: String], _ cancel: Bool) -> Void
    let onCloseNotch: () -> Void
    let onPresentationChange: (NotchPresentation) -> Void

    @State private var completedSuppressed: String? = nil
    @State private var completedHeldSessionId: String? = nil
    @State private var completedContentHeight: CGFloat = 0
    @State private var manualExpanded = false
    @State private var hoverCollapsed = false
    @State private var userCollapsedReasonIdentity: String? = nil

    private let expandedControlInset: CGFloat = 28

    public init(
        registry: SessionRegistry,
        layout: NotchDetector.Layout,
        onResolvePermission: @escaping (String, String, String, String?) -> Void,
        onResolveAskUser: @escaping (String, String, [String: String], Bool) -> Void,
        onCloseNotch: @escaping () -> Void,
        onPresentationChange: @escaping (NotchPresentation) -> Void
    ) {
        self.registry = registry
        self.layout = layout
        self.onResolvePermission = onResolvePermission
        self.onResolveAskUser = onResolveAskUser
        self.onCloseNotch = onCloseNotch
        self.onPresentationChange = onPresentationChange
    }

    private var reason: ExpandReason? {
        if let live = rawReason, identity(of: live) != userCollapsedReasonIdentity {
            return live
        }
        if manualExpanded { return .details(detailSession) }
        return nil
    }

    private var rawReason: ExpandReason? {
        if let live = currentExpandReason(registry: registry, completedSuppressedSessionId: completedSuppressed) {
            return live
        }
        guard registry.pet.aggregatedState == .idle,
              let held = completedHeldSessionId,
              completedSuppressed != held,
              let session = registry.session(held) else {
            return nil
        }
        return .completed(session)
    }

    private var detailSession: Session? {
        if let sid = registry.pet.drivenBySessionId,
           let session = registry.session(sid) {
            return session
        }
        return registry.activeSessions.sorted { a, b in
            if a.lastActivityAt != b.lastActivityAt { return a.lastActivityAt > b.lastActivityAt }
            return a.id < b.id
        }.first
    }

    private var presentation: NotchPresentation {
        guard let reason else { return .collapsed }
        return .expanded(height: expandedHeight(for: reason))
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            if let r = reason {
                let shape = NotchDropShape(radius: 22)
                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: layout.notchReservedHeight)
                    Color.clear
                        .frame(height: expandedControlInset)
                    expandedContent(r)
                }
                    .frame(maxWidth: .infinity, minHeight: expandedHeight(for: r), maxHeight: expandedHeight(for: r), alignment: .top)
                    .background(
                        shape.fill(Color.black)
                    )
                    .clipShape(shape)
                    .clipped()
                    .overlay(alignment: .top) {
                        collapseButton
                            .padding(.top, layout.notchReservedHeight + 6)
                    }
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: -8)),
                        removal: .opacity.combined(with: .offset(y: -6))
                    ))
            } else {
                let shape = NotchDropShape(radius: layout.topBarRect.height / 2)
                collapsedContent
                    .frame(width: layout.topBarRect.width, height: layout.topBarRect.height)
                    .background(shape.fill(Color.black))
                    .clipShape(shape)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.44, dampingFraction: 0.92, blendDuration: 0.12), value: presentation)
        .onAppear {
            onPresentationChange(presentation)
        }
        .onChange(of: presentation) { _, newValue in
            onPresentationChange(newValue)
        }
        .onChange(of: reasonIdentity) { _, _ in
            completedContentHeight = 0
        }
        .onChange(of: rawReasonIdentity) { _, newValue in
            if newValue == nil { userCollapsedReasonIdentity = nil }
        }
        .onChange(of: completedSessionId) { _, newValue in
            guard let newValue else { return }
            // The pet's completed state returns to idle after 2s; the notch completion summary needs to stay for its own 3s.
            completedSuppressed = nil
            completedHeldSessionId = newValue
            userCollapsedReasonIdentity = nil
        }
        .onPreferenceChange(NotchCompletedContentHeightKey.self) { height in
            guard height > 0 else { return }
            let rounded = ceil(height)
            if abs(rounded - completedContentHeight) > 1 {
                completedContentHeight = rounded
            }
        }
    }

    private var completedSessionId: String? {
        registry.pet.aggregatedState == .completed ? registry.pet.drivenBySessionId : nil
    }

    private var reasonIdentity: String {
        guard let reason else { return "collapsed" }
        return identity(of: reason)
    }

    private var rawReasonIdentity: String? {
        rawReason.map(identity(of:))
    }

    private func identity(of reason: ExpandReason) -> String {
        switch reason {
        case let .permission(session, pending):
            return "permission:\(session.id):\(pending.requestId)"
        case let .planApproval(session, pending):
            return "plan:\(session.id):\(pending.requestId)"
        case let .askUser(session, pending):
            return "ask:\(session.id):\(pending.requestId)"
        case let .completed(session):
            return "completed:\(session.id)"
        case let .details(session):
            return "details:\(session?.id ?? "none")"
        }
    }

    private func expandedHeight(for reason: ExpandReason) -> CGFloat {
        let maxHeight = layout.expandedRect.height
        let contentMaxHeight = max(0, maxHeight - layout.notchReservedHeight)
        let cardMaxHeight = max(0, contentMaxHeight - expandedControlInset)
        let raw: CGFloat = switch reason {
        case .permission:
            min(260, cardMaxHeight)
        case .planApproval:
            cardMaxHeight
        case .askUser:
            min(260, cardMaxHeight)
        case .completed:
            min(completedContentHeight > 0 ? completedContentHeight : 132, cardMaxHeight)
        case .details:
            min(260, cardMaxHeight)
        }
        return min(max(layout.notchReservedHeight + expandedControlInset + raw, layout.topBarRect.height), maxHeight)
    }

    private var collapseButton: some View {
        Button {
            collapseCurrentPanel()
        } label: {
            Image(systemName: "chevron.up.circle.fill")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.74))
        }
        .buttonStyle(.plain)
        .help("Collapse")
    }

    // MARK: - Collapsed

    @ViewBuilder
    private var collapsedContent: some View {
        let pet = registry.pet
        VStack(spacing: 0) {
            Color.clear
                .frame(height: layout.notchReservedHeight)
            HStack(spacing: 8) {
                Circle()
                    .fill(pet.aggregatedState.accentColor)
                    .frame(width: 8, height: 8)
                Text(pet.aggregatedState.notchCaption)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if hoverCollapsed {
                    Button {
                        manualExpanded = true
                        userCollapsedReasonIdentity = nil
                    } label: {
                        Image(systemName: "chevron.down.circle.fill")
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                    .buttonStyle(.plain)
                    .help("Show Details")
                }
            }
            .frame(maxWidth: .infinity, minHeight: layout.collapsedStripHeight, maxHeight: layout.collapsedStripHeight)
        }
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .onHover { hovering in
            hoverCollapsed = hovering
        }
    }

    // MARK: - Expanded

    @ViewBuilder
    private func expandedContent(_ r: ExpandReason) -> some View {
        switch r {
        case let .permission(session, pp):
            NotchPermissionCard(
                session: session,
                pending: pp,
                onResolve: { decision, reason in
                    onResolvePermission(session.id, pp.requestId, decision, reason)
                },
                onClose: onCloseNotch
            )
        case let .planApproval(session, pp):
            NotchPlanApprovalCard(
                session: session,
                pending: pp,
                onResolve: { decision, reason in
                    onResolvePermission(session.id, pp.requestId, decision, reason)
                },
                onClose: onCloseNotch
            )
        case let .askUser(session, ask):
            NotchAskUserCard(
                session: session,
                pending: ask,
                onSubmit: { answers, cancel in
                    onResolveAskUser(session.id, ask.requestId, answers, cancel)
                },
                onClose: onCloseNotch
            )
        case let .completed(session):
            NotchCompletedSummaryCard(
                session: session,
                onClose: onCloseNotch
            )
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: NotchCompletedContentHeightKey.self,
                        value: proxy.size.height
                    )
                }
            )
            .task(id: session.id) {
                // Auto-suppress after the summary shows for ~3s, so the next mutation recompute collapses the expansion.
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                completedSuppressed = session.id
                if completedHeldSessionId == session.id {
                    completedHeldSessionId = nil
                }
            }
        case let .details(session):
            NotchDetailsCard(
                session: session,
                pet: registry.pet,
                onClose: onCloseNotch
            )
        }
    }

    private func collapseCurrentPanel() {
        manualExpanded = false
        if let reason {
            userCollapsedReasonIdentity = identity(of: reason)
            if case let .completed(session) = reason {
                completedSuppressed = session.id
                if completedHeldSessionId == session.id {
                    completedHeldSessionId = nil
                }
            }
        }
    }
}

private struct NotchCompletedContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct NotchDropShape: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.width / 2, rect.height)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - r, y: rect.maxY),
            control: CGPoint(x: rect.maxX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - r),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        path.closeSubpath()
        return path
    }
}
