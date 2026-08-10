import XCTest
import SwiftUI
@testable import AgentBar

@MainActor
final class ManualRefreshCoordinatorTests: XCTestCase {

    private let referenceDate = Date(timeIntervalSince1970: 1_775_000_000)

    // MARK: - Fan-out

    func testOneRefreshFansOutToEveryRegisteredSource() async {
        let codex = RecordingRefreshSource(outcomes: [.init(target: "OpenAI Codex", succeeded: true)])
        let claude = RecordingRefreshSource(outcomes: [.init(target: "Claude Code", succeeded: true)])
        let cursor = RecordingRefreshSource(outcomes: [.init(target: "Cursor", succeeded: true)])
        let coordinator = ManualRefreshCoordinator(
            sources: [codex, claude, cursor],
            now: { [referenceDate] in referenceDate }
        )

        let report = await coordinator.refresh()

        XCTAssertEqual(codex.refreshCount, 1)
        XCTAssertEqual(claude.refreshCount, 1)
        XCTAssertEqual(cursor.refreshCount, 1)
        XCTAssertEqual(
            report.succeededTargets.sorted(),
            ["Claude Code", "Cursor", "OpenAI Codex"]
        )
        XCTAssertTrue(report.isCompleteSuccess)
        XCTAssertNil(report.failureSummary)
    }

    func testTheLiveViewModelRefreshesEveryConfiguredProvider() async {
        let claude = MockUsageProvider(
            serviceType: .claude,
            result: .success(UsageData.mock(service: .claude))
        )
        let codex = MockUsageProvider(
            serviceType: .codex,
            result: .success(UsageData.mock(service: .codex))
        )
        let cursor = MockUsageProvider(
            serviceType: .cursor,
            result: .success(UsageData.mock(service: .cursor))
        )
        let viewModel = UsageViewModel(providers: [claude, codex, cursor])
        let coordinator = ManualRefreshCoordinator(sources: [viewModel])

        let report = await coordinator.refresh()

        XCTAssertEqual(claude.fetchCount, 1)
        XCTAssertEqual(codex.fetchCount, 1)
        XCTAssertEqual(cursor.fetchCount, 1)
        XCTAssertEqual(
            Set(report.succeededTargets),
            Set([ServiceType.claude, .codex, .cursor].map(\.rawValue))
        )
    }

    // MARK: - Coalescing and loading state

    func testRepeatedClicksAreCoalescedOntoOneRun() async {
        let slow = RecordingRefreshSource(
            outcomes: [.init(target: "OpenAI Codex", succeeded: true)],
            delay: .milliseconds(60)
        )
        let coordinator = ManualRefreshCoordinator(sources: [slow])

        async let first = coordinator.refresh()
        async let second = coordinator.refresh()
        async let third = coordinator.refresh()
        let reports = await [first, second, third]

        XCTAssertEqual(slow.refreshCount, 1, "Extra clicks must not re-fetch.")
        XCTAssertEqual(Set(reports.map(\.completedAt)).count, 1)
        XCTAssertGreaterThanOrEqual(coordinator.coalescedRequestCount, 1)
    }

    func testControlIsDisabledWhileARefreshIsInFlight() async {
        let gate = RefreshGate()
        let source = GatedRefreshSource(gate: gate)
        let coordinator = ManualRefreshCoordinator(sources: [source])

        XCTAssertTrue(coordinator.isRefreshControlEnabled)
        XCTAssertFalse(coordinator.isRefreshing)

        let running = Task { await coordinator.refresh() }
        await gate.waitUntilStarted()

        XCTAssertTrue(coordinator.isRefreshing)
        XCTAssertFalse(coordinator.isRefreshControlEnabled)

        await gate.release()
        _ = await running.value

        XCTAssertFalse(coordinator.isRefreshing)
        XCTAssertTrue(coordinator.isRefreshControlEnabled)
    }

    // MARK: - Timestamp semantics

    func testTimestampIsOnlyRecordedWhenARealResultArrives() async {
        let gate = RefreshGate()
        let source = GatedRefreshSource(gate: gate)
        var clock = referenceDate
        let coordinator = ManualRefreshCoordinator(sources: [source], now: { clock })

        XCTAssertNil(coordinator.lastReport)

        let running = Task { await coordinator.refresh() }
        await gate.waitUntilStarted()
        // A click alone must never relabel cached data as fresh.
        XCTAssertNil(coordinator.lastReport)

        clock = referenceDate.addingTimeInterval(30)
        await gate.release()
        _ = await running.value

        XCTAssertEqual(coordinator.lastReport?.completedAt, clock)
    }

    func testAFailedProviderKeepsItsLastKnownValuesAndTimestamp() async {
        let succeeding = MockUsageProvider(
            serviceType: .claude,
            result: .success(UsageData.mock(service: .claude))
        )
        let failing = FlippableUsageProvider(
            serviceType: .codex,
            data: UsageData.mock(service: .codex, fiveHourPct: 0.42)
        )
        let viewModel = UsageViewModel(providers: [succeeding, failing])

        await viewModel.fetchAllUsage()
        let firstCodex = try? XCTUnwrap(viewModel.usageData.first { $0.service == .codex })
        XCTAssertEqual(firstCodex?.fiveHourUsage.used, 0.42 * 1_000_000)

        failing.shouldFail = true
        let outcomes = await viewModel.fetchAllUsage()

        let secondCodex = viewModel.usageData.first { $0.service == .codex }
        XCTAssertEqual(
            secondCodex?.fiveHourUsage.used,
            firstCodex?.fiveHourUsage.used,
            "A failed provider must keep its last known value."
        )
        XCTAssertEqual(
            secondCodex?.lastUpdated,
            firstCodex?.lastUpdated,
            "A failed provider must not be relabelled as freshly updated."
        )
        XCTAssertEqual(
            outcomes.first { $0.target == ServiceType.codex.rawValue }?.succeeded,
            false
        )
    }

