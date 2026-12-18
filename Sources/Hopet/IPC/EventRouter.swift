import Foundation

/// Glue that applies decoded StateEvents to the SessionRegistry.
/// All methods are @MainActor so the registry is only mutated on the main queue.
@MainActor
public final class EventRouter {
    private unowned let registry: SessionRegistry
    private let permissionPrompter: PermissionPrompter
    /// Listener soft-switch closure. When it returns false, EventRouter silently drops events from that tool;
    /// hook files stay installed - turning the toggle off in the Hooks tab mutes, turning it on restores.
    /// Injected by SceneRouter; reads ConfigStore.current.listeners.
    private let isToolListening: (AITool) -> Bool

    // Subagent detection (v0.x, since Claude Code doesn't yet stably expose agent_id/parent_session_id):
    // merge by transcript_path into "one bubble per chat panel" -
    //   - the first session_id seen for a transcript_path is treated as that panel's main agent;
    //   - other session_ids with the same transcript_path are subagents, and their events are dropped.
    // transcript_path isn't on every event, so cache session_id → transcript_path for lookups on later events.
    private var transcriptToPrimary: [String: String] = [:]
    private var sessionToTranscript: [String: String] = [:]

    public init(
        registry: SessionRegistry,
        permissionPrompter: PermissionPrompter,
        isToolListening: @escaping (AITool) -> Bool = { _ in true }
    ) {
        self.registry = registry
        self.permissionPrompter = permissionPrompter
        self.isToolListening = isToolListening
    }

    private func transcriptPath(of event: StateEvent) -> String? {
        event.stringValue(forKey: "transcript_path")
    }

    private func isSubagentEvent(_ event: StateEvent) -> Bool {
        // hopet-emit generates anon-XXXX as a fallback when the hook payload lacks session_id;
        // such events can't be tracked across events, so treat them as subagent / noise and drop them rather than creating a new bubble each time.
        if event.sessionId.hasPrefix("anon-") { return true }
        // Explicit signals take precedence (if Claude Code exposes agent_id or similar in the future, hopet-emit turns it into isSubagent=true).
        if event.isSubagent == true { return true }
        // Fallback detection via transcript_path.
        let tp = transcriptPath(of: event) ?? sessionToTranscript[event.sessionId]
        guard let tp, !tp.isEmpty else { return false }
        sessionToTranscript[event.sessionId] = tp
        if let primary = transcriptToPrimary[tp] {
            return primary != event.sessionId
        } else {
            transcriptToPrimary[tp] = event.sessionId
            return false
        }
    }

    private func cleanupMaps(removedSessionId: String) {
        guard let tp = sessionToTranscript.removeValue(forKey: removedSessionId) else { return }
        // When the main agent ends, clear all cached entries (including subagents) for the same transcript to avoid long-term buildup.
        if transcriptToPrimary[tp] == removedSessionId {
            transcriptToPrimary.removeValue(forKey: tp)
            sessionToTranscript = sessionToTranscript.filter { $0.value != tp }
        }
    }

    /// Called after an external party (SceneRouter's listener mute sweep) removes a session, to clear its associated
    /// transcript cache. After the listener toggle is turned back on, stale transcriptToPrimary entries would
    /// reroute later subagent sync requests to a dead sid, so they must be cleared along with the session.
    public func purgeTranscriptMaps(for sessionId: String) {
        cleanupMaps(removedSessionId: sessionId)
    }

    /// Feeds a StateEvent directly.
    public func handle(_ event: StateEvent) {
        let sid = event.sessionId.hopetShortId
        let evt = event.event.rawValue
        // Listener soft switch: drop events when the user has turned off this tool's toggle in the Hooks tab.
        // Hooks remain registered in ~/.claude/settings.json / ~/.codex/hooks.json; this only mutes.
        if !isToolListening(event.tool) {
            HopetLog.trace("skip", "reason=listener-off sid=\(sid) evt=\(evt) tool=\(event.tool.rawValue)")
            return
        }
        // Subagents (child contexts spawned by the Task tool) don't enter the registry and show no bubble.
        // One user session has exactly one bubble; subagent activity is reflected through the parent session's state.
        if isSubagentEvent(event) {
            HopetLog.trace("skip", "reason=subagent sid=\(sid) evt=\(evt) tool=\(event.tool.rawValue)")
            return
        }
        HopetLog.trace("event", "tool=\(event.tool.rawValue) evt=\(evt) sid=\(sid)")
        switch event.event {
        case .sessionStart:
            handleSessionStart(event)
        case .sessionEnd:
            // Session ended normally but still has pendingPermission / pendingAskUser:
            // the user closed Claude directly in the terminal, so PostToolUse / askUserResolved never arrive;
            // without an explicit cancel the pending reply closure stays in the table forever, effectively leaking the socket fd.
            permissionPrompter.cancelPending(sessionId: event.sessionId)
            registry.remove(event.sessionId)
            cleanupMaps(removedSessionId: event.sessionId)
        default:
            handleStateEvent(event)
        }
        // Any event (except sessionEnd, which already removed it) refreshes the activity timestamp.
        if event.event != .sessionEnd {
            registry.patch(event.sessionId) { s in
                s.lastActivityAt = event.timestamp
            }
        }
    }

