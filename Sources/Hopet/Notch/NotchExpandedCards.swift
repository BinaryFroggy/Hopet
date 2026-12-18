import SwiftUI

// MARK: - Shared header

/// Shared top bar for expanded Dynamic Island cards: status dot + title + subtitle.
/// Collapsing is handled solely by the pull-up arrow at the top of NotchView, avoiding two close controls on screen.
struct NotchCardHeader: View {
    let accent: Color
    let title: String
    let subtitle: String?
    let onClose: () -> Void
    var showsCloseButton: Bool = false

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(accent)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                if let s = subtitle, !s.isEmpty {
                    Text(s)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if showsCloseButton {
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 18))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help("Close Dynamic Island")
            }
        }
    }
}

// MARK: - PermissionCard

struct NotchPermissionCard: View {
    let session: Session
    let pending: PendingPermission
    let onResolve: (_ decision: String, _ reason: String?) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NotchCardHeader(
                accent: .orange,
                title: "Permission · \(pending.toolName)",
                subtitle: session.displayTitle,
                onClose: onClose
            )

            if pending.details.isEmpty {
                Spacer(minLength: 0)
            } else {
                NotchPermissionDetails(details: pending.details)
            }

            HStack(spacing: 10) {
                Button("Deny") { onResolve("deny", nil) }
                    .buttonStyle(PixelButtonStyle(tint: SessionBubbleView.denyRose, prominent: true))
                Spacer(minLength: 0)
                Button("Handoff") { onResolve("ask", nil) }
                    .buttonStyle(PixelButtonStyle(tint: SessionBubbleView.handoffGray, prominent: true))
                Button("Allow") { onResolve("allow", nil) }
                    .keyboardShortcut(.return, modifiers: [])
                    .buttonStyle(PixelButtonStyle(tint: .green, prominent: true))
            }
        }
        .padding(16)
    }
}

// MARK: - PlanApprovalCard

struct NotchPlanApprovalCard: View {
    let session: Session
    let pending: PendingPermission
    let onResolve: (_ decision: String, _ reason: String?) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NotchCardHeader(
                accent: Color(red: 0.49, green: 0.78, blue: 0.96),
                title: "Plan Review",
                subtitle: session.displayTitle,
                onClose: onClose
            )

            ScrollView {
                Text(pending.plan ?? "(No plan text provided)")
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.white.opacity(0.06))
                    )
            }

            HStack(spacing: 10) {
                Button("Keep Planning") {
                    onResolve("deny", "User wants to keep planning")
                }
                .buttonStyle(NotchPillButtonStyle(tint: Color(white: 0.62)))
                Button("Approve") {
                    onResolve("allow", nil)
                }
                .buttonStyle(NotchPillButtonStyle(tint: Color(red: 0.30, green: 0.78, blue: 0.45)))
            }
        }
        .padding(16)
    }
}

// MARK: - AskUserCard

struct NotchAskUserCard: View {
    let session: Session
    let pending: PendingAskUser
    let onSubmit: (_ answers: [String: String], _ cancel: Bool) -> Void
    let onClose: () -> Void

    @State private var index: Int = 0
    @State private var answers: [String: String] = [:]
    /// multi-select staging: question -> array of checked labels (in click order).
    @State private var selected: [String: [String]] = [:]
    /// Free-text staging for a single question without options.
    @State private var freeText: [String: String] = [:]

