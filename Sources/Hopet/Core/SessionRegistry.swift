import Foundation
import Combine

/// Registry of all active sessions. Thread-safe (@MainActor, paired with the Combine UI pipeline).
@MainActor
public final class SessionRegistry: ObservableObject {
    @Published public private(set) var sessions: [String: Session] = [:]
    /// The single global pet (since v0.x, all AI tools share one).
    @Published public private(set) var pet: PetInstance

    /// Fine-grained change broadcast for "single session state changed / added / removed".
    public let mutations = PassthroughSubject<Mutation, Never>()

    public enum Mutation: Sendable {
        case added(sessionId: String, tool: AITool)
        case stateChanged(sessionId: String, tool: AITool, from: PetState, to: PetState)
        case removed(sessionId: String, tool: AITool)
        case fieldsUpdated(sessionId: String)
    }

    public init() {
        self.pet = PetInstance(screenPosition: Self.defaultPosition())
    }

    /// Default position of the global pet. If position persistence is added later, it will read from ConfigStore.
    private static func defaultPosition() -> CGPoint {
        CGPoint(x: 1400, y: 200)
    }

    // MARK: - Mutations

    @discardableResult
    public func upsert(_ session: Session) -> Bool {
        let isNew = sessions[session.id] == nil
        sessions[session.id] = session
        if isNew {
            HopetLog.trace("reg+", "added sid=\(session.id.hopetShortId) tool=\(session.tool.rawValue) cwd=\(session.cwdLastComponent)")
            mutations.send(.added(sessionId: session.id, tool: session.tool))
        } else {
            mutations.send(.fieldsUpdated(sessionId: session.id))
        }
        return isNew
    }

    public func remove(_ sessionId: String) {
        guard let s = sessions.removeValue(forKey: sessionId) else { return }
        HopetLog.trace("reg-", "removed sid=\(sessionId.hopetShortId) tool=\(s.tool.rawValue)")
        mutations.send(.removed(sessionId: sessionId, tool: s.tool))
    }

    /// Single point for state transitions. Broadcasts stateChanged.
    public func transition(sessionId: String, to newState: PetState, at timestamp: Date = Date()) {
        guard var s = sessions[sessionId] else { return }
        let old = s.currentState
        guard old != newState else { return }
        s.currentState = newState
        s.stateSince = timestamp
        sessions[sessionId] = s
        HopetLog.trace("state", "sid=\(sessionId.hopetShortId) \(old.rawValue) → \(newState.rawValue)")
        mutations.send(.stateChanged(sessionId: sessionId, tool: s.tool, from: old, to: newState))
    }

    public func patch(_ sessionId: String, _ block: (inout Session) -> Void) {
        guard var s = sessions[sessionId] else { return }
        let original = s
        block(&s)
        guard s != original else { return }
        sessions[sessionId] = s
        mutations.send(.fieldsUpdated(sessionId: sessionId))
    }

    /// Active sessions of the same tool. `EventRouter.pruneStaleSiblings` etc. still judge "dead sessions in the same terminal" per tool.
    public func activeSessions(of tool: AITool) -> [Session] {
        sessions.values.filter { $0.tool == tool }
    }

    /// All active sessions (across tools). Consumed by PetAggregator / PetStageView.
    public var activeSessions: [Session] {
        Array(sessions.values)
    }

    public func session(_ id: String) -> Session? { sessions[id] }

    // MARK: - Pet aggregation hook

    public func updatePet(_ mutate: (inout PetInstance) -> Void) {
        var p = pet
        mutate(&p)
        pet = p
    }
}
