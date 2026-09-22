import XCTest
import AppKit
import SwiftUI
@testable import AgentBar

/// Renders every fixture-driven state so the new popover surface is verified
/// without any live provider integration.
@MainActor
final class AgentFixtureRenderingTests: XCTestCase {
    private let now = AgentBarFixtures.referenceDate

    func testFixturesCoverEveryAgentState() {
        let states = Set(AgentBarFixtures.sessions(now: now).map(\.state))

        XCTAssertEqual(
            states,
            Set(AgentState.allCases),
            "Every agent state needs a reviewable fixture."
        )
    }

    func testFixturesCoverTheDecisionLifecycle() {
        let statuses = Set(AgentBarFixtures.requests(now: now).map(\.status))

        XCTAssertTrue(statuses.isSuperset(of: [.pending, .delivered, .expired, .resolvedElsewhere]))
    }

    func testFixtureModelLabelsDegradeInsteadOfGuessing() {
        let sessions = AgentBarFixtures.sessions(now: now)

        let withEffort = sessions.first { $0.id == SessionID("codex-agentbar") }
        XCTAssertEqual(withEffort?.harnessModelLabel, "Codex · gpt-5.6 · xhigh")

        let withoutEffort = sessions.first { $0.id == SessionID("claude-main") }
        XCTAssertEqual(withoutEffort?.harnessModelLabel, "Claude Code · Opus 4.1")

        let withoutModel = sessions.first { $0.id == SessionID("claude-subagent") }
        XCTAssertEqual(withoutModel?.harnessModelLabel, "Claude Code · Model unavailable")
    }

    func testFixtureStateSeedsAllThreeStores() {
        let coordinator = AgentBarStateCoordinator.seeded(with: AgentBarFixtures.state(now: now))

        XCTAssertFalse(coordinator.sessionStore.attentionSessions.isEmpty)
        XCTAssertFalse(coordinator.sessionStore.workingSessions.isEmpty)
        XCTAssertFalse(coordinator.sessionStore.recentSessions.isEmpty)
        XCTAssertFalse(coordinator.permissionStore.outstanding.isEmpty)
        XCTAssertFalse(coordinator.permissionStore.resolved.isEmpty)
        XCTAssertFalse(coordinator.quotaStore.chips.isEmpty)
        // working + autoApproving = 3. Only the two pending human decisions count
        // as attention; the delivered request is awaiting provider reconciliation.
        XCTAssertEqual(coordinator.sessionStore.summary.headline, "3 working · 2 needs you")
        XCTAssertEqual(coordinator.permissionStore.pending.count, 2)
        XCTAssertEqual(coordinator.permissionStore.awaitingProvider.count, 1)
    }

    func testAgentSectionsRenderAtPopoverWidth() {
        let coordinator = AgentBarStateCoordinator.seeded(with: AgentBarFixtures.state(now: now))
        let view = AgentSectionsView(
            sessionStore: coordinator.sessionStore,
            permissionStore: coordinator.permissionStore,
            quotaStore: coordinator.quotaStore,
            now: now
        )

        let size = renderedSize(of: view, width: DetailPopoverView.contentSize.width - 32)

        XCTAssertGreaterThan(size.height, 200, "Fixture sections should produce real content.")
        XCTAssertLessThanOrEqual(
            size.width,
            DetailPopoverView.contentSize.width,
            "Agent rows must not overflow the popover width."
        )
    }

    func testEveryPermissionCardStateRendersWithoutCollapsing() {
        for request in AgentBarFixtures.requests(now: now) {
            let card = PermissionRequestCard(request: request, now: now) { _ in }
            let size = renderedSize(of: card, width: 368)

            XCTAssertGreaterThan(
                size.height,
                40,
                "Card for \(request.id.rawValue) (\(request.status.rawValue)) should render content."
            )
        }
    }

    func testPermissionCardRoutesDecisionsToTheStore() {
        let coordinator = AgentBarStateCoordinator.seeded(with: AgentBarFixtures.state(now: now))
        var captured: [(RequestID, PermissionDecision)] = []
        coordinator.permissionStore.decisionHandler = { captured.append(($0, $1)) }

        let request = try? XCTUnwrap(coordinator.permissionStore.outstanding.first)
        guard let request else { return }
        let card = PermissionRequestCard(request: request, now: now) { decision in
            coordinator.permissionStore.decide(request.id, decision)
        }
        card.triggerDecisionForTesting(.deny)

        XCTAssertEqual(captured.count, 1)
        XCTAssertEqual(captured.first?.0, request.id)
        XCTAssertEqual(captured.first?.1, .deny)
    }

    func testQuotaChipsRenderExactEstimatedAndUnavailableStates() {
        let chips = QuotaProjection.chips(from: AgentBarFixtures.quotaSnapshots(now: now))
        let confidences = Set(chips.map(\.confidence))

        XCTAssertTrue(confidences.isSuperset(of: [.exact, .estimated, .unavailable]))
        for chip in chips {
            let size = renderedSize(of: QuotaChipView(chip: chip, now: now), width: 368)
            XCTAssertGreaterThan(size.height, 0, "Chip \(chip.id) should render.")
        }
    }

