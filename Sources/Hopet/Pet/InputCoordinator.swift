import Foundation

/// Forwards the two kinds of synchronous decisions from the bubble UI to PermissionPrompter, which writes them back through the suspended socket
/// to hopet-emit and then to Claude.
///
/// v0.1 no longer offers "click the pet to start a new session" or "type a message in the bubble to inject into the session"
/// (see architecture.md §12.5), so there are no corresponding methods here.
@MainActor
public final class InputCoordinator {
    private unowned let registry: SessionRegistry
    private unowned let permissionPrompter: PermissionPrompter

    public init(registry: SessionRegistry, permissionPrompter: PermissionPrompter) {
        self.registry = registry
        self.permissionPrompter = permissionPrompter
    }

    /// Called when the user clicks Allow / Deny / Ask in the bubble UI.
    /// `reason` is only used for deny, carrying the plan-approval card's "Keep planning" or custom feedback text.
    public func resolvePermission(sessionId: String, requestId: String, decision: String, reason: String? = nil) {
        permissionPrompter.resolve(
            sessionId: sessionId,
            requestId: requestId,
            decision: decision,
            reason: reason
        )
    }

    /// Called when the user submits answers in the AskUserQuestion bubble.
    /// answers: question text -> user's answer string. cancel = true lets Claude use its own UI.
    public func resolveAskUser(sessionId: String, requestId: String, answers: [String: String], cancel: Bool = false) {
        permissionPrompter.resolveAskUser(
            sessionId: sessionId,
            requestId: requestId,
            answers: answers,
            cancel: cancel
        )
    }

    /// The user manually closes a bubble: removes that session from the registry.
    /// The transcriptToPrimary mapping is not cleared; this is a "soft" dismissal: if the session is still alive, the next
    /// userPrompt / preToolUse / permission_ask goes through EventRouter's cold-start path
    /// to rebuild the session and the bubble comes back; a truly dead session never gets events again, so the bubble stays cleared.
    /// cancelPending covers the rare case where "defaultCard still holds a pendingQuestion".
    public func dismissSession(_ sessionId: String) {
        permissionPrompter.cancelPending(sessionId: sessionId)
        registry.remove(sessionId)
    }
}