    /// Feeds raw JSON Data (from the socket) + the connection channel that can write a decision back.
    /// permission_ask events carrying a requestId hold the channel until the user decides in the bubble;
    /// on peer EOF the channel fires the disconnect callback registered by PermissionPrompter to clean up the UI.
    /// AskUserQuestion (tool_name == "AskUserQuestion") also comes in via the PermissionRequest hook
    /// and takes the structured elicitation path: the reply carries updatedInput.answers.
    ///
    /// Subagent handling: fire-and-forget events (pre/post tool use, etc.) are dropped to avoid a bubble explosion;
    /// but permission_ask / askUser, sync events the user must answer, are **rerouted** to the main
    /// session of their transcript to attach a bubble - otherwise Hopet stays silent while Claude shows its own fallback UI, a disjointed experience.
    public func handleRaw(_ data: Data, channel: SocketServer.ClientChannel) {
        do {
            let raw = try Self.decoder.decode(StateEvent.self, from: data)
            // Listener soft switch: when toggled off, release the connection immediately so hopet-emit gets EOF and outputs `{}`;
            // Claude/Codex then use their built-in UI (permission/askUser aren't lost) and the bubble stays completely silent.
            if !isToolListening(raw.tool) {
                HopetLog.trace("skip-raw",
                    "reason=listener-off tool=\(raw.tool.rawValue) evt=\(raw.event.rawValue) sid=\(raw.sessionId.hopetShortId)")
                channel.reply(nil)
                return
            }
            // In the hook protocol, AskUserQuestion is permission_ask + tool_name="AskUserQuestion".
            // Normalize it to .askUser at the router entry; downstream (state machine, enqueue branch) only looks at EventKind.
            let isAskUser = raw.event == .permissionAsk && isAskUserQuestion(raw)
            let normalized = isAskUser ? raw.normalized(event: .askUser) : raw

            // Run once for its side effects: fills the transcriptToPrimary table and computes the subagent flag.
            let subagent = isSubagentEvent(normalized)
            // Sync events need a requestId to be enqueued; without one they degrade to fire-and-forget.
            let isSyncRequest = (normalized.event == .permissionAsk || normalized.event == .askUser)
                && normalized.requestId != nil

            // Subagent fire-and-forget: keep the original "drop + close connection". handle() writes a trace line.
            if subagent && !isSyncRequest {
                handle(normalized)
                channel.reply(nil)
                return
            }

            // Subagent sync request: reroute to the main session (the first main agent on the same transcript_path).
            // If no main session is found (e.g. the main agent hasn't sent SessionStart yet), fall back to the subagent's own sid,
            // degrading to v0 behavior when the main sid is missing; either way the user always sees a bubble.
            let routed: StateEvent
            if subagent, let primary = primarySessionId(forTranscriptOf: normalized),
               primary != normalized.sessionId {
                HopetLog.trace("reroute",
                    "sub→primary subSid=\(normalized.sessionId.hopetShortId) primary=\(primary.hopetShortId) evt=\(normalized.event.rawValue)")
                routed = normalized.reroute(toSessionId: primary)
            } else {
                routed = normalized
            }

            handle(routed)
            if routed.requestId != nil {
                let sidShort = routed.sessionId.hopetShortId
                let reqShort = routed.requestId!.hopetShortId
                switch routed.event {
                case .askUser:
                    HopetLog.trace("askuser", "enqueue sid=\(sidShort) reqId=\(reqShort)")
                    permissionPrompter.enqueueAskUser(routed, channel: channel)
                case .permissionAsk:
                    HopetLog.trace("perm", "enqueue sid=\(sidShort) reqId=\(reqShort)")
                    permissionPrompter.enqueue(routed, channel: channel)
                default:
                    channel.reply(nil)
                }
            } else {
                channel.reply(nil)
            }
        } catch {
            HopetLog.trace("error", "decode StateEvent failed: \(error)")
            channel.reply(nil)
        }
    }

