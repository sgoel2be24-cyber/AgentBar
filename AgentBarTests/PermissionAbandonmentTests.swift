import XCTest
@testable import AgentBar

/// Regression cover for the stuck permission card.
///
/// Reported symptom: stopping an agent while it was asking for permission left
/// the card on screen forever. Root cause: the hook handler's wait loop was
/// `while !Task.isCancelled, now() < deadline`, so cancelling it (which is what
/// happens when the blocked hook dies with the agent) exited the loop *early*
/// and then called `expireRequests(at: now())` — a no-op, because the deadline
/// was still in the future. Nothing else ever expired it.
final class PermissionAbandonmentTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func request(
        id: String = "req-1",
        sessionID: String = "session-1",
        status: RequestStatus = .pending,
        createdAt: Date? = nil
    ) -> PermissionRequest {
        let created = createdAt ?? now
        return PermissionRequest(
            id: RequestID(id),
            sessionID: SessionID(sessionID),
            provider: .codex,
            harness: .codexCLI,
            kind: .command,
            title: "Run a command",
            summary: "Requested by the agent",
            interactionMode: .promptCapable,
            createdAt: created,
            decisionDeadline: created.addingTimeInterval(
                PermissionDeadlinePolicy.defaultSeconds
            ),
            status: status
        )
    }

    private func session(
        id: String = "session-1",
        state: AgentState
    ) -> AgentSession {
        AgentSession(
            id: SessionID(id),
            provider: .codex,
            harness: .codexCLI,
            displayName: "Codex",
            state: state,
            updatedAt: now,
            source: SourceProvenance(
                confidence: .exact,
                integration: .codexHooks,
                observedAt: now
            )
        )
    }

    private func reducer(with requests: [PermissionRequest]) -> AgentStateReducer {
        var state = AgentBarState()
        for request in requests {
            state.requests[request.id] = request
        }
        return AgentStateReducer(state: state)
    }

    // MARK: - The bug

    /// The exact failing condition: a pending request, well inside its
    /// deadline, is not expired — which is why the card used to stick.
    func testExpiryDoesNothingBeforeTheDeadline() {
        var subject = reducer(with: [request()])
        XCTAssertTrue(subject.expireRequests(at: now.addingTimeInterval(5)).isEmpty)
        XCTAssertEqual(subject.state.requests[RequestID("req-1")]?.status, .pending)
    }

    /// Abandonment closes it out regardless of how much deadline is left.
    func testAbandonClosesAPendingRequestBeforeItsDeadline() {
        var subject = reducer(with: [request()])
        let abandoned = subject.abandonRequests(
            [RequestID("req-1")],
            at: now.addingTimeInterval(5)
        )

        XCTAssertEqual(abandoned, [RequestID("req-1")])
        let updated = subject.state.requests[RequestID("req-1")]
        XCTAssertEqual(updated?.status, .expired)
        XCTAssertTrue(updated?.status.isTerminal == true)
        XCTAssertFalse(updated?.status.isOutstanding == true)
    }

    /// AgentBar decided nothing, and says so — it must never look like consent.
    func testAbandonRecordsAbstentionRatherThanApproval() {
        var subject = reducer(with: [request()])
        subject.abandonRequests([RequestID("req-1")], at: now)

        let resolution = subject.state.requests[RequestID("req-1")]?.resolution
        XCTAssertEqual(resolution?.decision, .abstain)
        XCTAssertEqual(resolution?.note, AgentStateReducer.abandonedNote)
        XCTAssertNotEqual(resolution?.decision, .allowOnce)
    }

    /// A decision that already landed must not be overwritten by a late
    /// abandonment.
    func testAbandonLeavesAlreadyResolvedRequestsAlone() {
        var subject = reducer(with: [request(status: .denied)])
        XCTAssertTrue(subject.abandonRequests([RequestID("req-1")], at: now).isEmpty)
        XCTAssertEqual(subject.state.requests[RequestID("req-1")]?.status, .denied)
    }

    func testAbandonIgnoresUnknownRequests() {
        var subject = reducer(with: [request()])
        XCTAssertTrue(subject.abandonRequests([RequestID("nope")], at: now).isEmpty)
    }

    func testOutstandingRequestIDsAreScopedToTheirSession() {
        let subject = reducer(with: [
            request(id: "a", sessionID: "session-1"),
            request(id: "b", sessionID: "session-2"),
            request(id: "c", sessionID: "session-1", status: .applied)
        ])
        XCTAssertEqual(
            subject.outstandingRequestIDs(for: SessionID("session-1")),
            [RequestID("a")]
        )
    }

    // MARK: - Wall-clock maintenance policy

    /// A finished session proves the asker is gone.
    func testFinishedSessionsMakeTheirRequestsAbandonable() {
        for state in [AgentState.completed, .failed, .inactive, .disconnected] {
            let ids = PermissionMaintenancePolicy.abandonableRequestIDs(
                requests: [request()],
                sessions: [SessionID("session-1"): session(state: state)]
            )
            XCTAssertEqual(ids, [RequestID("req-1")], "state \(state)")
        }
    }

    func testLiveSessionsKeepTheirRequests() {
        for state in [AgentState.working, .waitingPermission, .waitingInput, .paused] {
            let ids = PermissionMaintenancePolicy.abandonableRequestIDs(
                requests: [request()],
                sessions: [SessionID("session-1"): session(state: state)]
            )
            XCTAssertTrue(ids.isEmpty, "state \(state)")
        }
    }

    /// A request can arrive before the first session snapshot; abandoning it
    /// then would race the agent that is about to appear.
    func testUnknownSessionsAreLeftToTheDeadline() {
        XCTAssertTrue(
            PermissionMaintenancePolicy.abandonableRequestIDs(
                requests: [request()],
                sessions: [:]
            ).isEmpty
        )
    }

    func testAlreadyResolvedRequestsAreNotAbandonedAgain() {
        XCTAssertTrue(
            PermissionMaintenancePolicy.abandonableRequestIDs(
                requests: [request(status: .applied)],
                sessions: [SessionID("session-1"): session(state: .completed)]
            ).isEmpty
        )
    }

    // MARK: - End to end through the coordinator

    @MainActor
    func testMaintenanceClearsTheCardWhenTheSessionFinished() async {
        var state = AgentBarState()
        let pending = request()
        state.requests[pending.id] = pending
        state.sessions[SessionID("session-1")] = session(state: .completed)

        let coordinator = AgentBarStateCoordinator(
            router: AgentEventRouter(state: state)
        )
        await coordinator.refresh()
        XCTAssertEqual(coordinator.permissionStore.outstanding.count, 1)

        await coordinator.performMaintenance(at: now.addingTimeInterval(5))

        XCTAssertTrue(
            coordinator.permissionStore.outstanding.isEmpty,
            "a card for a finished session must not keep demanding attention"
        )
    }

    @MainActor
    func testAbandoningBySessionClearsEveryOutstandingCard() async {
        var state = AgentBarState()
        for id in ["a", "b"] {
            let pending = request(id: id, sessionID: "session-1")
            state.requests[pending.id] = pending
        }
        let coordinator = AgentBarStateCoordinator(
            router: AgentEventRouter(state: state)
        )
        await coordinator.refresh()
        XCTAssertEqual(coordinator.permissionStore.outstanding.count, 2)

        let abandoned = await coordinator.abandonRequests(
            forSession: SessionID("session-1"),
            at: now
        )
        XCTAssertEqual(abandoned.count, 2)
        XCTAssertTrue(coordinator.permissionStore.outstanding.isEmpty)
    }

    /// Maintenance must still honour the ordinary deadline path.
    @MainActor
    func testMaintenanceExpiresPastDeadlineRequestsWithNoSessionAtAll() async {
        var state = AgentBarState()
        let pending = request()
        state.requests[pending.id] = pending

        let coordinator = AgentBarStateCoordinator(
            router: AgentEventRouter(state: state)
        )
        await coordinator.refresh()

        await coordinator.performMaintenance(
            at: now.addingTimeInterval(PermissionDeadlinePolicy.defaultSeconds + 1)
        )
        XCTAssertTrue(coordinator.permissionStore.outstanding.isEmpty)
    }

    @MainActor
    func testMaintenanceIsIdempotentWhenThereIsNothingToDo() async {
        let coordinator = AgentBarStateCoordinator()
        await coordinator.performMaintenance(at: now)
        await coordinator.performMaintenance(at: now)
        XCTAssertTrue(coordinator.permissionStore.outstanding.isEmpty)
    }
}
