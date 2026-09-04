import XCTest
@testable import AgentBar

final class PermissionLifecycleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_775_000_000)

    func testDecisionIsDeliveredNotApplied() {
        var reducer = reducerWithPendingRequest()

        let outcome = reducer.decide(requestID: RequestID("r1"), decision: .allowOnce, at: now)

        guard case .delivered(let request) = outcome else {
            return XCTFail("Expected the decision to be delivered, got \(outcome)")
        }
        XCTAssertEqual(request.status, .delivered)
        XCTAssertEqual(request.resolution?.decision, .allowOnce)
        XCTAssertNil(request.resolution?.reconciledAt)
    }

    func testFirstResponseWinsAndLateResponseIsRejected() {
        var reducer = reducerWithPendingRequest()
        _ = reducer.decide(requestID: RequestID("r1"), decision: .deny, at: now)

        let late = reducer.decide(
            requestID: RequestID("r1"),
            decision: .allowOnce,
            at: now.addingTimeInterval(1)
        )

        XCTAssertEqual(late, .rejectedAlreadyResolved(.delivered))
        XCTAssertEqual(reducer.state.requests[RequestID("r1")]?.resolution?.decision, .deny)
    }

    func testProviderCanOverrideADeliveredAllow() {
        var reducer = reducerWithPendingRequest()
        _ = reducer.decide(requestID: RequestID("r1"), decision: .allowOnce, at: now)

        reducer.apply(
            AgentEvent(
                id: EventID("e-outcome"),
                integration: .claudeHooks,
                occurredAt: now.addingTimeInterval(2),
                payload: .permissionOutcomeObserved(requestID: RequestID("r1"), outcome: .overridden)
            )
        )

        let request = reducer.state.requests[RequestID("r1")]
        XCTAssertEqual(request?.status, .overridden)
        XCTAssertEqual(request?.resolution?.reconciledAt, now.addingTimeInterval(2))
        XCTAssertEqual(request?.status.displayName, "Overridden by provider rules")
    }

    func testLaterProviderOutcomeCanCorrectSynchronousBridgeReconciliation() {
        var reducer = reducerWithPendingRequest()
        _ = reducer.decide(requestID: RequestID("r1"), decision: .allowOnce, at: now)

        reducer.apply(
            AgentEvent(
                id: EventID("e-returned"),
                integration: .claudeHooks,
                occurredAt: now.addingTimeInterval(1),
                payload: .permissionOutcomeObserved(requestID: RequestID("r1"), outcome: .applied)
            )
        )
        reducer.apply(
            AgentEvent(
                id: EventID("e-corrected"),
                integration: .claudeHooks,
                occurredAt: now.addingTimeInterval(2),
                payload: .permissionOutcomeObserved(requestID: RequestID("r1"), outcome: .overridden)
            )
        )

        let request = reducer.state.requests[RequestID("r1")]
        XCTAssertEqual(request?.status, .overridden)
        XCTAssertEqual(request?.resolution?.reconciledAt, now.addingTimeInterval(2))
    }

    func testExpiryRecordsAbstentionNotApproval() {
        var reducer = reducerWithPendingRequest(interactionMode: .headless)

        let expired = reducer.expireRequests(at: now.addingTimeInterval(200))

        XCTAssertEqual(expired, [RequestID("r1")])
        let request = reducer.state.requests[RequestID("r1")]
        XCTAssertEqual(request?.status, .expired)
        XCTAssertEqual(request?.resolution?.decision, .abstain)
        XCTAssertEqual(
            request?.resolution?.note,
            "No decision means the provider denies this tool call."
        )
    }

    func testExpiredRequestCannotBeDecided() {
        var reducer = reducerWithPendingRequest()

        let outcome = reducer.decide(
            requestID: RequestID("r1"),
            decision: .allowOnce,
            at: now.addingTimeInterval(200)
        )

        XCTAssertEqual(outcome, .rejectedExpired)
    }

    func testAbstainIsNotAUserFacingDecision() {
        var reducer = reducerWithPendingRequest()

        let outcome = reducer.decide(requestID: RequestID("r1"), decision: .abstain, at: now)

        XCTAssertEqual(outcome, .rejectedUnsupportedDecision)
        XCTAssertEqual(reducer.state.requests[RequestID("r1")]?.status, .pending)
        XCTAssertEqual(PermissionDecision.userFacing, [.deny, .allowOnce])
    }

    func testResolvedElsewhereMarksRequestWithoutAnAgentBarDecision() {
        var reducer = reducerWithPendingRequest()

        reducer.apply(
            AgentEvent(
                id: EventID("e-elsewhere"),
                integration: .codexHooks,
                occurredAt: now.addingTimeInterval(5),
                payload: .permissionResolvedElsewhere(requestID: RequestID("r1"))
            )
        )

        let request = reducer.state.requests[RequestID("r1")]
        XCTAssertEqual(request?.status, .resolvedElsewhere)
        XCTAssertEqual(request?.resolution?.decision, .abstain)
    }

    func testRepeatedRequestIDIsNotASecondApproval() {
        var reducer = reducerWithPendingRequest()
        _ = reducer.decide(requestID: RequestID("r1"), decision: .deny, at: now)

        let outcome = reducer.apply(
            AgentEvent(
                id: EventID("e-retry"),
                integration: .codexHooks,
                occurredAt: now.addingTimeInterval(1),
                payload: .permissionRequested(pendingRequest())
            )
        )

        XCTAssertEqual(outcome, .ignoredDuplicate)
        XCTAssertEqual(reducer.state.requests[RequestID("r1")]?.status, .delivered)
    }

    func testResolvedRequestsArePruned() {
        var reducer = reducerWithPendingRequest()
        _ = reducer.expireRequests(at: now.addingTimeInterval(200))

        reducer.pruneResolvedRequests(olderThan: 60, at: now.addingTimeInterval(600))

        XCTAssertTrue(reducer.state.requests.isEmpty)
    }

    // MARK: - Card behaviour

    func testUrgencyThresholdAndCountdownUseTheRealDeadline() {
        let request = pendingRequest(deadline: now.addingTimeInterval(120))

        XCTAssertEqual(request.remainingTime(at: now), 120)
        XCTAssertFalse(request.isUrgent(at: now))
        XCTAssertTrue(request.isUrgent(at: now.addingTimeInterval(95)))
        XCTAssertTrue(request.isExpired(at: now.addingTimeInterval(120)))
        XCTAssertEqual(request.remainingTime(at: now.addingTimeInterval(500)), 0)
    }

    func testBroadScopeRequiresSecondConfirmationAndDenyKeepsFocus() {
        let broad = pendingRequest(commandPreview: "sudo rm -rf /tmp/build-cache")
        XCTAssertTrue(broad.requiresSecondConfirmation)
        XCTAssertNil(broad.commandPreview)
        XCTAssertEqual(broad.defaultFocusedDecision, .deny)

        let lowRisk = pendingRequest(
            commandPreview: "swift test",
            risk: RiskAssessment(level: .low, provenance: .providerReported)
        )
        XCTAssertFalse(lowRisk.requiresSecondConfirmation)
        XCTAssertEqual(lowRisk.defaultFocusedDecision, .allowOnce)
    }

    func testMissingProviderRiskReadsAsUnratedRatherThanInvented() {
        let request = pendingRequest()

        XCTAssertEqual(request.displayedRisk.level, .unrated)
        XCTAssertEqual(request.displayedRisk.provenance, .unavailable)
        XCTAssertEqual(request.displayedRisk.level.displayName, "Unrated")
    }

    func testDeadlinePolicyClampsToDocumentedRange() {
        XCTAssertEqual(PermissionDeadlinePolicy.defaultSeconds, 120)
        XCTAssertEqual(PermissionDeadlinePolicy.clamp(5), 30)
        XCTAssertEqual(PermissionDeadlinePolicy.clamp(900), 600)
        XCTAssertEqual(PermissionDeadlinePolicy.clamp(180), 180)
    }

    func testInteractionModeDescribesTheRealNoDecisionOutcome() {
        XCTAssertEqual(
            SessionInteractionMode.promptCapable.noDecisionOutcomeDescription,
            "No decision returns control to the agent's own prompt."
        )
        XCTAssertEqual(
            SessionInteractionMode.headless.noDecisionOutcomeDescription,
            "No decision means the provider denies this tool call."
        )
    }

    // MARK: - Router

    func testRouterSerializesDecisionsThroughOneOwner() async {
        var state = AgentBarState()
        state.requests[RequestID("r1")] = pendingRequest()
        let router = AgentEventRouter(state: state)

        // Bind the date locally so the concurrent tasks do not capture `self`.
        let decisionDate = now
        async let first = router.decide(
            requestID: RequestID("r1"),
            decision: .allowOnce,
            at: decisionDate
        )
        async let second = router.decide(
            requestID: RequestID("r1"),
            decision: .deny,
            at: decisionDate
        )
        let outcomes = await [first, second]

        let deliveredCount = outcomes.filter {
            if case .delivered = $0 { return true }
            return false
        }.count
        XCTAssertEqual(deliveredCount, 1, "Exactly one decision may win.")
        let finalStatus = await router.state.requests[RequestID("r1")]?.status
        XCTAssertEqual(finalStatus, .delivered)
    }

    // MARK: - Helpers

    private func reducerWithPendingRequest(
        interactionMode: SessionInteractionMode = .promptCapable
    ) -> AgentStateReducer {
        var state = AgentBarState()
        state.requests[RequestID("r1")] = pendingRequest(interactionMode: interactionMode)
        return AgentStateReducer(state: state)
    }

    private func pendingRequest(
        deadline: Date? = nil,
        commandPreview: String? = nil,
        risk: RiskAssessment? = nil,
        interactionMode: SessionInteractionMode = .promptCapable
    ) -> PermissionRequest {
        PermissionRequest(
            id: RequestID("r1"),
            sessionID: SessionID("s1"),
            provider: .codex,
            harness: .codexCLI,
            kind: .command,
            title: "Codex wants to run a command",
            summary: "Run the project's test script",
            commandPreview: commandPreview,
            providerRisk: risk,
            interactionMode: interactionMode,
            createdAt: now,
            decisionDeadline: deadline ?? now.addingTimeInterval(120)
        )
    }
}
