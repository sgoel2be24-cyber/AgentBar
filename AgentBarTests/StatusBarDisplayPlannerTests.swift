import XCTest
import SwiftUI
@testable import AgentBar

final class ServiceTypeColorTests: XCTestCase {
    func testCodexDarkColorIsGray400() {
        let color = ServiceType.codex.darkColor
        // gray-400: (0.60, 0.63, 0.67)
        let resolved = NSColor(color).usingColorSpace(.sRGB)!
        XCTAssertEqual(resolved.redComponent, 0.60, accuracy: 0.01)
        XCTAssertEqual(resolved.greenComponent, 0.63, accuracy: 0.01)
        XCTAssertEqual(resolved.blueComponent, 0.67, accuracy: 0.01)
    }

    func testAllServicesHaveDistinctDarkColors() {
        let colors = ServiceType.allCases.map { NSColor($0.darkColor).usingColorSpace(.sRGB)! }
        for i in 0..<colors.count {
            for j in (i + 1)..<colors.count {
                let same = abs(colors[i].redComponent - colors[j].redComponent) < 0.05
                    && abs(colors[i].greenComponent - colors[j].greenComponent) < 0.05
                    && abs(colors[i].blueComponent - colors[j].blueComponent) < 0.05
                XCTAssertFalse(same, "\(ServiceType.allCases[i]) and \(ServiceType.allCases[j]) have nearly identical darkColor")
            }
        }
    }
}

final class StatusBarDisplayPlannerTests: XCTestCase {
    func testAgentAttentionOverridesWorking() {
        XCTAssertEqual(
            StatusBarDisplayPlanner.agentPresentation(
                workingSessions: [makeSession(id: "working", state: .working)],
                attentionSessions: [makeSession(id: "attention", state: .waitingPermission)],
                pendingRequestCount: 1
            ),
            .needsAttention(2)
        )
    }

    func testOneWorkingSessionShowsProviderAndCompactExactModel() {
        XCTAssertEqual(
            StatusBarDisplayPlanner.agentPresentation(
                workingSessions: [
                    makeSession(id: "working", state: .working, model: "gpt-5.6-sol")
                ],
                attentionSessions: []
            ),
            .oneWorking(provider: .codex, displayName: "Codex", model: "5.6 Sol")
        )
    }

    func testMultipleWorkingSessionsUseCompactCount() {
        XCTAssertEqual(
            StatusBarDisplayPlanner.agentPresentation(
                workingSessions: [
                    makeSession(id: "one", state: .working),
                    makeSession(id: "two", state: .working)
                ],
                attentionSessions: []
            ),
            .manyWorking(2)
        )
    }

    func testIdleUsesSmallestMenuBarFootprint() {
        let idle = StatusBarDisplayPlanner.agentPresentation(
            workingSessions: [],
            attentionSessions: []
        )
        XCTAssertEqual(idle, .idle)
        XCTAssertEqual(idle.statusItemLength, StatusBarDisplayPlanner.Metrics.idleLength)
    }

    // MARK: - Menu-bar footprint

    /// The idle item is a square slot the size the system gives its own
    /// single-glyph items, so AgentBar neither shrinks visually nor reserves
    /// width it does not draw into.
    func testIdleItemIsASquareSlotSizedLikeSystemMenuBarIcons() {
        XCTAssertEqual(StatusBarDisplayPlanner.Metrics.idleLength, 24)
        XCTAssertGreaterThanOrEqual(
            StatusBarDisplayPlanner.Metrics.idleSymbolPointSize,
            15,
            "The idle glyph must be optically comparable to neighbouring system icons."
        )
        XCTAssertLessThan(
            StatusBarDisplayPlanner.Metrics.idleSymbolPointSize,
            StatusBarDisplayPlanner.Metrics.idleLength,
            "The glyph must still fit inside the square slot."
        )
    }

    func testIdleIsTighterThanEveryBusyState() {
        let idle = StatusBarDisplayPlanner.AgentPresentation.idle.statusItemLength
        let busy: [StatusBarDisplayPlanner.AgentPresentation] = [
            .needsAttention(1),
            .needsAttention(12),
            .manyWorking(3),
            .oneWorking(provider: .codex, displayName: "Codex", model: nil),
            .oneWorking(provider: .codex, displayName: "Codex", model: "5.6 Sol")
        ]

        for presentation in busy {
            XCTAssertGreaterThan(
                presentation.statusItemLength,
                idle,
                "\(presentation) must expand beyond the idle square, not the other way round."
            )
        }
    }

