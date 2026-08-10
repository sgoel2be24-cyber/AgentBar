import XCTest
import SwiftUI
@testable import AgentBar

/// The menu-bar item used one accent colour for every working state, so the bar
/// could say "an agent is working" but never *which* one. Exactly one working
/// agent now takes that provider's identity colour; several at once stay
/// neutral, which is itself the signal that more than one is live.
final class StatusBarTintTests: XCTestCase {

    private func working(_ provider: ProviderID) -> StatusBarDisplayPlanner.AgentPresentation {
        .oneWorking(provider: provider, displayName: provider.displayName, model: "model")
    }

    // MARK: - Which provider owns the tint

    func testOneWorkingAgentIsTintedByItsProvider() {
        for provider in [ProviderID.claude, .codex, .cursor] {
            XCTAssertEqual(working(provider).tintProvider, provider)
            XCTAssertNotNil(
                ProviderVisualIdentity.statusItemTint(for: provider),
                "\(provider.rawValue) should have a menu-bar tint"
            )
        }
    }

    /// Several agents have no single owner, so no provider tint applies and the
    /// view falls back to the neutral accent.
    func testManyWorkingHasNoProviderTint() {
        XCTAssertNil(StatusBarDisplayPlanner.AgentPresentation.manyWorking(3).tintProvider)
        XCTAssertNil(ProviderVisualIdentity.statusItemTint(for: nil))
    }

    func testIdleAndAttentionCarryNoProviderTint() {
        XCTAssertNil(StatusBarDisplayPlanner.AgentPresentation.idle.tintProvider)
        XCTAssertNil(StatusBarDisplayPlanner.AgentPresentation.needsAttention(2).tintProvider)
    }

    /// A provider AgentBar ships no identity for stays neutral rather than
    /// being given an arbitrary colour.
    func testProvidersWithoutAnIdentityStayNeutral() {
        for provider in [ProviderID.gemini, .copilot, .zai] {
            XCTAssertNil(ProviderVisualIdentity.statusItemTint(for: provider))
        }
    }

    /// The three tinted providers must be visually distinct from each other.
    func testTintedProvidersAreDistinguishable() {
        let tints = [ProviderID.claude, .codex, .cursor].compactMap {
            ProviderVisualIdentity.statusItemTint(for: $0)
        }
        XCTAssertEqual(tints.count, 3)
        XCTAssertNotEqual(tints[0], tints[1])
        XCTAssertNotEqual(tints[1], tints[2])
        XCTAssertNotEqual(tints[0], tints[2])
    }

    /// The bar and the popover card for the same provider must agree, so the
    /// colour that catches the eye is the colour that explains it.
    func testMenuBarTintMatchesTheProviderCardPalette() {
        XCTAssertEqual(
            ProviderVisualIdentity.statusItemTint(for: .claude),
            ProviderVisualIdentity.claudeOrange
        )
        XCTAssertEqual(
            ProviderVisualIdentity.statusItemTint(for: .codex),
            ProviderVisualIdentity.codexSilver
        )
        XCTAssertEqual(
            ProviderVisualIdentity.statusItemTint(for: .cursor),
            ProviderVisualIdentity.cursorSlate
        )
    }

    // MARK: - The rest of the presentation is unchanged

    func testProviderIdentityDoesNotLeakIntoTheAccessibilityLabel() {
        XCTAssertEqual(
            working(.claude).accessibilityLabel,
            "\(ProviderID.claude.displayName), model, working"
        )
    }

    /// Sizing is driven by the text drawn, so adding the identity must not
    /// change the item's width.
    func testCarryingTheProviderDoesNotChangeItemWidth() {
        let withModel = StatusBarDisplayPlanner.AgentPresentation
            .oneWorking(provider: .codex, displayName: "Codex", model: "5.6 Sol")
        XCTAssertEqual(
            withModel.statusItemLength,
            StatusBarDisplayPlanner.length(
                forTextWidth: StatusBarDisplayPlanner.textWidth("5.6 Sol", pointSize: 8)
            )
        )
    }

    func testPlannerCarriesTheProviderFromTheSession() {
        let session = AgentSession(
            id: SessionID("s1"),
            provider: .claude,
            harness: .claudeCode,
            displayName: "Claude Code",
            state: .working,
            updatedAt: Date(),
            source: SourceProvenance(
                confidence: .exact,
                integration: .claudeHooks,
                observedAt: Date()
            )
        )
        let presentation = StatusBarDisplayPlanner.agentPresentation(
            workingSessions: [session],
            attentionSessions: []
        )
        XCTAssertEqual(presentation.tintProvider, .claude)
    }
}
