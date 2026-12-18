import XCTest
@testable import Hopet

/// Characterization tests: hook events go in through `EventRouter.handle(_:)`,
/// session state and the aggregated pet come out. See DevDocs/hooks-and-priority.md.
@MainActor
final class SessionBehaviourTests: XCTestCase {
    private var registry: SessionRegistry!
    private var prompter: PermissionPrompter!
    /// Held only to keep its subscription to `registry.mutations` alive.
    private var aggregator: PetAggregator!
    private var router: EventRouter!
    private var clock: Date!

    override func setUp() async throws {
        resetSessionGraph()
        clock = Date()
    }

    override func tearDown() async throws {
        router = nil
        aggregator = nil
        prompter = nil
        registry = nil
    }

    // MARK: - Helpers

    private func resetSessionGraph() {
        registry = SessionRegistry()
        prompter = PermissionPrompter(registry: registry)
        aggregator = PetAggregator(registry: registry)
        router = EventRouter(registry: registry, permissionPrompter: prompter)
    }

    private func send(
        _ kind: EventKind,
        _ sessionId: String = "s1",
        at timestamp: Date? = nil,
        payload: [String: AnyCodable]? = nil,
        isSubagent: Bool? = nil
    ) {
        clock = clock.addingTimeInterval(1)
        router.handle(StateEvent(
            sessionId: sessionId,
            tool: .claudeCode,
            event: kind,
            timestamp: timestamp ?? clock,
            cwd: "/tmp/\(sessionId)",
            payload: payload,
            isSubagent: isSubagent
        ))
    }

    private func state(_ sessionId: String = "s1") -> PetState? {
        registry.session(sessionId)?.currentState
    }

    /// PetAggregator recomputes on `RunLoop.main`; let it catch up before reading the pet.
    private func pet() -> PetInstance {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        return registry.pet
    }

    /// Every state a session can reach through hook events today, and the events that reach it.
    private static let eventsToReach: [PetState: [EventKind]] = [
        .idle: [.sessionStart],
        .responding: [.sessionStart, .userPrompt],
        .thinking: [.sessionStart, .userPrompt, .thinkingStart],
        .toolUse: [.sessionStart, .userPrompt, .preToolUse],
        .permissionPrompt: [.sessionStart, .userPrompt, .permissionAsk],
        .askUser: [.sessionStart, .userPrompt, .askUser],
        .completed: [.sessionStart, .userPrompt, .stop],
    ]

    /// Asserts that `event` moves each of `movers` to `target` and leaves every other reachable state unchanged.
    private func assertTransitions(
        on event: EventKind,
        from movers: Set<PetState>,
        to target: PetState,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for (start, events) in Self.eventsToReach {
            resetSessionGraph()
            events.forEach { send($0) }
            XCTAssertEqual(state(), start, "could not reach \(start)", file: file, line: line)
            send(event)
            let expected = movers.contains(start) ? target : start
            XCTAssertEqual(state(), expected, "\(start) + \(event)", file: file, line: line)
        }
    }

    // MARK: - Transitions

    func testSessionStartCreatesIdleSession() {
        send(.sessionStart)
        XCTAssertEqual(state(), .idle)
    }

    func testSessionStartResetsAnExistingSessionToIdle() {
        send(.sessionStart)
        send(.userPrompt)
        send(.sessionStart)
        XCTAssertEqual(state(), .idle)
    }

    func testUserPromptEntersRespondingFromAnyState() {
        assertTransitions(on: .userPrompt, from: Set(Self.eventsToReach.keys), to: .responding)
    }

    func testThinkingStartOnlyEscalatesResponding() {
        assertTransitions(on: .thinkingStart, from: [.responding], to: .thinking)
    }

    func testPreToolUseEntersToolUseFromRespondingThinkingAndIdle() {
        assertTransitions(on: .preToolUse, from: [.responding, .thinking, .idle], to: .toolUse)
    }

    func testPostToolUseReturnsToRespondingFromToolUseAndPermission() {
        assertTransitions(on: .postToolUse, from: [.toolUse, .permissionPrompt], to: .responding)
    }

    func testPermissionAskEntersPermissionPromptFromActiveStatesAndIdle() {
        assertTransitions(on: .permissionAsk, from: [.responding, .thinking, .toolUse, .idle], to: .permissionPrompt)
    }

    func testAskUserEntersAskUserFromActiveStatesAndIdle() {
        assertTransitions(on: .askUser, from: [.responding, .thinking, .toolUse, .idle], to: .askUser)
    }

    func testAskUserResolvedOnlyLeavesAskUser() {
        assertTransitions(on: .askUserResolved, from: [.askUser], to: .responding)
    }

    func testStopCompletesEveryActiveState() {
        assertTransitions(on: .stop, from: [.responding, .thinking, .toolUse, .permissionPrompt, .askUser], to: .completed)
    }

