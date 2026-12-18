import Foundation
import Combine

/// Priority aggregation of many sessions → one pet (a single global pet across all AI tools).
/// The authoritative algorithm is in hooks-and-priority.md §3.2.
@MainActor
public final class PetAggregator {
    private unowned let registry: SessionRegistry
    private var bag = Set<AnyCancellable>()

    public init(registry: SessionRegistry) {
        self.registry = registry
        registry.mutations
            .receive(on: RunLoop.main)
            .sink { [weak self] mutation in
                guard let self else { return }
                switch mutation {
                case .added, .removed, .stateChanged:
                    self.recompute()
                case .fieldsUpdated:
                    break
                }
            }
            .store(in: &bag)

        recompute()
    }

    public func recompute() {
        let current = registry.pet
        let active = registry.activeSessions
        let newState: PetState
        let newDriver: String?
        if active.isEmpty {
            newState = .idle
            newDriver = nil
        } else {
            let leader = active.sorted { a, b in
                let pa = a.currentState.priority
                let pb = b.currentState.priority
                if pa != pb { return pa < pb }
                if a.stateSince != b.stateSince { return a.stateSince > b.stateSince }
                return a.id < b.id
            }.first!
            newState = leader.currentState
            newDriver = leader.id
        }
        guard current.aggregatedState != newState || current.drivenBySessionId != newDriver else { return }
        registry.updatePet {
            $0.aggregatedState = newState
            $0.drivenBySessionId = newDriver
        }
    }
}
