import SwiftUI

/// A single session bubble. Always shown as a pixel-style rounded rectangle card, adapting its content to pendingPermission /
/// pendingAskUser / pendingQuestion; the idle state shows cwd / title / status badge.
///
/// Interactive input only appears on the two paths wired synchronously through the PermissionRequest hook:
/// - `pendingPermission`: Allow / Deny / Ask buttons, replying through the suspended socket.
/// - `pendingAskUser`: structured AskUserQuestion answers, replying with `updatedInput.answers`.
///
/// Other cases (idle / legacy fire-and-forget pendingQuestion) only show status info
/// and no longer offer a "free-form message" input: macOS has no reliable cross-terminal-host reverse stdin injection path
/// (TIOCSTI is restricted by the controlling tty, AppleScript only covers iTerm/Terminal, and third-party processes
/// can't get the PTY master fd spawned by IDE/CLI extensions).
public struct SessionBubbleView: View {
    /// Decision button colors. Both pair with PixelButtonStyle(prominent: true) -> solid background + white text.
    /// Deny uses rose (a visual warning without the harshness of pure red); hand-off uses mid-light gray (distinct from Allow's status green).
    static let denyRose = Color(red: 0.92, green: 0.32, blue: 0.50)
    static let handoffGray = Color(white: 0.62)

    let bubble: SessionBubble
    let isLeader: Bool
    /// Description: shows "running for X" while running, "X ago" when idle.
    let stateDurationPhrase: String
    /// (decision, reason). `decision` is one of {"allow", "deny", "ask"}; `reason` only matters on the deny path
    /// (carrying plan-approval's default "Keep planning" reason or the user's custom feedback).
    let onResolvePermission: (String, String?) -> Void
    /// AskUserQuestion answer submission callback. `answers` looks like `{ "question text": "answer" }`;
    /// `cancel = true` means the user cancelled (letting Claude use its own UI).
    let onResolveAskUser: ([String: String], Bool) -> Void
    /// Manual close: the user clicks the ✕ in the top-right of defaultCard / askUserCard.
    /// A live session closed by mistake is rebuilt on the next state event's cold start (see InputCoordinator.dismissSession).
    let onDismiss: () -> Void

    public init(
        bubble: SessionBubble,
        isLeader: Bool,
        stateDurationPhrase: String,
        onResolvePermission: @escaping (String, String?) -> Void = { _, _ in },
        onResolveAskUser: @escaping ([String: String], Bool) -> Void = { _, _ in },
        onDismiss: @escaping () -> Void = {}
    ) {
        self.bubble = bubble
        self.isLeader = isLeader
        self.stateDurationPhrase = stateDurationPhrase
        self.onResolvePermission = onResolvePermission
        self.onResolveAskUser = onResolveAskUser
        self.onDismiss = onDismiss
    }

    @FocusState private var inputFocused: Bool
    /// Staged answers for structured AskUserQuestion: question text -> user's current input.
    @State private var elicitationAnswers: [String: String] = [:]
    /// Set of currently checked labels in multiSelect mode: question text -> labels.
    /// On submit, advanceOrSubmit joins the set in insertion order into a single string written to elicitationAnswers,
    /// keeping the external protocol (`[String: String]`) unchanged.
    @State private var elicitationSelected: [String: [String]] = [:]
    /// Current page index for multiple questions. Always 0 for a single question.
    @State private var elicitationIndex: Int = 0
    /// "Custom feedback" input on the ExitPlanMode card. Used as the deny reason on submit.
    @State private var planFeedback: String = ""

    /// Square particles rendered during the "burst" animation (8-bit style, no soft glow).
    @State private var popParticles: [PopParticle] = []

    public var body: some View {
        ZStack {
            cardBody

            // Burst particle layer: 8-bit style uses squares instead of circles, hard-edged strokes, no blur.
            ForEach(popParticles) { p in
                Rectangle()
                    .fill(bubble.state.accentColor)
                    .overlay(Rectangle().stroke(Color.black.opacity(0.85), lineWidth: 1))
                    .frame(width: p.size, height: p.size)
                    .offset(x: p.offsetX, y: p.offsetY)
                    .opacity(p.opacity)
                    .scaleEffect(p.scale)
            }
            .allowsHitTesting(false)
        }
    }