    func testDetailPopoverKeepsLegacyRowsAlongsideAgentSections() {
        let viewModel = UsageViewModel(providers: [])
        viewModel.usageData = [
            UsageData(
                service: .codex,
                fiveHourUsage: UsageMetric(used: 40, total: 100, unit: .percent, resetTime: nil),
                weeklyUsage: nil,
                lastUpdated: now,
                isAvailable: true
            )
        ]
        let coordinator = AgentBarStateCoordinator.seeded(with: AgentBarFixtures.state(now: now))

        let hostingView = NSHostingView(
            rootView: DetailPopoverView(viewModel: viewModel, agentCoordinator: coordinator)
        )
        hostingView.frame = NSRect(origin: .zero, size: DetailPopoverView.contentSize)
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertNotNil(findScrollView(in: hostingView), "Popover content must stay scrollable.")
        XCTAssertEqual(hostingView.fittingSize.width, DetailPopoverView.contentSize.width)

        let environment = ProcessInfo.processInfo.environment
        if environment["AGENTBAR_WRITE_README_SCREENSHOT"] == "1"
            || environment["TEST_RUNNER_AGENTBAR_WRITE_README_SCREENSHOT"] == "1" {
            let captureNow = Date()
            viewModel.usageData = [
                UsageData(
                    service: .codex,
                    fiveHourUsage: UsageMetric(used: 40, total: 100, unit: .percent, resetTime: captureNow.addingTimeInterval(3_600)),
                    weeklyUsage: nil,
                    lastUpdated: captureNow,
                    isAvailable: true
                )
            ]
            let captureCoordinator = AgentBarStateCoordinator.seeded(
                with: AgentBarFixtures.state(now: captureNow)
            )
            let captureHost = NSHostingView(
                rootView: DetailPopoverView(
                    viewModel: viewModel,
                    agentCoordinator: captureCoordinator
                )
            )
            captureHost.frame = NSRect(origin: .zero, size: DetailPopoverView.contentSize)
            captureHost.layoutSubtreeIfNeeded()
            writeReadmeScreenshot(from: captureHost)
        }
    }

    func testHermesOpenSessionAndClaudeRecoveryRenderTogether() {
        let session = AgentSession(
            id: SessionID("hermes.preview"), provider: .hermes, harness: .hermes,
            displayName: "Hermes",
            model: ModelIdentity(identifier: "kimi-k3-fast", displayName: "kimi-k3-fast",
                                 provenance: .localSessionMetadata, observedAt: now),
            state: .inactive, currentActivity: "13,775 in · 35 out · 2 messages",
            updatedAt: now,
            source: SourceProvenance(confidence: .estimated, integration: .hermesLocalSessions, observedAt: now)
        )
        var state = AgentBarState(sessions: [session.id: session])
        state.hermesOverview = HermesOverview(desktopRunning: true,
            latest: HermesSessionMetadata(id: "desktop", source: "desktop", model: "kimi-k3-fast",
                inputTokens: 13775, outputTokens: 35, messages: 2, tools: 0,
                updatedAt: now, working: false))
        let coordinator = AgentBarStateCoordinator.seeded(with: state)
        let model = UsageViewModel(providers: [])
        model.usageData = [UsageData(service: .claude, fiveHourUsage: .zero,
                                     weeklyUsage: nil, lastUpdated: now, isAvailable: false)]
        model.lastError = ClaudeCredentialState.missing.statusMessage
        let host = NSHostingView(rootView: DetailPopoverView(viewModel: model, agentCoordinator: coordinator))
        host.frame = NSRect(origin: .zero, size: DetailPopoverView.contentSize)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(coordinator.sessionStore.openSessions.count, 1)
        XCTAssertTrue(AgentSectionsView.hasContent(attentionSessions: 0, workingSessions: 0,
                                                  outstandingPermissions: 0, openSessions: 1))
        XCTAssertEqual(host.fittingSize.width, DetailPopoverView.contentSize.width)
        XCTAssertNotNil(findScrollView(in: host))
        let environment = ProcessInfo.processInfo.environment
        if environment["TEST_RUNNER_AGENTBAR_WRITE_RELIABILITY_SCREENSHOT"] == "1"
            || environment["AGENTBAR_WRITE_RELIABILITY_SCREENSHOT"] == "1" {
            writeReadmeScreenshot(from: host, filename: "reliability-preview.png")
        }
    }

    func testEmptyCoordinatorRendersNothingSoReleaseBehaviourIsUnchanged() {
        let coordinator = AgentBarStateCoordinator()
        let view = AgentSectionsView(
            sessionStore: coordinator.sessionStore,
            permissionStore: coordinator.permissionStore,
            quotaStore: coordinator.quotaStore,
            now: now
        )

        XCTAssertEqual(renderedSize(of: view, width: 368).height, 0)
    }

    // MARK: - Helpers

    private func renderedSize(of view: some View, width: CGFloat) -> CGSize {
        let hostingView = NSHostingView(rootView: AnyView(view.frame(width: width)))
        hostingView.layoutSubtreeIfNeeded()
        return hostingView.fittingSize
    }

    private func findScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        for child in view.subviews {
            if let match = findScrollView(in: child) { return match }
        }
        return nil
    }

    private func writeReadmeScreenshot(from hostingView: NSView, filename: String = "screenshot.png") {
        hostingView.appearance = NSAppearance(named: .darkAqua)
        let frame = NSRect(origin: .zero, size: DetailPopoverView.contentSize)
        hostingView.frame = frame
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.appearance = NSAppearance(named: .darkAqua)
        window.orderBack(nil)
        hostingView.layoutSubtreeIfNeeded()

        let bounds = hostingView.bounds
        guard bounds.width > 0, bounds.height > 0,
              let bitmap = hostingView.bitmapImageRepForCachingDisplay(in: bounds) else {
            XCTFail("Could not capture popover bitmap")
            return
        }
        hostingView.cacheDisplay(in: bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            XCTFail("Could not encode PNG")
            return
        }
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/assets/\(filename)")
        do {
            try png.write(to: url)
        } catch {
            XCTFail("Could not write screenshot: \(error)")
        }
        window.close()
    }
}