    func testToolFailureNeverChangesState() {
        assertTransitions(on: .error, from: [], to: .errorInterrupted)
    }

    func testSessionEndRemovesSession() {
        send(.sessionStart)
        send(.userPrompt)
        send(.sessionEnd)
        XCTAssertNil(registry.session("s1"))
    }

    func testAskUserStoresQuestionAndToolFailureClearsIt() {
        send(.sessionStart)
        send(.askUser, payload: ["tool_input": AnyCodable(["question": "Which one?"])])
        XCTAssertEqual(registry.session("s1")?.pendingQuestion, "Which one?")

        send(.error)
        XCTAssertNil(registry.session("s1")?.pendingQuestion)
    }

    // MARK: - Orphan events

    func testEndOfFlowEventsForUnknownSessionAreDropped() {
        for kind in [EventKind.stop, .error, .postToolUse, .askUserResolved, .sessionEnd] {
            send(kind, "ghost")
            XCTAssertNil(registry.session("ghost"), "\(kind) created a session")
        }
        XCTAssertTrue(registry.activeSessions.isEmpty)
        XCTAssertEqual(pet().aggregatedState, .idle)
        XCTAssertNil(pet().drivenBySessionId)
    }

    func testStartOfFlowEventsColdCreateUnknownSession() {
        let cases: [(EventKind, PetState)] = [
            (.userPrompt, .responding),
            (.preToolUse, .toolUse),
            (.permissionAsk, .permissionPrompt),
            (.askUser, .askUser),
            (.thinkingStart, .idle),
        ]
        for (kind, expected) in cases {
            let sid = "cold-\(kind.rawValue)"
            send(kind, sid)
            XCTAssertEqual(state(sid), expected, "\(kind)")
        }
    }

    func testAnonymousAndSubagentEventsAreDropped() {
        send(.userPrompt, "anon-1234")
        XCTAssertNil(registry.session("anon-1234"))

        send(.userPrompt, "sub", isSubagent: true)
        XCTAssertNil(registry.session("sub"))
    }

    // MARK: - Leader choice

    func testNoSessionsLeavesPetIdleWithoutLeader() {
        XCTAssertEqual(pet().aggregatedState, .idle)
        XCTAssertNil(pet().drivenBySessionId)
    }

    func testLeaderFollowsStatePriority() {
        send(.sessionStart, "a")
        send(.userPrompt, "a")
        send(.sessionStart, "b")
        send(.userPrompt, "b")
        send(.preToolUse, "b")
        XCTAssertEqual(pet().aggregatedState, .toolUse)
        XCTAssertEqual(pet().drivenBySessionId, "b")

        send(.permissionAsk, "a")
        XCTAssertEqual(pet().aggregatedState, .permissionPrompt)
        XCTAssertEqual(pet().drivenBySessionId, "a")

        send(.askUser, "b")
        XCTAssertEqual(pet().aggregatedState, .askUser)
        XCTAssertEqual(pet().drivenBySessionId, "b")
    }

    func testPriorityOrderIsFixed() {
        XCTAssertEqual(
            PetState.allCases.sorted { $0.priority < $1.priority },
            [.askUser, .permissionPrompt, .errorInterrupted, .toolUse, .thinking, .responding, .completed, .idle]
        )
    }

    func testEqualPriorityTieBreaksOnMostRecentStateChange() {
        send(.sessionStart, "a")
        send(.sessionStart, "b")
        send(.userPrompt, "b")
        send(.userPrompt, "a")
        XCTAssertEqual(pet().drivenBySessionId, "a")

        send(.stop, "b")
        send(.userPrompt, "b")
        XCTAssertEqual(pet().drivenBySessionId, "b")
    }

    func testEqualPriorityAndTimeTieBreaksOnSessionId() {
        let at = clock.addingTimeInterval(1)
        for sid in ["b", "a", "c"] {
            send(.userPrompt, sid, at: at)
        }
        XCTAssertEqual(pet().aggregatedState, .responding)
        XCTAssertEqual(pet().drivenBySessionId, "a")
    }

    func testLeaderHandsOverWhenSessionEnds() {
        send(.sessionStart, "a")
        send(.userPrompt, "a")
        send(.sessionStart, "b")
        send(.userPrompt, "b")
        send(.preToolUse, "b")
        XCTAssertEqual(pet().drivenBySessionId, "b")

        send(.sessionEnd, "b")
        XCTAssertEqual(pet().aggregatedState, .responding)
        XCTAssertEqual(pet().drivenBySessionId, "a")

        send(.sessionEnd, "a")
        XCTAssertEqual(pet().aggregatedState, .idle)
        XCTAssertNil(pet().drivenBySessionId)
    }
}
