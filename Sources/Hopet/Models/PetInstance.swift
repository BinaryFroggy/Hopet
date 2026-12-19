import Foundation

/// The single global pet render instance. Its state is aggregated from all active sessions, no longer grouped by AI tool.
public struct PetInstance: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var themeId: String
    public var visible: Bool
    public var aggregatedState: PetState
    public var drivenBySessionId: String?

    public init(
        id: UUID = UUID(),
        themeId: String = "hopi.default",
        visible: Bool = true,
        aggregatedState: PetState = .idle,
        drivenBySessionId: String? = nil
    ) {
        self.id = id
        self.themeId = themeId
        self.visible = visible
        self.aggregatedState = aggregatedState
        self.drivenBySessionId = drivenBySessionId
    }
}