    /// Returns the main session id registered for the event's transcript_path.
    /// `isSubagentEvent` has already filled the transcriptToPrimary table; this is just a lookup.
    private func primarySessionId(forTranscriptOf event: StateEvent) -> String? {
        let tp = transcriptPath(of: event) ?? sessionToTranscript[event.sessionId]
        guard let tp else { return nil }
        return transcriptToPrimary[tp]
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private func isAskUserQuestion(_ event: StateEvent) -> Bool {
        event.stringValue(forKey: "tool_name") == "AskUserQuestion"
    }

    // MARK: -

    private func handleSessionStart(_ event: StateEvent) {
        let session = Session(
            id: event.sessionId,
            tool: event.tool,
            cwd: event.cwd ?? FileManager.default.currentDirectoryPath,
            terminalApp: event.terminalApp,
            terminalTty: event.terminalTty,
            terminalSessionId: event.terminalSessionId,
            startedAt: event.timestamp,
            currentState: .idle,
            stateSince: event.timestamp
        )
        registry.upsert(session)
        pruneStaleSiblings(of: session)
    }

    /// If an old session already exists for the same (tool, cwd), treat it as a dead bubble whose session_end never arrived and clear it
    /// on the new session_start. Common reasons SessionEnd goes missing: the host was force-quit, Hopet start/stop was out of sync, or an IDE extension host reload
    /// gave the claude-code child process a new PID + new sid. Without clearing, the user would see "multiple bubbles for one session".
    ///
    /// But IDEs (Cursor) also support parallel chat panels in one project, and real terminals support concurrent tabs - we can't
    /// clear everything just because cwd / host match. The only criterion is "still alive": whether lastActivityAt is older than stalenessThreshold.
    /// State can't be the criterion - `idle` isn't terminal; it's the resting state of a live session between turns (responding →
    /// completed → idle), and a sibling panel that just answered drops to idle within seconds. Judging by terminal state would kill legitimate siblings.
    private static let stalenessThreshold: TimeInterval = 90
    private func pruneStaleSiblings(of new: Session) {
        let now = Date()
        let victims = registry.activeSessions(of: new.tool).filter { other in
            guard other.id != new.id, other.cwd == new.cwd else { return false }
            return now.timeIntervalSince(other.lastActivityAt) > Self.stalenessThreshold
        }
        for v in victims {
            let host = v.terminalTty.map { "tty=\($0)" } ?? "ide-embedded"
            let idle = Int(now.timeIntervalSince(v.lastActivityAt))
            HopetLog.trace("autoprune", "remove stale peer sid=\(v.id.hopetShortId) cwd=\(new.cwd) state=\(v.currentState.rawValue) idle=\(idle)s host=\(host) (replaced by sid=\(new.id.hopetShortId))")
            permissionPrompter.cancelPending(sessionId: v.id)
            registry.remove(v.id)
            cleanupMaps(removedSessionId: v.id)
        }
    }

    private func handleStateEvent(_ event: StateEvent) {
        // If the session doesn't exist (started externally + SessionStart skipped), create it on demand.
        // Only "start of flow" events (user_prompt / pre_tool_use / permission_ask / ask_user / thinking_start)
        // may cold-create a session; others (stop / error / post_tool_use / ask_user_resolved / session_end)
        // without a preceding pair are most likely late frames / manual emits / pollution - creating a session from nothing and immediately
        // going .completed/.idle would just show the user a baffling "zombie bubble". Such events are silently dropped when the session doesn't exist.
        if registry.session(event.sessionId) == nil {
            switch event.event {
            case .sessionStart, .userPrompt, .preToolUse, .permissionAsk, .askUser, .thinkingStart:
                break
            default:
                HopetLog.trace("skip",
                    "orphan evt=\(event.event.rawValue) sid=\(event.sessionId.hopetShortId) (no session)")
                return
            }
            let session = Session(
                id: event.sessionId,
                tool: event.tool,
                cwd: event.cwd ?? FileManager.default.currentDirectoryPath,
                terminalApp: event.terminalApp,
                startedAt: event.timestamp,
                currentState: .idle,
                stateSince: event.timestamp
            )
            registry.upsert(session)
        }

        // Update session fields with details carried by the event.
        registry.patch(event.sessionId) { s in
            if let cwd = event.cwd { s.cwd = cwd }
            // Terminal info: use the latest event that has a value (also fills in after an old session is restored).
            if let app = event.terminalApp { s.terminalApp = app }
            if let tty = event.terminalTty { s.terminalTty = tty }
            if let tsid = event.terminalSessionId { s.terminalSessionId = tsid }

            switch event.event {
            case .userPrompt:
                if let snippet = event.stringValue(forKey: "prompt") {
                    s.lastPromptSnippet = String(snippet.prefix(256))
                    // Refresh the title on every prompt: the session title follows the current context instead of freezing on the first prompt.
                    // Otherwise, after several prompts, the bubble header would still show the start of the first one.
                    // In IDE mode, Claude Code prepends context blocks such as <ide_opened_file>/<ide_selection>/
                    // <system-reminder> to the prompt; a plain prefix(32) would
                    // grab tag content like "<ide_opened_file>The user opened" as the title.
                    // Strip all leading paired tag blocks before extracting the title, so it lands on what the user actually wrote.
                    let titleSource = Self.stripLeadingContextTags(snippet)
                    let basis = titleSource.isEmpty ? snippet : titleSource
                    s.title = String(basis.prefix(32))
                }
                // New turn: clear the previous turn's assistant ending so the "thinking" context
                // doesn't still show an irrelevant reply from minutes ago.
                s.lastAssistantMessage = nil
            case .askUser:
                let q = event.stringValue(forKey: "tool_input.question")
                       ?? event.stringValue(forKey: "message")
                       ?? "Claude is waiting for your answer"
                s.pendingQuestion = q
            case .stop:
                // hopet-emit has already extracted the last assistant text from the transcript and truncated it to 120 characters;
                // store it on the session for the default bubble's second line. An empty string counts as missing and becomes nil.
                if let msg = event.stringValue(forKey: "assistant_message") {
                    let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
                    s.lastAssistantMessage = trimmed.isEmpty ? nil : trimmed
                    HopetLog.trace("stop", "sid=\(event.sessionId.hopetShortId) msg.len=\(trimmed.count) head=\"\(trimmed.prefix(32))\"")
                } else {
                    HopetLog.trace("stop", "sid=\(event.sessionId.hopetShortId) no assistant_message in payload")
                }
            default:
                break
            }
        }

        // Signals that an external party (terminal UI / Claude itself) has handled the pending decision:
        // - postToolUse: the tool for the last PermissionRequest actually ran (user allowed in the terminal).
        // - error: the tool failed (including the user denying / cancelling in the terminal).
        // - askUserResolved: AskUserQuestion has been answered (on either side).
        // In all three cases clear the pending decision from the bubble so it doesn't linger as a "fake-alive" button.
        switch event.event {
        case .postToolUse, .error, .askUserResolved:
            permissionPrompter.cancelPending(sessionId: event.sessionId)
        default:
            break
        }

        if let next = SessionStateMachine.nextState(
            from: registry.session(event.sessionId)?.currentState ?? .idle,
            event: event.event
        ) {
            registry.transition(sessionId: event.sessionId, to: next, at: event.timestamp)
        }
    }

    /// Matches leading paired context blocks in the prompt (`<ide_selection>` / `<system-reminder>`, etc.).
    /// This is a manual copy of the same-named helper in `Sources/hopet-emit/main.swift` - AGENTS.md §2.1
    /// forbids hopet-emit from depending on main App symbols, so both copies must be changed together.
    private static let leadingContextTagRegex: NSRegularExpression = {
        let pattern = "\\A\\s*<([A-Za-z][A-Za-z0-9_-]*)(?:\\s[^>]*)?>[\\s\\S]*?</\\1>\\s*"
        return try! NSRegularExpression(pattern: pattern)
    }()

    /// Repeatedly strips leading paired context tag blocks from the prompt and returns what the user actually wrote.
    /// Returns an empty string if it's all tags or nothing remains; the caller decides whether to fall back to the original.
    static func stripLeadingContextTags(_ raw: String) -> String {
        var s = raw
        while true {
            let range = NSRange(s.startIndex..., in: s)
            guard let match = leadingContextTagRegex.firstMatch(in: s, range: range),
                  match.range.location == 0,
                  let r = Range(match.range, in: s)
            else { break }
            s = String(s[r.upperBound...])
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
