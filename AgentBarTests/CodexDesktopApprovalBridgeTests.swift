import XCTest
@testable import AgentBar

@MainActor
final class CodexDesktopApprovalBridgeTests: XCTestCase {

    private let referenceDate = Date(timeIntervalSince1970: 1_775_000_000)

    // MARK: - Target identity

    func testOnlyTheVerifiedCodexBundleIdentifierIsTrusted() {
        XCTAssertTrue(
            CodexDesktopApplicationIdentity.isTrusted(bundleIdentifier: "com.openai.codex")
        )
        XCTAssertFalse(
            CodexDesktopApplicationIdentity.isTrusted(bundleIdentifier: "com.openai.chat")
        )
        XCTAssertFalse(
            CodexDesktopApplicationIdentity.isTrusted(bundleIdentifier: "com.apple.Terminal")
        )
        XCTAssertFalse(CodexDesktopApplicationIdentity.isTrusted(bundleIdentifier: nil))
        XCTAssertFalse(CodexDesktopApplicationIdentity.isTrusted(bundleIdentifier: ""))
    }

    // MARK: - Control matching

    func testOnlyExactAllowOnceAndDenyLabelsMatch() {
        XCTAssertEqual(CodexApprovalControlMatcher.control(forTitle: "Allow once"), .allowOnce)
        XCTAssertEqual(CodexApprovalControlMatcher.control(forTitle: "  ALLOW   ONCE "), .allowOnce)
        XCTAssertEqual(CodexApprovalControlMatcher.control(forTitle: "Deny"), .deny)
        XCTAssertEqual(CodexApprovalControlMatcher.control(forTitle: "deny"), .deny)
    }

    func testAmbiguousOrBroaderLabelsAreRejected() {
        for title in [
            "Allow",
            "Allow always",
            "Always allow",
            "Approve",
            "Reject",
            "Don't allow",
            "Allow once and remember",
            "Cancel",
            "",
            "   "
        ] {
            XCTAssertNil(
                CodexApprovalControlMatcher.control(forTitle: title),
                "\(title) must not map to an approval control."
            )
        }
        XCTAssertNil(CodexApprovalControlMatcher.control(forTitle: nil))
    }

    // MARK: - Decision mapping

    func testDecisionsMapOntoTheMatchingNativeControl() {
        XCTAssertEqual(CodexApprovalActionMapper.control(for: .allowOnce), .allowOnce)
        XCTAssertEqual(CodexApprovalActionMapper.control(for: .deny), .deny)
        XCTAssertNil(CodexApprovalActionMapper.control(for: .abstain))
    }

    func testNoAllowAlwaysControlExists() {
        XCTAssertEqual(Set(CodexApprovalControl.allCases), [.allowOnce, .deny])
    }

    // MARK: - Resolver

    func testResolverIsActionableForOneWaitingSessionAndOneCompleteControlPair() {
        let result = resolve()

        guard case .actionable(let target) = result else {
            return XCTFail("Expected an actionable target, got \(result).")
        }
        XCTAssertEqual(target.sessionID, SessionID("codex-desktop-1"))
        XCTAssertEqual(target.processIdentifier, 4_242)
        XCTAssertEqual(target.controls.count, 2)
        XCTAssertNotNil(target.handle(for: .allowOnce))
        XCTAssertNotNil(target.handle(for: .deny))
        XCTAssertNil(target.handle(for: .abstain))
    }

    func testResolverFailsClosedWhenAccessibilityIsNotTrusted() {
        XCTAssertEqual(
            resolve(isAccessibilityTrusted: false),
            .unavailable(.accessibilityNotTrusted)
        )
    }

    func testResolverFailsClosedWhenTheFeatureIsOff() {
        XCTAssertEqual(
            resolve(isFeatureEnabled: false),
            .unavailable(.accessibilityDisabledBySetting)
        )
    }

    func testResolverRequiresAWaitingCodexDesktopSession() {
        XCTAssertEqual(
            resolve(sessions: [session(state: .working)]),
            .unavailable(.noWaitingSession)
        )
        XCTAssertEqual(
            resolve(sessions: [session(id: "cli", harness: .codexCLI)]),
            .unavailable(.noWaitingSession)
        )
        XCTAssertEqual(
            resolve(sessions: [session(id: "claude", provider: .claude, harness: .claudeCode)]),
            .unavailable(.noWaitingSession)
        )
    }

    func testResolverRefusesWhenTwoDesktopSessionsAreWaiting() {
        XCTAssertEqual(
            resolve(sessions: [session(id: "a"), session(id: "b")]),
            .unavailable(.ambiguousWaitingSessions)
        )
    }

    func testResolverRefusesAnUntrustedProcess() {
        XCTAssertEqual(
            resolve(observation: observation(bundleIdentifier: "com.example.other")),
            .unavailable(.untrustedProcess)
        )
    }