    private var questions: [AskUserQuestionItem] { pending.questions }
    private var current: AskUserQuestionItem? {
        questions.indices.contains(index) ? questions[index] : nil
    }
    private var isLast: Bool { index >= questions.count - 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NotchCardHeader(
                accent: Color(red: 0.96, green: 0.78, blue: 0.36),
                title: "Awaiting Answer",
                subtitle: pageIndicator,
                onClose: onClose
            )

            if let q = current {
                Text(q.question)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let options = q.options, !options.isEmpty {
                            ForEach(options, id: \.label) { opt in
                                optionRow(for: opt, in: q)
                            }
                        } else {
                            TextField("Type an answer…", text: freeTextBinding(for: q))
                                .textFieldStyle(.plain)
                                .padding(10)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(Color.white.opacity(0.08))
                                )
                                .foregroundStyle(.white)
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                Button("Return to Terminal") { onSubmit([:], true) }
                    .buttonStyle(NotchPillButtonStyle(tint: Color(white: 0.62)))
                Spacer()
                if !isLast, currentSatisfied {
                    Button("Next") { withAnimation(.easeOut(duration: 0.18)) { index += 1 } }
                        .buttonStyle(NotchPillButtonStyle(tint: Color(red: 0.49, green: 0.78, blue: 0.96)))
                }
                Button(isLast ? "Submit" : "Go to Last") {
                    if isLast { submitAll() } else { index = questions.count - 1 }
                }
                .buttonStyle(NotchPillButtonStyle(tint: Color(red: 0.30, green: 0.78, blue: 0.45)))
                .disabled(!isLast || !allSatisfied)
            }
        }
        .padding(16)
    }

    private var pageIndicator: String {
        questions.count > 1 ? "Question \(index + 1) / \(questions.count) · \(session.displayTitle)" : session.displayTitle
    }

    @ViewBuilder
    private func optionRow(for opt: AskUserQuestionOption, in q: AskUserQuestionItem) -> some View {
        let multi = q.multiSelect ?? false
        let chosen: Bool = {
            if multi { return (selected[q.question] ?? []).contains(opt.label) }
            return answers[q.question] == opt.label
        }()
        Button {
            tapOption(opt, in: q, multi: multi)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: multi
                      ? (chosen ? "checkmark.square.fill" : "square")
                      : (chosen ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(chosen ? Color.accentColor : .white.opacity(0.5))
                VStack(alignment: .leading, spacing: 2) {
                    Text(opt.label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                    if let d = opt.description, !d.isEmpty {
                        Text(d)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(chosen ? Color.white.opacity(0.12) : Color.white.opacity(0.04))
            )
        }
        .buttonStyle(.plain)
    }

    private func tapOption(_ opt: AskUserQuestionOption, in q: AskUserQuestionItem, multi: Bool) {
        if multi {
            var cur = selected[q.question] ?? []
            if let i = cur.firstIndex(of: opt.label) {
                cur.remove(at: i)
            } else {
                cur.append(opt.label)
            }
            selected[q.question] = cur
            answers[q.question] = cur.joined(separator: ", ")
        } else {
            answers[q.question] = opt.label
            if !isLast, currentSatisfied {
                withAnimation(.easeOut(duration: 0.18)) { index += 1 }
            }
        }
    }

    private func freeTextBinding(for q: AskUserQuestionItem) -> Binding<String> {
        Binding(
            get: { freeText[q.question] ?? "" },
            set: { v in
                freeText[q.question] = v
                answers[q.question] = v
            }
        )
    }

    private var currentSatisfied: Bool {
        guard let q = current else { return false }
        let v = answers[q.question] ?? ""
        return !v.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var allSatisfied: Bool {
        questions.allSatisfy { q in
            let v = answers[q.question] ?? ""
            return !v.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func submitAll() {
        onSubmit(answers, false)
    }
}

// MARK: - DetailsCard

struct NotchDetailsCard: View {
    let session: Session?
    let pet: PetInstance
    let onClose: () -> Void

    @State private var now = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NotchCardHeader(
                accent: pet.aggregatedState.accentColor,
                title: title,
                subtitle: subtitle,
                onClose: onClose
            )

            VStack(alignment: .leading, spacing: 8) {
                NotchDetailLine(label: "Status", value: statusText)
                if let session {
                    NotchDetailLine(label: "Project", value: session.cwd)
                    NotchDetailBlock(label: "Last Prompt", text: session.lastPromptSnippet)
                    NotchDetailBlock(label: "Last Reply", text: session.lastAssistantMessage)
                } else {
                    NotchDetailBlock(label: "Conversation", text: nil)
                }
            }
        }
        .padding(16)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await MainActor.run { now = Date() }
            }
        }
    }

    private var title: String {
        guard let session else { return "Hopet · Idle" }
        return "\(session.tool.displayName) · \(session.displayTitle)"
    }

    private var subtitle: String? {
        guard let session else { return nil }
        return session.stateDurationPhrase(now: now)
    }

    private var statusText: String {
        guard let session else { return pet.aggregatedState.notchCaption }
        return "\(session.currentState.notchCaption) · \(session.stateDurationPhrase(now: now))"
    }
}

// MARK: - CompletedSummaryCard

struct NotchCompletedSummaryCard: View {
    let session: Session
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NotchCardHeader(
                accent: Color(red: 0.30, green: 0.78, blue: 0.45),
                title: "Session Complete · \(session.tool.displayName)",
                subtitle: session.displayTitle,
                onClose: onClose
            )

            Text(session.lastAssistantMessage ?? "—")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.82))
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
    }
}

// MARK: - Small components

private struct NotchDetailLine: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 52, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

private struct NotchDetailBlock: View {
    let label: String
    let text: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            Text(displayText)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(text == nil ? 0.42 : 0.84))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.white.opacity(0.06))
                )
        }
    }

    private var displayText: String {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "—"
        }
        return text
    }
}

/// Permission input blocks. Never line-limited or truncated, since Allow approves the whole input;
/// they fill the card's remaining height and scroll inside it.
private struct NotchPermissionDetails: View {
    let details: [PermissionDetail]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(details.enumerated()), id: \.offset) { _, detail in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(detail.label)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                        Text(detail.text)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.88))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.white.opacity(0.06))
                            )
                    }
                }
            }
        }
    }
}

/// Button style for Dynamic Island cards: capsule background + white text + light press feedback. tint sets the main color.
struct NotchPillButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(
                Capsule().fill(tint.opacity(configuration.isPressed ? 0.65 : 0.90))
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