    func testFailedFirstFetchIsUnavailableInsteadOfFreshZeroUsage() async {
        let failing = FlippableUsageProvider(
            serviceType: .codex,
            data: UsageData.mock(service: .codex)
        )
        failing.shouldFail = true
        let viewModel = UsageViewModel(providers: [failing])

        let outcomes = await viewModel.fetchAllUsage()
        let codex = viewModel.usageData.first { $0.service == .codex }

        XCTAssertEqual(outcomes, [.init(target: ServiceType.codex.rawValue, succeeded: false)])
        XCTAssertEqual(codex?.isAvailable, false)
        XCTAssertEqual(codex?.lastUpdated, Date.distantPast)
        XCTAssertEqual(viewModel.lastError, "Usage could not be refreshed")
    }

    // MARK: - Partial failure

    func testPartialFailureIsReportedTruthfullyWithoutHidingSuccesses() async {
        let coordinator = ManualRefreshCoordinator(
            sources: [
                RecordingRefreshSource(outcomes: [
                    .init(target: "Claude Code", succeeded: true),
                    .init(target: "OpenAI Codex", succeeded: false)
                ])
            ],
            now: { [referenceDate] in referenceDate }
        )

        let report = await coordinator.refresh()

        XCTAssertFalse(report.isCompleteSuccess)
        XCTAssertTrue(report.hasFailures)
        XCTAssertEqual(report.succeededTargets, ["Claude Code"])
        XCTAssertEqual(report.failedTargets, ["OpenAI Codex"])
        XCTAssertEqual(report.failureSummary, "OpenAI Codex did not refresh")
        XCTAssertEqual(
            report.failureDetail,
            "Showing last known values for: OpenAI Codex"
        )
    }

    func testMultipleFailuresCollapseIntoOneShortSummary() async {
        let coordinator = ManualRefreshCoordinator(
            sources: [
                RecordingRefreshSource(outcomes: [
                    .init(target: "Claude Code", succeeded: false),
                    .init(target: "OpenAI Codex", succeeded: false),
                    .init(target: "Cursor", succeeded: true)
                ])
            ]
        )

        let report = await coordinator.refresh()

        XCTAssertEqual(report.failureSummary, "2 sources did not refresh")
        XCTAssertEqual(report.succeededTargets, ["Cursor"])
    }

    // MARK: - Accessibility

    func testRefreshControlIsLabelledForVoiceOverAndTooltips() {
        XCTAssertEqual(
            ManualRefreshButton.accessibilityLabel,
            "Refresh agent status and usage limits"
        )
    }

    func testRefreshButtonKeepsAFixedFooterSlot() {
        let coordinator = ManualRefreshCoordinator(sources: [])
        let idle = NSHostingView(rootView: ManualRefreshButton(coordinator: coordinator))
        idle.layoutSubtreeIfNeeded()
        let idleSize = idle.fittingSize

        XCTAssertGreaterThanOrEqual(idleSize.width, ManualRefreshButton.slotSize)
        XCTAssertGreaterThanOrEqual(idleSize.height, ManualRefreshButton.slotSize)
    }
}

// MARK: - Test doubles

@MainActor
private final class RecordingRefreshSource: ManualRefreshSource {
    private let outcomes: [ManualRefreshOutcome]
    private let delay: Duration?
    private(set) var refreshCount = 0

    init(outcomes: [ManualRefreshOutcome], delay: Duration? = nil) {
        self.outcomes = outcomes
        self.delay = delay
    }

    func performManualRefresh() async -> [ManualRefreshOutcome] {
        refreshCount += 1
        if let delay {
            try? await Task.sleep(for: delay)
        }
        return outcomes
    }
}

private actor RefreshGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func markStarted() {
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }

    func waitUntilReleased() async {
        if released { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }
}

@MainActor
private final class GatedRefreshSource: ManualRefreshSource {
    private let gate: RefreshGate

    init(gate: RefreshGate) {
        self.gate = gate
    }

    func performManualRefresh() async -> [ManualRefreshOutcome] {
        await gate.markStarted()
        await gate.waitUntilReleased()
        return [ManualRefreshOutcome(target: "Gated", succeeded: true)]
    }
}

private final class FlippableUsageProvider: UsageProviderProtocol, @unchecked Sendable {
    let serviceType: ServiceType
    private let data: UsageData
    var shouldFail = false

    init(serviceType: ServiceType, data: UsageData) {
        self.serviceType = serviceType
        self.data = data
    }

    func isConfigured() async -> Bool { true }

    func fetchUsage() async throws -> UsageData {
        if shouldFail { throw APIError.noData }
        return data
    }
}
