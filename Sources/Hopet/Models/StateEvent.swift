import Foundation

/// IPC protocol event types, mapping 1:1 to hooks-and-priority.md §1.1.
public enum EventKind: String, Codable, Sendable {
    case sessionStart    = "session_start"
    case sessionEnd      = "session_end"
    case userPrompt      = "user_prompt"
    case preToolUse      = "pre_tool_use"
    case postToolUse     = "post_tool_use"
    case thinkingStart   = "thinking_start"
    case permissionAsk   = "permission_ask"
    case askUser         = "ask_user"
    case askUserResolved = "ask_user_resolved"
    case stop            = "stop"
    case error           = "error"
}

/// One-way payload from hopet-emit → hopetd.sock. schema = 1.
/// `requestId` only appears on events that need the server to write back a decision (v0.1: permission_ask).
public struct StateEvent: Codable, Sendable {
    public let schema: Int
    public let sessionId: String
    public let tool: AITool
    public let event: EventKind
    public let timestamp: Date
    public let cwd: String?
    public let terminalApp: String?
    public let terminalTty: String?
    public let terminalSessionId: String?
    public let payload: [String: AnyCodable]?
    public let requestId: String?
    /// Detected on the hopet-emit side from signals in the hook payload such as agent_id / subagent_id / parent_session_id.
    /// Hopet skips the registry on receipt; no bubble is created or shown.
    public let isSubagent: Bool?

    public init(
        sessionId: String,
        tool: AITool,
        event: EventKind,
        timestamp: Date = Date(),
        cwd: String? = nil,
        terminalApp: String? = nil,
        terminalTty: String? = nil,
        terminalSessionId: String? = nil,
        payload: [String: AnyCodable]? = nil,
        requestId: String? = nil,
        isSubagent: Bool? = nil
    ) {
        self.schema = 1
        self.sessionId = sessionId
        self.tool = tool
        self.event = event
        self.timestamp = timestamp
        self.cwd = cwd
        self.terminalApp = terminalApp
        self.terminalTty = terminalTty
        self.terminalSessionId = terminalSessionId
        self.payload = payload
        self.requestId = requestId
        self.isSubagent = isSubagent
    }
}

/// Reverse response from Hopet → hopet-emit (shared by permission_ask / AskUserQuestion synchronous write-back).
///
/// - Regular permission: `decision = "allow" | "deny" | "ask"`, no `updatedInput`.
/// - AskUserQuestion: `decision = "allow"` + `updatedInput` (with `answers`);
///   hopet-emit places it into Claude's expected `hookSpecificOutput.decision.updatedInput`.
public struct PermissionResponse: Codable, Sendable {
    public let schema: Int
    public let requestId: String
    /// "allow" | "deny" | "ask". "ask" means let Claude use its own terminal UI.
    public let decision: String
    public let reason: String?
    public let updatedInput: AnyCodable?

    public init(requestId: String, decision: String, reason: String? = nil, updatedInput: AnyCodable? = nil) {
        self.schema = 1
        self.requestId = requestId
        self.decision = decision
        self.reason = reason
        self.updatedInput = updatedInput
    }

    private enum CodingKeys: String, CodingKey {
        case schema, requestId, decision, reason, updatedInput
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schema, forKey: .schema)
        try c.encode(requestId, forKey: .requestId)
        try c.encode(decision, forKey: .decision)
        if let reason { try c.encode(reason, forKey: .reason) }
        if let updatedInput { try c.encode(updatedInput, forKey: .updatedInput) }
    }
}

extension StateEvent {
    /// Reads a payload value by field name: tries the flat key first, then the dotted nested path (compatible with hopet-emit's allowlist output).
    public func anyValue(forKey key: String) -> Any? {
        guard let raw = payload?.mapValues({ $0.value }) else { return nil }
        if let v = raw[key] { return v }
        return AnyCodable.value(at: key, in: raw)
    }

    public func stringValue(forKey key: String) -> String? {
        anyValue(forKey: key) as? String
    }

    /// Returns a copy with only the `event` field replaced, used for event normalization at the router entry.
    public func normalized(event newEvent: EventKind) -> StateEvent {
        StateEvent(
            sessionId: sessionId,
            tool: tool,
            event: newEvent,
            timestamp: timestamp,
            cwd: cwd,
            terminalApp: terminalApp,
            terminalTty: terminalTty,
            terminalSessionId: terminalSessionId,
            payload: payload,
            requestId: requestId,
            isSubagent: isSubagent
        )
    }

    /// Copy with sessionId replaced and the isSubagent flag cleared.
    /// Used to route sync hooks triggered by a subagent (permission_ask / askUser) to the main session of its transcript
    /// to attach a bubble - from the user's perspective, a subagent's tool call is still "the main session waiting for your answer".
    public func reroute(toSessionId newId: String) -> StateEvent {
        StateEvent(
            sessionId: newId,
            tool: tool,
            event: event,
            timestamp: timestamp,
            cwd: cwd,
            terminalApp: terminalApp,
            terminalTty: terminalTty,
            terminalSessionId: terminalSessionId,
            payload: payload,
            requestId: requestId,
            isSubagent: false
        )
    }
}
