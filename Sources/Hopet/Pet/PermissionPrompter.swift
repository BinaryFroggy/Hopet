import AppKit
import Foundation

/// Handles the two synchronously suspended hook reply paths:
///   1. PermissionRequest (general tool call) -> user clicks Allow/Deny in the bubble -> reply `{behavior}`.
///   2. PermissionRequest (tool_name == "AskUserQuestion") -> user fills in answers in the bubble -> reply
///      `{behavior:"allow", updatedInput:{...original tool_input, answers:{...}}}`.
///
/// Both paths share one `pending: requestId -> reply` table, distinguished by separate enqueue/resolve entry points.
///
/// No active timeout: if the user doesn't click, the bubble stays. hopet-emit falls back to the terminal UI on its own after 30s (outputs `{}`);
/// after the user allows/denies in the terminal, Claude fires PostToolUse / PostToolUseFailure,
/// and EventRouter calls `cancelPending(sessionId:)` on those events to clear the corresponding bubble.
@MainActor
public final class PermissionPrompter {
    private unowned let registry: SessionRegistry
    private var pending: [String: @Sendable (Data?) -> Void] = [:]

    public init(registry: SessionRegistry) {
        self.registry = registry
    }

    // MARK: - Permission (regular tool calls)

    /// Called by SocketServer after receiving a permission_ask frame (anything other than AskUserQuestion takes this path).
    public func enqueue(_ event: StateEvent, channel: SocketServer.ClientChannel) {
        guard let requestId = event.requestId, !requestId.isEmpty else {
            channel.reply(nil)
            return
        }

        let toolName = event.stringValue(forKey: "tool_name") ?? "Unknown"
        // Read the nested tool_input, not the flat "tool_input.*" keys: hopet-emit cuts those at 256 chars,
        // and Allow approves the full input.
        let toolInput = (event.anyValue(forKey: "tool_input") as? [String: Any]) ?? [:]
        let details = PermissionDetails.make(toolName: toolName, toolInput: toolInput)
        // ExitPlanMode uses the generic permission_ask hook, but its tool_input carries the whole plan markdown.
        // Trim + truncate once here: avoids rescanning multi-KB text on every 1Hz bubble re-render,
        // and the 16 KiB cap guards against abnormally long payloads (IPC frames allow 1 MiB, but the display box can't fit that).
        let plan: String? = {
            guard toolName == PendingPermission.exitPlanModeTool,
                  let raw = toolInput["plan"] as? String else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return String(trimmed.prefix(16_384))
        }()

        pending[requestId] = { data in channel.reply(data) }
        registry.patch(event.sessionId) { s in
            s.pendingPermission = PendingPermission(
                requestId: requestId,
                toolName: toolName,
                details: details,
                plan: plan
            )
        }

        registerDisconnectCleanup(channel: channel, sessionId: event.sessionId, requestId: requestId)
    }

    /// hopet-emit died before the user answered (typical: a terminal deny in cc kills the child process) => clear the bubble proactively.
    /// Sends no reply; only clears the pending table + moves the state machine out of the permissionPrompt/askUser substate so no stale UI is left.
    /// `[weak self]` captures a var, which can't go straight into a @Sendable Task closure; rebind it to a let constant first.
    private func registerDisconnectCleanup(
        channel: SocketServer.ClientChannel,
        sessionId: String,
        requestId: String
    ) {
        channel.onPeerDisconnect { [weak self] in
            guard let strong = self else { return }
            Task { @MainActor [strong] in
                strong.handlePeerDisconnect(sessionId: sessionId, requestId: requestId)
            }
        }
    }

    /// Picks the state machine event matching the cleared pending kind:
    /// - permission path -> `.postToolUse`, so `permissionPrompt` returns to the previous state.
    /// - askUser path -> `.askUserResolved`, so `askUser` returns to `responding`.
    /// The state machine table has no `(.askUser, .postToolUse)`; using `.postToolUse` everywhere would freeze the pet animation on the askUser path.
    private func handlePeerDisconnect(sessionId: String, requestId: String) {
        guard pending.removeValue(forKey: requestId) != nil else { return }
        let sid = sessionId.hopetShortId
        let rid = requestId.hopetShortId
        HopetLog.trace("peer-disconnect", "sid=\(sid) reqId=\(rid) (emit died before user answered)")

        let wasAskUser = registry.session(sessionId)?.pendingAskUser?.requestId == requestId
        registry.patch(sessionId) { s in
            if s.pendingPermission?.requestId == requestId {
                s.pendingPermission = nil
            }
            if s.pendingAskUser?.requestId == requestId {
                s.pendingAskUser = nil
            }
        }
        let advanceEvent: EventKind = wasAskUser ? .askUserResolved : .postToolUse
        if let current = registry.session(sessionId)?.currentState,
           let next = SessionStateMachine.nextState(from: current, event: advanceEvent) {
            registry.transition(sessionId: sessionId, to: next)
        }
    }

