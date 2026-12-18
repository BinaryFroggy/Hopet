import Foundation

/// Enum of integrated AI tools. Used only as the Session source label and the hook routing allowlist -
/// the pet is global; sessions from all tools share the same PetInstance.
public enum AITool: String, Codable, CaseIterable, Hashable, Sendable {
    case claudeCode = "claude-code"
    case codex      = "codex"
    case custom

    /// AI tools Hopet currently recognizes. Drives hook installation, listener toggles, the event routing allowlist, etc.
    /// `.custom` is not yet supported; a third-party integration API is planned for v0.3.
    public static let recognized: [AITool] = [.claudeCode, .codex]

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude"
        case .codex:      return "Codex"
        case .custom:     return "Custom"
        }
    }

    /// Executable name used to launch this AI CLI (looked up on PATH). Custom is not yet supported.
    public var cliBinary: String? {
        switch self {
        case .claudeCode: return "claude"
        case .codex:      return "codex"
        case .custom:     return nil
        }
    }
}