    /// Feedback animation when a decision button is pressed: scatter particles first, then call the closure to write back the decision.
    /// Once `pendingPermission` / `pendingAskUser` is resolved the protocol layer clears the field,
    /// and the view naturally re-renders back to the default card (there is no longer a "small bubble shrinks back" behavior).
    private func popThen(_ action: @escaping () -> Void) {
        guard popParticles.isEmpty else { return }  // Debounce: ignore repeat triggers during the animation
        let count = 10
        popParticles = (0..<count).map { i in
            PopParticle(
                angle: Double(i) * (360.0 / Double(count)) + Double.random(in: -14...14),
                size: CGFloat.random(in: 5...11),
                offsetX: 0,
                offsetY: 0,
                opacity: 1.0,
                scale: 0.6
            )
        }

        // Particle burst + fade out
        withAnimation(.easeOut(duration: 0.5)) {
            for i in popParticles.indices {
                let radians = popParticles[i].angle * .pi / 180
                let dist = CGFloat.random(in: 55...110)
                popParticles[i].offsetX = CGFloat(cos(radians)) * dist
                popParticles[i].offsetY = CGFloat(sin(radians)) * dist
                popParticles[i].opacity = 0
                popParticles[i].scale = 1.2
            }
        }

        // Let the big bubble start disappearing slightly later, creating a layered "pop -> scatter" effect.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            action()
        }
        // Clean up particles after the animation so they don't accumulate.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            popParticles = []
        }
    }

    /// Card body: every variant shares the same pixel rounded-rectangle shell; only the inner content adapts to
    /// pendingPermission / pendingAskUser / pendingQuestion.
    /// Priority: plan-approval > permission > AskUserQuestion answers > legacy fire-and-forget pendingQuestion > default info card.
    @ViewBuilder
    private var cardBody: some View {
        if let pp = bubble.pendingPermission, pp.isPlanApproval {
            planApprovalCard.modifier(decisionChrome())
        } else if bubble.pendingPermission != nil {
            permissionCard.modifier(decisionChrome())
        } else if bubble.pendingAskUser != nil {
            elicitationCard.modifier(decisionChrome())
        } else if bubble.pendingQuestion != nil {
            askUserCard.modifier(decisionChrome())
        } else {
            defaultCard.modifier(decisionChrome())
        }
    }

    /// Shared shell for large bubbles: pixel-style rounded rectangle. The leader session gets a slightly thicker stroke to show who drives the pet.
    private func decisionChrome() -> PixelChrome {
        PixelChrome(
            cornerRadius: 10,
            accent: bubble.state.accentColor,
            strokeWidth: isLeader ? 2.5 : 2,
            strokeColor: Color.black.opacity(0.92)
        )
    }

    /// "Hand off to terminal" X button in the top-right of permission / plan-approval cards: xmark on a handoffGray circle.
    @ViewBuilder
    private func handoffXButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(SessionBubbleView.handoffGray))
        }
        .buttonStyle(.plain)
        .help("Hand off to terminal")
    }

    /// Cancel button in the top-right of elicitation / askUser cards: palette-rendered xmark.circle.fill.
    @ViewBuilder
    private func paletteDismissButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.white, SessionBubbleView.handoffGray)
        }
        .buttonStyle(.plain)
    }

    /// "Clear bubble" button in the top-right of defaultCard / askUserCard:
    /// smaller and lower-contrast than paletteDismissButton so it doesn't stand out on idle cards.
    /// Only removes the session from the registry; a live session's next event rebuilds the bubble via cold start, while zombie bubbles disappear for good.
    @ViewBuilder
    private func defaultDismissButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Color.white)
                .frame(width: 14, height: 14)
                .background(Circle().fill(Color.secondary.opacity(0.45)))
        }
        .buttonStyle(.plain)
        .help("Dismiss this bubble (if the session is still active, it will reappear on the next state change)")
    }

    /// Permission request card (triggered by the PermissionRequest hook).
    private var permissionCard: some View {
        let pp = bubble.pendingPermission!
        return VStack(alignment: .leading, spacing: 10) {
            // Header: tool name (caps tracking) + subtle close.
            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(bubble.state.accentColor)
                Text(pp.toolName.uppercased())
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                handoffXButton { popThen { onResolvePermission("ask", nil) } }
            }

            // Main title
            Text("\(bubble.tool.displayName) wants to run this action")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)

            // Details: never line-limited, since Allow approves the whole input; long input scrolls inside a capped block.
            if !pp.details.isEmpty {
                detailBlock {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(pp.details.enumerated()), id: \.offset) { _, detail in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(detail.label)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    Text(detail.text)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.primary)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180)
                }
            }

            // Action buttons: every button plays the burst animation before calling back
            HStack(spacing: 6) {
                Button("Deny") { popThen { onResolvePermission("deny", nil) } }
                    .buttonStyle(PixelButtonStyle(tint: SessionBubbleView.denyRose, prominent: true))
                Spacer()
                Button("Handoff") { popThen { onResolvePermission("ask", nil) } }
                    .buttonStyle(PixelButtonStyle(tint: SessionBubbleView.handoffGray, prominent: true))
                Button("Allow") { popThen { onResolvePermission("allow", nil) } }
                    .keyboardShortcut(.return, modifiers: [])
                    .buttonStyle(PixelButtonStyle(tint: .green, prominent: true))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 300)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Card dedicated to ExitPlanMode. auto-accept isn't replicated: the hook protocol can't express a session-level mode switch,
    /// and faking it as "ask" would make the user click twice. A footer hint tells the user to switch it in the terminal.
    private var planApprovalCard: some View {
        let pp = bubble.pendingPermission!

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Approve this plan?")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                handoffXButton { popThen { onResolvePermission("ask", nil) } }
            }

            if let plan = pp.plan {
                detailBlock {
                    ScrollView {
                        Text(plan)
                            .font(.system(size: 10))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 180)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                planOptionRow(index: 1, label: "Run the plan", isPrimary: true) {
                    popThen { onResolvePermission("allow", nil) }
                }
                planOptionRow(index: 2, label: "Keep planning") {
                    popThen { onResolvePermission("deny", "User wants to keep planning") }
                }
            }

            TextField("Or tell Claude what to do instead…", text: $planFeedback, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
                .focused($inputFocused)
                .font(.system(size: 10))
                .onSubmit { submitPlanFeedback() }

            Text("To auto-approve future runs, press Shift+Tab in the Claude Code terminal to toggle auto-accept mode")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A single option row in the plan-approval card: numbered badge on the left + label. `isPrimary` highlights the first item (matching CC's default focus).
    @ViewBuilder
    private func planOptionRow(
        index: Int,
        label: String,
        isPrimary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text("\(index)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isPrimary ? Color.white : .secondary)
                    .frame(width: 18, height: 18)
                    .background(
                        Circle().fill(isPrimary ? Color.accentColor : Color.secondary.opacity(0.18))
                    )
                Text(label)
                    .font(.system(size: 12, weight: isPrimary ? .semibold : .regular))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isPrimary ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10))
            )
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: [])
    }

    private func submitPlanFeedback() {
        let trimmed = planFeedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        planFeedback = ""
        popThen { onResolvePermission("deny", trimmed) }
    }

    /// Shared container for detail blocks (background tint + thin border).
    @ViewBuilder
    private func detailBlock<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
            )
    }

    /// Structured AskUserQuestion card: after answering, updatedInput.answers is written back synchronously through the suspended socket.
    /// Multiple questions are paged, and the last page submits everything in one reply. This path works across all terminal hosts (protocol-level, not system-level).
    private var elicitationCard: some View {
        let pa = bubble.pendingAskUser!
        let total = max(1, pa.questions.count)
        let idx = min(elicitationIndex, total - 1)
        let current: AskUserQuestionItem? = pa.questions.indices.contains(idx) ? pa.questions[idx] : nil

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(total > 1 ? "❓ Waiting for your answer (\(idx + 1)/\(total))" : "❓ Waiting for your answer")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                paletteDismissButton {
                    popThen { onResolveAskUser([:], true) }
                }
            }

            if let q = current {
                Text(q.question)
                    .font(.system(size: 10))
                    .foregroundStyle(.primary)
                    .lineLimit(4)

                if let opts = q.options, !opts.isEmpty {
                    // Single-select: tapping an option submits. Multi-select: tapping toggles, and the "Send" button submits.
                    // Option count / description length are decided by the external protocol, so wrap in a ScrollView to handle extremes.
                    let multi = q.multiSelect == true
                    let selected = elicitationSelected[q.question] ?? []
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(opts, id: \.label) { opt in
                                let isSelected = multi && selected.contains(opt.label)
                                Button(action: {
                                    if multi {
                                        toggleSelection(question: q.question, option: opt.label)
                                    } else {
                                        elicitationAnswers[q.question] = opt.label
                                        advanceOrSubmit(pa: pa)
                                    }
                                }) {
                                    HStack(alignment: .top, spacing: 5) {
                                        if multi {
                                            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                                .padding(.top, 1)
                                        }
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(opt.label)
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(.primary)
                                            if let desc = opt.description, !desc.isEmpty {
                                                Text(desc)
                                                    .font(.system(size: 9))
                                                    .foregroundStyle(.secondary)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 5)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(Color.secondary.opacity(isSelected ? 0.22 : 0.12))
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                // No custom input box in multiSelect: the checked set already expresses the multi-select semantics,
                // and also showing a text field would blur the "buttons + text input + which one wins" path.
                if q.multiSelect != true {
                    TextField("Custom answer…", text: bindingForAnswer(of: q.question), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                        .focused($inputFocused)
                        .font(.system(size: 10))
                        .onSubmit { advanceOrSubmit(pa: pa) }
                }
            }

            HStack {
                if idx > 0 {
                    Button("Previous") { elicitationIndex = idx - 1 }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Spacer()
                Button(idx < total - 1 ? "Next" : "Send") {
                    advanceOrSubmit(pa: pa)
                }
                .keyboardShortcut(.return, modifiers: [])
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!hasAnswer(for: current))
            }
        }
        .padding(10)
        .frame(width: 300)
        .frame(minHeight: 180, maxHeight: 380)
        .onAppear { inputFocused = true }
    }

    private func bindingForAnswer(of question: String) -> Binding<String> {
        Binding(
            get: { elicitationAnswers[question] ?? "" },
            set: { elicitationAnswers[question] = $0 }
        )
    }

    private func advanceOrSubmit(pa: PendingAskUser) {
        let total = pa.questions.count
        let idx = min(elicitationIndex, max(0, total - 1))
        let q = pa.questions.indices.contains(idx) ? pa.questions[idx] : nil
        if let q {
            // multiSelect: join the checked set in insertion order into a ", "-separated string and write it to elicitationAnswers.
            // The answers protocol requires String values; the model still recognizes text like "Blue, Purple" as multiple choices.
            if q.multiSelect == true {
                let selected = elicitationSelected[q.question] ?? []
                guard !selected.isEmpty else { return }
                elicitationAnswers[q.question] = selected.joined(separator: ", ")
            } else {
                let cur = (elicitationAnswers[q.question] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cur.isEmpty else { return }
            }
        }
        if idx < total - 1 {
            elicitationIndex = idx + 1
            return
        }
        // Submitting the last question: burst first, then write back the answers; the bubble disappears afterwards.
        let trimmed = elicitationAnswers.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.value.isEmpty }
        popThen { onResolveAskUser(trimmed, false) }
        elicitationAnswers.removeAll()
        elicitationSelected.removeAll()
        elicitationIndex = 0
    }

    private func toggleSelection(question: String, option: String) {
        var current = elicitationSelected[question] ?? []
        if let i = current.firstIndex(of: option) {
            current.remove(at: i)
        } else {
            current.append(option)
        }
        elicitationSelected[question] = current
    }

    /// Availability of the "Next" / "Send" button: multiSelect checks the checked set, single-select checks the text input.
    private func hasAnswer(for q: AskUserQuestionItem?) -> Bool {
        guard let q else { return false }
        if q.multiSelect == true {
            return !(elicitationSelected[q.question]?.isEmpty ?? true)
        }
        return !(elicitationAnswers[q.question] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    /// Legacy fire-and-forget pendingQuestion card (PreToolUse `tool_name=AskUserQuestion` path).
    /// This path carries no requestId and can't reply synchronously, so it only shows a hint asking the user to answer in the original terminal.
    /// pendingQuestion is usually cleared by the protocol layer on the next state change, returning the view to defaultCard;
    /// the ✕ in the top-right is a fallback that lets the user clear zombie cards (when the event never arrives).
    private var askUserCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                Text("❓ Waiting for your answer")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                defaultDismissButton { popThen(onDismiss) }
            }
            if let q = bubble.pendingQuestion {
                Text(q)
                    .font(.system(size: 10))
                    .foregroundStyle(.primary)
                    .lineLimit(4)
            }
            Text("Please answer in the originating terminal / Claude UI.")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(width: 260)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Default card: two-line layout:
    /// - Line 1: status dot + `cwd · title` (cwd only without a title) + stateDurationPhrase on the right
    /// - Line 2: the start of Claude's most recent reply, 9pt secondary, at most 2 lines; falls back to the status badge without a reply
    ///   (the first line's right side already carries timing via the duration phrase; this fallback avoids an empty line jittering the card)
    private var defaultCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Circle()
                    .fill(bubble.state.accentColor)
                    .frame(width: 6, height: 6)

                Text(headerLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                Text(stateDurationPhrase)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()

                defaultDismissButton { popThen(onDismiss) }
            }

            Text(secondLineText)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(width: 260, alignment: .leading)
    }

    /// First line: `cwd · title` when there is a real title, otherwise just cwd.
    private var headerLabel: String {
        bubble.hasTitle
            ? "\(bubble.displayCwd) · \(bubble.displayTitle)"
            : bubble.displayCwd
    }

    /// Second line: prefer the start of the most recent reply; without one, fall back to the status badge text (avoids card height jumps).
    private var secondLineText: String {
        if let msg = bubble.lastAssistantMessage, !msg.isEmpty {
            return msg
        }
        return bubble.state.badgeLabel
    }
}

/// A single pixel square during the burst animation.
private struct PopParticle: Identifiable {
    let id = UUID()
    let angle: Double      // Burst direction (degrees)
    let size: CGFloat
    var offsetX: CGFloat
    var offsetY: CGFloat
    var opacity: Double
    var scale: CGFloat
}