    func testResolverRefusesWhenTheTargetAppIsNotRunning() {
        XCTAssertEqual(resolve(useNilObservation: true), .unavailable(.targetAppNotRunning))
    }

    func testResolverRefusesADuplicatedControl() {
        let duplicated = observation(candidates: [
            candidate(id: "allow-1", control: .allowOnce),
            candidate(id: "allow-2", control: .allowOnce),
            candidate(id: "deny-1", control: .deny)
        ])
        XCTAssertEqual(resolve(observation: duplicated), .unavailable(.ambiguousControls))
    }

    func testResolverRefusesAnIncompleteControlSet() {
        let allowOnly = observation(candidates: [candidate(id: "allow-1", control: .allowOnce)])
        XCTAssertEqual(resolve(observation: allowOnly), .unavailable(.incompleteControlSet))
    }

    func testResolverRefusesWhenNoControlsWereFound() {
        XCTAssertEqual(
            resolve(observation: observation(candidates: [])),
            .unavailable(.noApprovalControls)
        )
    }

    func testResolverRefusesControlsSpreadAcrossWindows() {
        let split = observation(candidates: [
            candidate(id: "allow-1", control: .allowOnce, windowIdentity: "4242.window.0"),
            candidate(id: "deny-1", control: .deny, windowIdentity: "4242.window.1")
        ])
        XCTAssertEqual(resolve(observation: split), .unavailable(.controlsSpanMultipleWindows))
    }

    func testResolverDiscardsCandidatesFromAnotherProcess() {
        let foreign = observation(candidates: [
            candidate(id: "allow-1", control: .allowOnce, processIdentifier: 9_999),
            candidate(id: "deny-1", control: .deny, processIdentifier: 9_999)
        ])
        XCTAssertEqual(resolve(observation: foreign), .unavailable(.noApprovalControls))
    }

    func testResolverRefusesADisabledControl() {
        let disabled = observation(candidates: [
            candidate(id: "allow-1", control: .allowOnce, isEnabled: false),
            candidate(id: "deny-1", control: .deny)
        ])
        XCTAssertEqual(resolve(observation: disabled), .unavailable(.controlDisabled))
    }

    func testResolverRefusesAStaleObservation() {
        let stale = observation(
            observedAt: referenceDate.addingTimeInterval(
                -(CodexApprovalResolver.maximumObservationAge + 1)
            )
        )
        XCTAssertEqual(resolve(observation: stale), .unavailable(.staleObservation))
    }

    func testEveryUnavailableReasonHasANonActionableStatusThatNeverPromisesApproval() {
        for reason in CodexApprovalUnavailableReason.allCases {
            let message = reason.statusMessage
            XCTAssertFalse(message.isEmpty)
            XCTAssertLessThanOrEqual(message.count, 90, "\(reason) status is too long: \(message)")
            XCTAssertTrue(
                message.contains("Approve in Codex"),
                "\(reason) must point the user at Codex, got: \(message)"
            )
        }
    }

    // MARK: - Coordinator

    func testCoordinatorNeverTouchesAccessibilityWhenTheFeatureIsOff() {
        let driver = FakeAccessibilityDriver()
        let coordinator = makeCoordinator(driver: driver, enabled: false)

        coordinator.refreshAvailability(sessions: [session()])

        XCTAssertEqual(driver.trustQueryCount, 0)
        XCTAssertEqual(driver.observationCount, 0)
        XCTAssertEqual(driver.promptCount, 0)
        XCTAssertEqual(coordinator.availability, .unavailable(.accessibilityDisabledBySetting))
    }

    func testCoordinatorDoesNotObserveWithoutTrust() {
        let driver = FakeAccessibilityDriver()
        driver.isTrusted = false
        let coordinator = makeCoordinator(driver: driver)

        coordinator.refreshAvailability(sessions: [session()])

        XCTAssertEqual(driver.observationCount, 0)
        XCTAssertEqual(driver.promptCount, 0, "Refreshing must never prompt.")
        XCTAssertEqual(coordinator.availability, .unavailable(.accessibilityNotTrusted))
    }

    func testCoordinatorDoesNotObserveWithoutAWaitingDesktopSession() {
        let driver = FakeAccessibilityDriver()
        let coordinator = makeCoordinator(driver: driver)

        coordinator.refreshAvailability(sessions: [session(state: .working)])

        XCTAssertEqual(driver.observationCount, 0)
        XCTAssertEqual(coordinator.availability, .unavailable(.noWaitingSession))
    }

    func testOnlyExplicitSetupPrompts() {
        let driver = FakeAccessibilityDriver()
        let coordinator = makeCoordinator(driver: driver)

        coordinator.refreshTrust()
        XCTAssertEqual(driver.promptCount, 0)

        coordinator.requestAccessibilityPermission()
        XCTAssertEqual(driver.promptCount, 1)
    }