    /// Called after the user clicks a decision in the bubble. decision is one of {"allow", "deny", "ask"}.
    /// "ask" lets Claude use its own terminal UI (hopet-emit outputs {} to hand back control).
    /// `reason` is feedback text sent to Claude only on deny (e.g. plan-approval's "Keep planning" or custom feedback).
    public func resolve(sessionId: String, requestId: String, decision: String, reason: String? = nil) {
        let sid = sessionId.hopetShortId
        let rid = requestId.hopetShortId
        guard let reply = pending.removeValue(forKey: requestId) else {
            // Already closed by the socket timeout fallback; only the UI needs clearing.
            HopetLog.trace("resolve", "STALE sid=\(sid) reqId=\(rid) decision=\(decision)")
            registry.patch(sessionId) { s in
                if s.pendingPermission?.requestId == requestId {
                    s.pendingPermission = nil
                }
            }
            advancePastPermission(sessionId: sessionId)
            return
        }
        HopetLog.trace("resolve", "sid=\(sid) reqId=\(rid) decision=\(decision)")
        let payload = PermissionResponse(requestId: requestId, decision: decision, reason: reason)
        reply(encodeResponse(payload))

        registry.patch(sessionId) { s in
            if s.pendingPermission?.requestId == requestId {
                s.pendingPermission = nil
            }
        }
        advancePastPermission(sessionId: sessionId)
    }

    /// A decision in the bubble ends the permission interaction; optimistically move permissionPrompt -> responding so the animation resumes immediately.
    /// Don't wait for Claude's remote PostToolUse: host hook behavior is inconsistent on the deny path, and on the allow path PostToolUse
    /// may arrive late; (.responding, .postToolUse) -> nil in the state machine keeps it idempotent when the real frame arrives.
    /// Parallels resolveAskUser's optimistic switch back via askUserResolved.
    private func advancePastPermission(sessionId: String) {
        guard let session = registry.session(sessionId),
              let next = SessionStateMachine.nextState(from: session.currentState, event: .postToolUse) else {
            return
        }
        registry.transition(sessionId: sessionId, to: next)
    }

    // MARK: - AskUserQuestion (elicitation)

    /// Taken when SocketServer receives a permission_ask frame with `tool_name == "AskUserQuestion"`.
    public func enqueueAskUser(_ event: StateEvent, channel: SocketServer.ClientChannel) {
        guard let requestId = event.requestId, !requestId.isEmpty else {
            channel.reply(nil)
            return
        }

        let toolInputDict = (event.anyValue(forKey: "tool_input") as? [String: Any]) ?? [:]
        let questions = parseQuestions(toolInputDict["questions"])
        let originalJSON = (try? JSONSerialization.data(withJSONObject: toolInputDict, options: [])) ?? Data()

        // Also clear the simple pendingQuestion set earlier by the fire-and-forget PreToolUse, to avoid conflicting bubble content.
        pending[requestId] = { data in channel.reply(data) }
        registry.patch(event.sessionId) { s in
            s.pendingQuestion = nil
            s.pendingAskUser = PendingAskUser(
                requestId: requestId,
                questions: questions,
                originalToolInputJSON: originalJSON
            )
        }

        registerDisconnectCleanup(channel: channel, sessionId: event.sessionId, requestId: requestId)
    }

