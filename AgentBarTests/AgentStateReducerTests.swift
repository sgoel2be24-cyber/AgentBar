import XCTest
@testable import AgentBar

final class AgentStateReducerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_775_000_000)

    // MARK: - Idempotency and freshness

    func testDuplicateEventIDIsIgnored() {
        var reducer = AgentStateReducer()
        let event = sessionObservedEvent(id: "e1", sessionID: "s1", state: .working, at: now)

        XCTAssertEqual(reducer.apply(event), .applied)
        XCTAssertEqual(reducer.apply(event), .ignoredDuplicate)
        XCTAssertEqual(reducer.state.sessions.count, 1)
    }

    func testStaleSessionSnapshotDoesNotOverwriteNewerState() {
        var reducer = AgentStateReducer()
        reducer.apply(sessionObservedEvent(id: "e1", sessionID: "s1", state: .working, at: now))

        let stale = sessionObservedEvent(
            id: "e2",
            sessionID: "s1",
            state: .failed,
            at: now.addingTimeInterval(-60)
        )

        XCTAssertEqual(reducer.apply(stale), .ignoredStale)
        XCTAssertEqual(reducer.state.sessions[SessionID("s1")]?.state, .working)
    }

    func testNewerStaleConfidenceSnapshotDoesNotEraseExactLiveState() {
        var reducer = AgentStateReducer()
        var exact = makeSession(id: "s1", state: .working, at: now)
        exact.model = model("gpt-5.6-sol", variant: "high", at: now)
        reducer.apply(
            AgentEvent(
                id: EventID("exact"),
                integration: .codexLocalSession,
                occurredAt: now,
                payload: .sessionObserved(exact)
            )
        )

        var stale = makeSession(id: "s1", state: .inactive, at: now.addingTimeInterval(5))
        stale.model = nil
        stale.source = SourceProvenance(
            confidence: .stale,
            integration: .codexAppServer,
            observedAt: now.addingTimeInterval(5)
        )
        let outcome = reducer.apply(
            AgentEvent(
                id: EventID("stale-appserver"),
                integration: .codexAppServer,
                occurredAt: now.addingTimeInterval(5),
                payload: .sessionObserved(stale)
            )
        )

        XCTAssertEqual(outcome, .ignoredStale)
        XCTAssertEqual(reducer.state.sessions[SessionID("s1")]?.state, .working)
        XCTAssertEqual(reducer.state.sessions[SessionID("s1")]?.model?.identifier, "gpt-5.6-sol")
    }

    func testStateChangeForUnknownSessionIsDroppedRatherThanInvented() {
        var reducer = AgentStateReducer()

        let outcome = reducer.apply(
            AgentEvent(
                id: EventID("e1"),
                integration: .codexHooks,
                occurredAt: now,
                payload: .sessionStateChanged(
                    sessionID: SessionID("unknown"),
                    state: .working,
                    activity: nil
                )
            )
        )

        XCTAssertEqual(outcome, .ignoredUnknownSession)
        XCTAssertTrue(reducer.state.sessions.isEmpty)
    }

    func testFinishedSessionClearsCurrentActivity() {
        var reducer = AgentStateReducer()
        reducer.apply(
            sessionObservedEvent(
                id: "e1",
                sessionID: "s1",
                state: .working,
                at: now,
                activity: "Editing files"
            )
        )

        reducer.apply(
            AgentEvent(
                id: EventID("e2"),
                integration: .codexHooks,
                occurredAt: now.addingTimeInterval(5),
                payload: .sessionEnded(sessionID: SessionID("s1"), state: .completed)
            )
        )

        let session = reducer.state.sessions[SessionID("s1")]
        XCTAssertEqual(session?.state, .completed)
        XCTAssertNil(session?.currentActivity)
    }

    // MARK: - Model identity

    func testModelIdentityIsSessionScopedAndUpdatable() {
        var reducer = AgentStateReducer()
        reducer.apply(sessionObservedEvent(id: "e1", sessionID: "s1", state: .working, at: now))

        reducer.apply(
            AgentEvent(
                id: EventID("e2"),
                integration: .codexHooks,
                occurredAt: now.addingTimeInterval(1),
                payload: .modelObserved(
                    sessionID: SessionID("s1"),
                    model: model("gpt-5.6", variant: "xhigh", at: now.addingTimeInterval(1))
                )
            )
        )

        XCTAssertEqual(reducer.state.sessions[SessionID("s1")]?.model?.identifier, "gpt-5.6")
        XCTAssertEqual(
            reducer.state.sessions[SessionID("s1")]?.harnessModelLabel,
            "Codex · gpt-5.6 · xhigh"
        )
    }

    func testOlderModelObservationIsIgnored() {
        var reducer = AgentStateReducer()
        reducer.apply(sessionObservedEvent(id: "e1", sessionID: "s1", state: .working, at: now))
        reducer.apply(
            AgentEvent(
                id: EventID("e2"),
                integration: .codexHooks,
                occurredAt: now,
                payload: .modelObserved(
                    sessionID: SessionID("s1"),
                    model: model("gpt-5.6", variant: "xhigh", at: now)
                )
            )
        )

        let outcome = reducer.apply(
            AgentEvent(
                id: EventID("e3"),
                integration: .codexHooks,
                occurredAt: now.addingTimeInterval(2),
                payload: .modelObserved(
                    sessionID: SessionID("s1"),
                    model: model("gpt-5.1", variant: nil, at: now.addingTimeInterval(-30))
                )
            )
        )

        XCTAssertEqual(outcome, .ignoredStale)
        XCTAssertEqual(reducer.state.sessions[SessionID("s1")]?.model?.identifier, "gpt-5.6")
    }

    func testLaterSnapshotWithoutModelKeepsKnownModel() {
        var reducer = AgentStateReducer()
        var session = makeSession(id: "s1", state: .working, at: now)
        session.model = model("gpt-5.6", variant: "high", at: now)
        reducer.apply(
            AgentEvent(
                id: EventID("e1"),
                integration: .codexHooks,
                occurredAt: now,
                payload: .sessionObserved(session)
            )
        )

        var withoutModel = makeSession(id: "s1", state: .working, at: now.addingTimeInterval(10))
        withoutModel.model = nil
        reducer.apply(
            AgentEvent(
                id: EventID("e2"),
                integration: .codexHooks,
                occurredAt: now.addingTimeInterval(10),
                payload: .sessionObserved(withoutModel)
            )
        )

        XCTAssertEqual(reducer.state.sessions[SessionID("s1")]?.model?.identifier, "gpt-5.6")
    }

    func testLocalExactMetadataKeepsRicherAppServerTaskTitle() {
        var reducer = AgentStateReducer()
        var titled = makeSession(id: "s1", state: .working, at: now)
        titled.displayName = "Respond to greeting"
        titled.source = SourceProvenance(
            confidence: .exact,
            integration: .codexAppServer,
            observedAt: now
        )
        reducer.apply(
            AgentEvent(
                id: EventID("appserver-title"),
                integration: .codexAppServer,
                occurredAt: now,
                payload: .sessionObserved(titled)
            )
        )

        var local = makeSession(id: "s1", state: .working, at: now.addingTimeInterval(1))
        local.displayName = "Codex Desktop"
        local.model = model("gpt-5.6-luna", variant: "medium", at: now.addingTimeInterval(1))
        local.source = SourceProvenance(
            confidence: .exact,
            integration: .codexLocalSession,
            observedAt: now.addingTimeInterval(1)
        )
        reducer.apply(
            AgentEvent(
                id: EventID("local-model"),
                integration: .codexLocalSession,
                occurredAt: now.addingTimeInterval(1),
                payload: .sessionObserved(local)
            )
        )

        let merged = reducer.state.sessions[SessionID("s1")]
        XCTAssertEqual(merged?.displayName, "Respond to greeting")
        XCTAssertEqual(merged?.model?.identifier, "gpt-5.6-luna")
    }

    // MARK: - Quota and health

    func testStaleQuotaSnapshotIsIgnored() {
        var reducer = AgentStateReducer()
        let fresh = quotaSnapshot(usedPercent: 50, at: now)
        let stale = quotaSnapshot(usedPercent: 90, at: now.addingTimeInterval(-120))

        reducer.apply(quotaEvent(id: "e1", snapshot: fresh, at: now))
        let outcome = reducer.apply(quotaEvent(id: "e2", snapshot: stale, at: now))

        XCTAssertEqual(outcome, .ignoredStale)
        XCTAssertEqual(reducer.state.quota[.codex]?.buckets.first?.primary?.usedPercent, 50)
    }

    func testIntegrationHealthIsStoredPerIntegration() {
        var reducer = AgentStateReducer()
        let health = IntegrationHealth(
            integration: .codexHooks,
            provider: .codex,
            harness: .codexCLI,
            capabilities: [.observesSessions, .resolvesPermissions],
            trust: .installedUntrusted,
            permissionMode: .ask,
            status: .degraded(reason: "Awaiting /hooks review")
        )

        reducer.apply(
            AgentEvent(
                id: EventID("e1"),
                integration: .codexHooks,
                occurredAt: now,
                payload: .integrationHealthChanged(health)
            )
        )

        let stored = reducer.state.health[.codexHooks]
        XCTAssertEqual(stored?.trust, .installedUntrusted)
        // Untrusted hooks cannot be claimed as able to resolve permissions.
        XCTAssertFalse(stored?.canResolvePermissions ?? true)
    }

    // MARK: - Projections

    func testAttentionOrderingPutsPermissionBeforeInputBeforeFailure() {
        var state = AgentBarState()
        for (id, agentState) in [
            ("failed", AgentState.failed),
            ("input", AgentState.waitingInput),
            ("permission", AgentState.waitingPermission)
        ] {
            state.sessions[SessionID(id)] = makeSession(id: id, state: agentState, at: now)
        }

        XCTAssertEqual(state.attentionSessions.map(\.id.rawValue), ["permission", "input"])
        XCTAssertEqual(state.recentSessions.map(\.id.rawValue), ["failed"])
    }

    func testBlockedSessionsStayInWorkingSectionAndOutOfWorkingCount() {
        var state = AgentBarState()
        state.sessions[SessionID("a")] = makeSession(id: "a", state: .working, at: now)
        state.sessions[SessionID("b")] = makeSession(id: "b", state: .usageLimited, at: now)
        state.sessions[SessionID("c")] = makeSession(id: "c", state: .autoApproving, at: now)

        XCTAssertEqual(Set(state.workingSessions.map(\.id.rawValue)), ["a", "b", "c"])
        XCTAssertEqual(state.summary.working, 2)
        XCTAssertEqual(state.summary.headline, "2 working")
    }

    func testSummaryCountsRequestSessionsThatAreNotAlreadyWaiting() {
        var state = AgentBarState()
        state.sessions[SessionID("a")] = makeSession(id: "a", state: .working, at: now)
        state.sessions[SessionID("b")] = makeSession(id: "b", state: .waitingPermission, at: now)
        state.requests[RequestID("r1")] = makeRequest(
            id: "r1",
            sessionID: "b",
            deadline: now.addingTimeInterval(60)
        )
        state.requests[RequestID("r2")] = makeRequest(
            id: "r2",
            sessionID: "a",
            deadline: now.addingTimeInterval(90)
        )

        XCTAssertEqual(state.summary.working, 1)
        XCTAssertEqual(state.summary.needsAttention, 2)
        XCTAssertEqual(state.summary.headline, "1 working · 2 needs you")
    }

    func testDeliveredRequestDoesNotKeepNeedsYouCountLit() {
        var state = AgentBarState()
        state.sessions[SessionID("a")] = makeSession(id: "a", state: .working, at: now)
        var delivered = makeRequest(
            id: "r1",
            sessionID: "a",
            deadline: now.addingTimeInterval(90)
        )
        delivered.status = .delivered
        delivered.resolution = DecisionResolution(decision: .allowOnce, deliveredAt: now)
        state.requests[delivered.id] = delivered

        XCTAssertEqual(state.summary.needsAttention, 0)
        XCTAssertTrue(state.pendingRequests.isEmpty)
        XCTAssertEqual(state.requestsAwaitingProvider.map(\.id), [delivered.id])
    }

    func testOutstandingRequestsAreOrderedBySoonestDeadline() {
        var state = AgentBarState()
        state.requests[RequestID("late")] = makeRequest(
            id: "late",
            sessionID: "s1",
            deadline: now.addingTimeInterval(300)
        )
        state.requests[RequestID("soon")] = makeRequest(
            id: "soon",
            sessionID: "s1",
            deadline: now.addingTimeInterval(30)
        )

        XCTAssertEqual(state.outstandingRequests.map(\.id.rawValue), ["soon", "late"])
    }

    func testEmptySummaryReadsAsNoActiveAgents() {
        XCTAssertEqual(AgentBarState.empty.summary.headline, "No active agents")
    }

    // MARK: - Helpers

    private func makeSession(
        id: String,
        state: AgentState,
        at date: Date,
        activity: String? = nil
    ) -> AgentSession {
        AgentSession(
            id: SessionID(id),
            provider: .codex,
            harness: .codexCLI,
            displayName: "Session \(id)",
            state: state,
            currentActivity: activity,
            startedAt: date.addingTimeInterval(-300),
            updatedAt: date,
            source: SourceProvenance(confidence: .exact, integration: .codexHooks, observedAt: date)
        )
    }

    private func makeRequest(id: String, sessionID: String, deadline: Date) -> PermissionRequest {
        PermissionRequest(
            id: RequestID(id),
            sessionID: SessionID(sessionID),
            provider: .codex,
            harness: .codexCLI,
            kind: .command,
            title: "Codex wants to run a command",
            summary: "Run the test suite",
            interactionMode: .promptCapable,
            createdAt: deadline.addingTimeInterval(-120),
            decisionDeadline: deadline
        )
    }

    private func model(_ identifier: String, variant: String?, at date: Date) -> ModelIdentity {
        ModelIdentity(
            identifier: identifier,
            displayName: identifier,
            reasoningEffortOrVariant: variant,
            provenance: .hookEvent,
            observedAt: date
        )
    }

    private func sessionObservedEvent(
        id: String,
        sessionID: String,
        state: AgentState,
        at date: Date,
        activity: String? = nil
    ) -> AgentEvent {
        AgentEvent(
            id: EventID(id),
            integration: .codexHooks,
            occurredAt: date,
            payload: .sessionObserved(
                makeSession(id: sessionID, state: state, at: date, activity: activity)
            )
        )
    }

    private func quotaSnapshot(usedPercent: Int, at date: Date) -> ProviderQuotaSnapshot {
        ProviderQuotaSnapshot(
            provider: .codex,
            buckets: [
                QuotaBucket(
                    id: "account",
                    primary: QuotaWindow(usedPercent: usedPercent, durationMinutes: 300)
                )
            ],
            provenance: QuotaProvenance(confidence: .exact, integration: .codexAppServer),
            observedAt: date
        )
    }

    private func quotaEvent(
        id: String,
        snapshot: ProviderQuotaSnapshot,
        at date: Date
    ) -> AgentEvent {
        AgentEvent(
            id: EventID(id),
            integration: .codexAppServer,
            occurredAt: date,
            payload: .quotaObserved(snapshot)
        )
    }
}
