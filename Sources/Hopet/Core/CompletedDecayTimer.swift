import Foundation

/// Demotes completed → idle after 2s, and prunes stale sessions (default: 10 minutes without events).
@MainActor
public final class CompletedDecayTimer {
    private unowned let registry: SessionRegistry
    private var timer: Timer?

    public init(registry: SessionRegistry) {
        self.registry = registry
    }

    public func start() {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Staleness threshold: a session with no events for longer than this is considered a zombie.
    /// Some hosts (e.g. the VS Code Claude extension) never send SessionEnd, so sessions pile up; keep this threshold tight.
    private let staleThreshold: TimeInterval = 600  // 10 min

    private func tick() {
        let now = Date()
        for (id, session) in registry.sessions {
            // completed → idle after 2s
            if session.currentState == .completed,
               now.timeIntervalSince(session.stateSince) >= 2 {
                registry.transition(sessionId: id, to: .idle, at: now)
            }

            // No events for a long time → remove (based on lastActivityAt, no longer stateSince).
            if now.timeIntervalSince(session.lastActivityAt) >= staleThreshold {
                registry.remove(id)
            }
        }
    }
}