    func testBusyStatesCompactBackToTheIdleSquare() {
        // The planner is pure, so returning to no sessions returns to the square.
        let busy = StatusBarDisplayPlanner.agentPresentation(
            workingSessions: [makeSession(id: "one", state: .working, model: "gpt-5.6-sol")],
            attentionSessions: []
        )
        XCTAssertGreaterThan(busy.statusItemLength, StatusBarDisplayPlanner.Metrics.idleLength)

        let settled = StatusBarDisplayPlanner.agentPresentation(
            workingSessions: [],
            attentionSessions: []
        )
        XCTAssertEqual(settled.statusItemLength, StatusBarDisplayPlanner.Metrics.idleLength)
    }

    func testWidthGrowsOnlyWithTheTextThatIsActuallyDrawn() {
        let short = StatusBarDisplayPlanner.AgentPresentation
            .oneWorking(provider: .codex, displayName: "Codex", model: nil).statusItemLength
        let long = StatusBarDisplayPlanner.AgentPresentation
            .oneWorking(provider: .codex, displayName: "Codex", model: "Sonnet 5").statusItemLength

        XCTAssertGreaterThan(long, short)
        XCTAssertEqual(
            StatusBarDisplayPlanner.AgentPresentation.needsAttention(1).statusItemLength,
            StatusBarDisplayPlanner.length(
                forTextWidth: StatusBarDisplayPlanner.textWidth("1", pointSize: 11)
            )
        )
    }

    func testEveryStateStaysWithinTheMenuBarBudget() {
        let states: [StatusBarDisplayPlanner.AgentPresentation] = [
            .idle,
            .needsAttention(999),
            .manyWorking(999),
            .oneWorking(provider: .codex, displayName: "Codex", model: String(repeating: "M", count: 40))
        ]

        for state in states {
            XCTAssertLessThanOrEqual(
                state.statusItemLength,
                StatusBarDisplayPlanner.Metrics.maximumLength,
                "\(state) must not annex the menu bar."
            )
            XCTAssertGreaterThanOrEqual(
                state.statusItemLength,
                StatusBarDisplayPlanner.Metrics.idleLength,
                "\(state) must stay a reasonable click target."
            )
        }
    }

    /// The previous fixed widths reserved space nothing drew into.
    func testFootprintIsTighterThanThePreviousFixedWidths() {
        XCTAssertLessThan(StatusBarDisplayPlanner.AgentPresentation.idle.statusItemLength, 30)
        XCTAssertLessThan(
            StatusBarDisplayPlanner.AgentPresentation.needsAttention(1).statusItemLength,
            54
        )
        XCTAssertLessThan(
            StatusBarDisplayPlanner.AgentPresentation.manyWorking(3).statusItemLength,
            86
        )
        XCTAssertLessThan(
            StatusBarDisplayPlanner.AgentPresentation
                .oneWorking(provider: .codex, displayName: "Codex", model: "5.6 Sol").statusItemLength,
            132
        )
    }

    func testTextWidthIsDeterministicAndMonotonic() {
        XCTAssertEqual(StatusBarDisplayPlanner.textWidth("", pointSize: 10), 0)
        XCTAssertEqual(
            StatusBarDisplayPlanner.textWidth("Codex", pointSize: 9),
            StatusBarDisplayPlanner.textWidth("Codex", pointSize: 9)
        )
        XCTAssertGreaterThan(
            StatusBarDisplayPlanner.textWidth("Codex Desktop", pointSize: 9),
            StatusBarDisplayPlanner.textWidth("Codex", pointSize: 9)
        )
    }

    func testClaudeModelCompaction() {
        XCTAssertEqual(StatusBarDisplayPlanner.compactModelName("claude-opus-5"), "Opus 5")
        XCTAssertEqual(StatusBarDisplayPlanner.compactModelName("claude-sonnet-5"), "Sonnet 5")
    }

    private func makeSession(
        id: String,
        state: AgentState,
        model: String? = nil
    ) -> AgentSession {
        let date = Date()
        return AgentSession(
            id: SessionID(id),
            provider: .codex,
            harness: .codexDesktop,
            displayName: "Codex Desktop",
            model: model.map {
                ModelIdentity(
                    identifier: $0,
                    displayName: $0,
                    provenance: .localSessionMetadata,
                    observedAt: date
                )
            },
            state: state,
            updatedAt: date,
            source: SourceProvenance(
                confidence: .exact,
                integration: .codexLocalSession,
                observedAt: date
            )
        )
    }
}