    func testCoordinatorPressesTheMatchedControlAndWaitsForCodex() {
        let driver = FakeAccessibilityDriver()
        driver.observation = observation()
        let coordinator = makeCoordinator(driver: driver)
        let waiting = session()

        coordinator.refreshAvailability(sessions: [waiting])
        XCTAssertEqual(coordinator.uiState(for: waiting), .actionable(waiting.id))

        let result = coordinator.send(.allowOnce, for: waiting, sessions: [waiting])

        XCTAssertEqual(result, .pressed)
        XCTAssertEqual(driver.pressedHandles.count, 1)
        XCTAssertEqual(driver.pressedProcessIdentifiers, [4_242])
        // A press is not an approval: the card must say it is waiting for Codex.
        XCTAssertEqual(coordinator.uiState(for: waiting), .awaitingCodex(waiting.id))
    }

    func testCoordinatorRefusesToPressWhenMatchingIsUnsafe() {
        let driver = FakeAccessibilityDriver()
        driver.observation = observation(candidates: [
            candidate(id: "allow-1", control: .allowOnce),
            candidate(id: "allow-2", control: .allowOnce),
            candidate(id: "deny-1", control: .deny)
        ])
        let coordinator = makeCoordinator(driver: driver)
        let waiting = session()

        let result = coordinator.send(.allowOnce, for: waiting, sessions: [waiting])

        XCTAssertEqual(result, .rejected(.ambiguousControls))
        XCTAssertTrue(driver.pressedHandles.isEmpty)
    }

    func testAbstainNeverPressesAnything() {
        let driver = FakeAccessibilityDriver()
        driver.observation = observation()
        let coordinator = makeCoordinator(driver: driver)
        let waiting = session()

        let result = coordinator.send(.abstain, for: waiting, sessions: [waiting])

        XCTAssertEqual(result, .rejected(.incompleteControlSet))
        XCTAssertTrue(driver.pressedHandles.isEmpty)
    }

    func testAFailedPressIsNotReportedAsDelivered() {
        let driver = FakeAccessibilityDriver()
        driver.observation = observation()
        driver.pressSucceeds = false
        let coordinator = makeCoordinator(driver: driver)
        let waiting = session()

        let result = coordinator.send(.deny, for: waiting, sessions: [waiting])

        XCTAssertEqual(result, .pressFailed)
        XCTAssertNotEqual(coordinator.uiState(for: waiting), .awaitingCodex(waiting.id))
    }

    func testTheJournalClearsTheAwaitingStateWhenTheSessionMovesOn() {
        let driver = FakeAccessibilityDriver()
        driver.observation = observation()
        let coordinator = makeCoordinator(driver: driver)
        let waiting = session()

        coordinator.refreshAvailability(sessions: [waiting])
        XCTAssertEqual(coordinator.send(.allowOnce, for: waiting, sessions: [waiting]), .pressed)
        XCTAssertEqual(coordinator.uiState(for: waiting), .awaitingCodex(waiting.id))

        // The provider journal reports the session is working again.
        let resumed = session(state: .working)
        coordinator.refreshAvailability(sessions: [resumed])

        XCTAssertNotEqual(coordinator.uiState(for: resumed), .awaitingCodex(resumed.id))
        XCTAssertEqual(coordinator.availability, .unavailable(.noWaitingSession))
    }

    func testAnUnconfirmedPressStopsBlockingTheCardAfterTheDeliveryTimeout() {
        let driver = FakeAccessibilityDriver()
        driver.observation = observation()
        var clock = referenceDate
        let coordinator = CodexDesktopApprovalCoordinator(
            driver: driver,
            defaults: makeDefaults(enabled: true),
            now: { clock }
        )
        let waiting = session()

        XCTAssertEqual(coordinator.send(.allowOnce, for: waiting, sessions: [waiting]), .pressed)
        XCTAssertEqual(coordinator.uiState(for: waiting), .awaitingCodex(waiting.id))

        clock = referenceDate.addingTimeInterval(
            CodexDesktopApprovalCoordinator.deliveryTimeout + 1
        )
        driver.observation = observation(observedAt: clock)
        coordinator.refreshAvailability(sessions: [waiting])

        XCTAssertNotEqual(coordinator.uiState(for: waiting), .awaitingCodex(waiting.id))
    }

    // MARK: - Privacy

    func testNoPromptOrCommandTextCanEnterTheBridgeMetadata() {
        // The candidate type only carries an opaque handle, the matched action,
        // and process/window identity — there is nowhere to put arbitrary text.
        let candidate = candidate(id: "allow-1", control: .allowOnce)
        let mirrored = Mirror(reflecting: candidate).children.compactMap(\.label).sorted()

        XCTAssertEqual(
            mirrored,
            ["control", "handle", "isEnabled", "processIdentifier", "windowIdentity"]
        )
        XCTAssertFalse(candidate.handle.id.contains("rm -rf"))
        XCTAssertEqual(candidate.windowIdentity, "4242.window.0")
    }