    /// The user submits answers. answers looks like `{ "question text": "answer" }`, mapped in questions order.
    /// Also supports cancel: passing cancel = true replies deny, letting Claude use its own UI.
    public func resolveAskUser(sessionId: String, requestId: String, answers: [String: String], cancel: Bool = false) {
        let sid = sessionId.hopetShortId
        let rid = requestId.hopetShortId
        guard let reply = pending.removeValue(forKey: requestId) else {
            HopetLog.trace("askuser", "STALE sid=\(sid) reqId=\(rid) cancel=\(cancel)")
            registry.patch(sessionId) { s in
                if s.pendingAskUser?.requestId == requestId {
                    s.pendingAskUser = nil
                }
            }
            return
        }

        // Default behavior: cancel -> deny; otherwise -> allow + updatedInput.
        let response: PermissionResponse
        if cancel {
            HopetLog.trace("askuser", "resolve sid=\(sid) reqId=\(rid) decision=deny(cancel)")
            response = PermissionResponse(requestId: requestId, decision: "deny", reason: "User cancelled")
        } else if let pending = registry.session(sessionId)?.pendingAskUser,
                  pending.requestId == requestId {
            HopetLog.trace("askuser", "resolve sid=\(sid) reqId=\(rid) decision=allow answers=\(answers.count)")
            let merged = mergeAnswers(into: pending.originalToolInputJSON, answers: answers)
            response = PermissionResponse(
                requestId: requestId,
                decision: "allow",
                updatedInput: AnyCodable(merged)
            )
        } else {
            HopetLog.trace("askuser", "STALE-pending sid=\(sid) reqId=\(rid)")
            response = PermissionResponse(requestId: requestId, decision: "deny", reason: "Stale request")
        }

        reply(encodeResponse(response))

        registry.patch(sessionId) { s in
            if s.pendingAskUser?.requestId == requestId {
                s.pendingAskUser = nil
            }
        }

        // Optimistically switch back to responding: answering in the bubble counts as askUser resolved, without waiting for the
        // ask_user_resolved frame delivered by the remote PostToolUse. Otherwise, when the hook is missed / the host has no PostToolUse (e.g. manual triggering),
        // the pet would get stuck in the ask-user animation. (.responding, .askUserResolved) -> nil in the state machine,
        // so the remote frame arriving later is a no-op, idempotent.
        if let session = registry.session(sessionId),
           let next = SessionStateMachine.nextState(from: session.currentState, event: .askUserResolved) {
            registry.transition(sessionId: sessionId, to: next)
        }
    }

    // MARK: - External resolution

    /// Called by EventRouter on postToolUse / error / askUserResolved:
    /// it means the pending decision on that session was already handled externally (terminal UI / Claude itself),
    /// so Hopet only needs to clear the pending table entry + the pending-decision markers on the bubble.
    /// Calling reply(nil) makes SocketServer close the fd, which both frees resources and lets hopet-emit's
    /// blocking read hit EOF, output `{}` and exit.
    public func cancelPending(sessionId: String) {
        guard let session = registry.session(sessionId) else { return }
        // Return early when nothing is pending, so every postToolUse / error doesn't trigger registry.patch and a full-tree re-render.
        guard session.pendingPermission != nil
            || session.pendingAskUser != nil
            || session.pendingQuestion != nil else { return }

        let sid = sessionId.hopetShortId
        if let pp = session.pendingPermission, let reply = pending.removeValue(forKey: pp.requestId) {
            HopetLog.trace("auto-cancel", "sid=\(sid) reqId=\(pp.requestId.hopetShortId) (resolved externally)")
            reply(nil)
        }
        if let pa = session.pendingAskUser, let reply = pending.removeValue(forKey: pa.requestId) {
            HopetLog.trace("auto-cancel", "sid=\(sid) reqId=\(pa.requestId.hopetShortId) (resolved externally)")
            reply(nil)
        }
        registry.patch(sessionId) { s in
            s.pendingPermission = nil
            s.pendingAskUser = nil
            s.pendingQuestion = nil
        }
    }

    // MARK: - Helpers

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    private func encodeResponse(_ resp: PermissionResponse) -> Data {
        (try? Self.encoder.encode(resp)) ?? Data()
    }

    /// Merges the user's answers into the original tool_input: `{ ...original tool_input, answers: {...} }`.
    private func mergeAnswers(into originalJSON: Data, answers: [String: String]) -> [String: Any] {
        var dict = (try? JSONSerialization.jsonObject(with: originalJSON) as? [String: Any]) ?? [:]
        dict["answers"] = answers
        return dict
    }

    /// Parses the tool_input.questions array, aligned with clawd-on-desk's elicitation schema.
    /// Accepts shapes like `[{question, options:[{label, description}|String], multiSelect}]`.
    /// A missing description falls back to nil, staying compatible with older label-only deliveries.
    private func parseQuestions(_ raw: Any?) -> [AskUserQuestionItem] {
        guard let arr = raw as? [Any] else { return [] }
        return arr.compactMap { item in
            guard let dict = item as? [String: Any],
                  let q = dict["question"] as? String, !q.isEmpty else { return nil }
            let options: [AskUserQuestionOption]? = {
                guard let opts = dict["options"] as? [Any] else { return nil }
                let parsed: [AskUserQuestionOption] = opts.compactMap { o in
                    if let s = o as? String { return AskUserQuestionOption(label: s) }
                    if let d = o as? [String: Any] {
                        guard let label = (d["label"] as? String) ?? (d["value"] as? String) else { return nil }
                        let desc = (d["description"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                        return AskUserQuestionOption(label: label, description: desc)
                    }
                    return nil
                }
                return parsed.isEmpty ? nil : parsed
            }()
            let multi = dict["multiSelect"] as? Bool
            return AskUserQuestionItem(question: q, options: options, multiSelect: multi)
        }
    }
}
