import Foundation

/// View model for one session in the session bubble list. Bound 1:1 to a sessionId.
public struct SessionBubble: Identifiable, Sendable {
    public let id: String
    public let tool: AITool
    public var displayTitle: String
    /// Whether there's a real title written by the user/AI. When `false`, displayTitle is a placeholder derived from cwd,
    /// and the view should avoid rendering a separate "title", or it would duplicate the directory row.
    public var hasTitle: Bool
    public var displayCwd: String
    public var state: PetState
    /// Opening of the latest Claude reply extracted by the Stop hook (already ≤120 chars). Rendered as the default card's second line; not rendered when nil.
    public var lastAssistantMessage: String?
    public var pendingQuestion: String?
    public var pendingAskUser: PendingAskUser?
    public var pendingPermission: PendingPermission?

    public init(
        id: String,
        tool: AITool,
        displayTitle: String,
        hasTitle: Bool = false,
        displayCwd: String,
        state: PetState = .idle,
        lastAssistantMessage: String? = nil,
        pendingQuestion: String? = nil,
        pendingAskUser: PendingAskUser? = nil,
        pendingPermission: PendingPermission? = nil
    ) {
        self.id = id
        self.tool = tool
        self.displayTitle = displayTitle
        self.hasTitle = hasTitle
        self.displayCwd = displayCwd
        self.state = state
        self.lastAssistantMessage = lastAssistantMessage
        self.pendingQuestion = pendingQuestion
        self.pendingAskUser = pendingAskUser
        self.pendingPermission = pendingPermission
    }
}