    func testMatchingDiscardsTheRawLabelInsteadOfReturningIt() {
        // Only the enum survives matching; the label itself is never handed back.
        let control = CodexApprovalControlMatcher.control(
            forTitle: "Allow once"
        )
        XCTAssertEqual(control, .allowOnce)
        XCTAssertEqual(CodexApprovalControl.allowOnce.rawValue, "allowOnce")
    }

    // MARK: - Helpers

    private func resolve(
        sessions: [AgentSession]? = nil,
        observation providedObservation: CodexApprovalObservation? = nil,
        useNilObservation: Bool = false,
        isAccessibilityTrusted: Bool = true,
        isFeatureEnabled: Bool = true
    ) -> CodexApprovalAvailability {
        CodexApprovalResolver.resolve(
            sessions: sessions ?? [session()],
            observation: providedObservation ?? (useNilObservation ? nil : observation()),
            isAccessibilityTrusted: isAccessibilityTrusted,
            isFeatureEnabled: isFeatureEnabled,
            now: referenceDate
        )
    }

    private func session(
        id: String = "codex-desktop-1",
        provider: ProviderID = .codex,
        harness: HarnessID = .codexDesktop,
        state: AgentState = .waitingPermission
    ) -> AgentSession {
        AgentSession(
            id: SessionID(id),
            provider: provider,
            harness: harness,
            displayName: "Codex Desktop",
            state: state,
            updatedAt: referenceDate,
            source: SourceProvenance(
                confidence: .exact,
                integration: .codexLocalSession,
                observedAt: referenceDate
            )
        )
    }

    private func observation(
        bundleIdentifier: String? = "com.openai.codex",
        candidates: [CodexApprovalControlCandidate]? = nil,
        observedAt: Date? = nil
    ) -> CodexApprovalObservation {
        CodexApprovalObservation(
            processIdentifier: 4_242,
            bundleIdentifier: bundleIdentifier,
            candidates: candidates ?? [
                candidate(id: "allow-1", control: .allowOnce),
                candidate(id: "deny-1", control: .deny)
            ],
            observedAt: observedAt ?? referenceDate
        )
    }

    private func candidate(
        id: String,
        control: CodexApprovalControl,
        processIdentifier: pid_t = 4_242,
        windowIdentity: String = "4242.window.0",
        isEnabled: Bool = true
    ) -> CodexApprovalControlCandidate {
        CodexApprovalControlCandidate(
            handle: AccessibilityElementHandle(id),
            control: control,
            processIdentifier: processIdentifier,
            windowIdentity: windowIdentity,
            isEnabled: isEnabled
        )
    }

    private func makeCoordinator(
        driver: FakeAccessibilityDriver,
        enabled: Bool = true
    ) -> CodexDesktopApprovalCoordinator {
        CodexDesktopApprovalCoordinator(
            driver: driver,
            defaults: makeDefaults(enabled: enabled),
            now: { [referenceDate] in referenceDate }
        )
    }

    private func makeDefaults(enabled: Bool) -> UserDefaults {
        let suite = "CodexDesktopApprovalBridgeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(enabled, forKey: CodexDesktopApprovalCoordinator.enabledDefaultsKey)
        return defaults
    }
}

// MARK: - Fake driver

@MainActor
private final class FakeAccessibilityDriver: CodexDesktopAccessibilityDriving {
    var isTrusted = true
    var observation: CodexApprovalObservation?
    var pressSucceeds = true

    private(set) var trustQueryCount = 0
    private(set) var observationCount = 0
    private(set) var promptCount = 0
    private(set) var settingsOpenCount = 0
    private(set) var pressedHandles: [AccessibilityElementHandle] = []
    private(set) var pressedProcessIdentifiers: [pid_t] = []

    func isProcessTrusted() -> Bool {
        trustQueryCount += 1
        return isTrusted
    }

    func requestTrustPrompt() {
        promptCount += 1
    }

    func openAccessibilitySettings() {
        settingsOpenCount += 1
    }

    func observeApprovalControls(at now: Date) -> CodexApprovalObservation? {
        observationCount += 1
        guard let observation else { return nil }
        return CodexApprovalObservation(
            processIdentifier: observation.processIdentifier,
            bundleIdentifier: observation.bundleIdentifier,
            candidates: observation.candidates,
            observedAt: observation.observedAt
        )
    }

    func press(_ handle: AccessibilityElementHandle, processIdentifier: pid_t) -> Bool {
        guard pressSucceeds else { return false }
        pressedHandles.append(handle)
        pressedProcessIdentifiers.append(processIdentifier)
        return true
    }
}
