import XCTest
import AppKit
import SwiftUI
@testable import AgentBar

@MainActor
final class ProviderVisualIdentityTests: XCTestCase {

    // MARK: - Logos

    func testBundledProvidersMapToTheirLogoAssets() {
        XCTAssertEqual(
            ProviderVisualIdentity.logoAssetName(for: .codex),
            "ProviderLogoCodex"
        )
        XCTAssertEqual(
            ProviderVisualIdentity.logoAssetName(for: .claude),
            "ProviderLogoClaude"
        )
        // Cursor's mark is extracted from the installed Cursor.app icon.
        XCTAssertEqual(
            ProviderVisualIdentity.logoAssetName(for: .cursor),
            "ProviderLogoCursor"
        )
        XCTAssertEqual(
            ProviderVisualIdentity.logoAssetName(for: .antigravity),
            "ProviderLogoAntigravity"
        )
    }

    /// Antigravity takes green from its gradient mark rather than the Google
    /// blue that dominates it, because Cursor already owns light blue.
    func testAntigravityIsVisuallyDistinctFromTheOtherProviders() {
        XCTAssertEqual(
            ProviderVisualIdentity.cardIdentity(provider: .antigravity, state: .working),
            .antigravityGreen
        )
        for other in [ProviderID.cursor, .codex, .claude, .buzz] {
            XCTAssertNotEqual(
                ProviderCardTheme.resolve(provider: .antigravity, state: .working),
                ProviderCardTheme.resolve(provider: other, state: .working)
            )
        }
    }

    func testProvidersWithoutSuppliedArtworkHaveNoLogo() {
        for provider in [ProviderID.gemini, .copilot, .zai, .opencode] {
            XCTAssertNil(ProviderVisualIdentity.logoAssetName(for: provider))
        }
    }

    func testSuppliedLogoAssetsLoadFromTheAppBundle() throws {
        let bundle = Bundle(for: PopoverController.self)
        for name in ["ProviderLogoCodex", "ProviderLogoClaude", "ProviderLogoCursor", "ProviderLogoAntigravity"] {
            let image = try XCTUnwrap(
                bundle.image(forResource: name),
                "\(name) must exist in the asset catalog."
            )
            XCTAssertGreaterThan(image.size.width, 0)
            XCTAssertEqual(image.size.width, image.size.height, accuracy: 0.5)
        }
    }

    func testInitialsRemainOnlyAsADefensiveFallback() {
        XCTAssertEqual(ProviderVisualIdentity.initials(for: .codex), "CX")
        XCTAssertEqual(ProviderVisualIdentity.initials(for: .claude), "CL")
        XCTAssertEqual(ProviderVisualIdentity.initials(for: .cursor), "CU")
    }

    func testAvatarsCarryAMeaningfulAccessibilityLabel() {
        XCTAssertEqual(
            ProviderVisualIdentity.avatarAccessibilityLabel(for: .codex),
            "Codex logo"
        )
        XCTAssertEqual(
            ProviderVisualIdentity.avatarAccessibilityLabel(for: .claude),
            "Claude logo"
        )
    }

    func testAvatarRendersAtTheCardSize() {
        for provider in [ProviderID.codex, .claude, .cursor] {
            let hostingView = NSHostingView(rootView: ProviderAvatarView(provider: provider))
            hostingView.layoutSubtreeIfNeeded()
            XCTAssertEqual(hostingView.fittingSize.width, 27, accuracy: 1)
            XCTAssertEqual(hostingView.fittingSize.height, 27, accuracy: 1)
        }
    }

    // MARK: - Card identity

    func testWorkingCodexCardsUseSilverAndWorkingClaudeCardsUseOrange() {
        XCTAssertEqual(
            ProviderVisualIdentity.cardIdentity(provider: .codex, state: .working),
            .codexSilver
        )
        XCTAssertEqual(
            ProviderVisualIdentity.cardIdentity(provider: .claude, state: .working),
            .claudeOrange
        )
        XCTAssertNotEqual(
            ProviderCardTheme.resolve(provider: .codex, state: .working),
            ProviderCardTheme.resolve(provider: .claude, state: .working)
        )
    }

    func testAutoApprovingStillCountsAsWorkingForProviderIdentity() {
        XCTAssertEqual(
            ProviderVisualIdentity.cardIdentity(provider: .codex, state: .autoApproving),
            .codexSilver
        )
    }

    func testUnbrandedProvidersFallBackToANeutralTreatment() {
        for provider in [ProviderID.gemini, .copilot, .zai] {
            XCTAssertEqual(
                ProviderVisualIdentity.cardIdentity(provider: provider, state: .working),
                .neutral,
                "\(provider.rawValue) should have no bundled identity"
            )
        }
    }

    /// Cursor gained its own identity when it became a live-session provider;
    /// its slate must be distinguishable from the Codex graphite beside it.
    func testCursorWorkingCardsUseTheirOwnIdentity() {
        XCTAssertEqual(
            ProviderVisualIdentity.cardIdentity(provider: .cursor, state: .working),
            .cursorSlate
        )
        XCTAssertTrue(
            ProviderVisualIdentity.cardIdentity(provider: .cursor, state: .working)
                .isProviderBranded
        )
        XCTAssertNotEqual(
            ProviderCardTheme.resolve(provider: .cursor, state: .working),
            ProviderCardTheme.resolve(provider: .codex, state: .working)
        )
    }

    /// Urgency must still override Cursor's branding, as it does for the others.
    func testCursorAttentionStatesOverrideProviderIdentity() {
        XCTAssertEqual(
            ProviderVisualIdentity.cardIdentity(provider: .cursor, state: .waitingPermission),
            .attention(.waitingPermission)
        )
    }

    func testSemanticAttentionColoursAlwaysWinOverProviderIdentity() {
        let urgentStates: [AgentState] = [
            .waitingPermission,
            .waitingInput,
            .failed,
            .usageLimited,
            .budgetLimited,
            .paused,
            .disconnected,
            .completed,
            .inactive
        ]

        for state in urgentStates {
            for provider in [ProviderID.codex, .claude] {
                let identity = ProviderVisualIdentity.cardIdentity(
                    provider: provider,
                    state: state
                )
                XCTAssertEqual(
                    identity,
                    .attention(state),
                    "\(provider.rawValue)/\(state.rawValue) must keep its semantic colour."
                )
                XCTAssertFalse(identity.isProviderBranded)
            }
        }
    }

    func testProviderTintsStayRestrainedRatherThanFillingTheWholeCard() {
        for provider in [ProviderID.codex, .claude] {
            let theme = ProviderCardTheme.resolve(provider: provider, state: .working)
            XCTAssertLessThanOrEqual(theme.fillOpacity, 0.15)
            XCTAssertGreaterThan(theme.borderOpacity, theme.fillOpacity)
            XCTAssertLessThanOrEqual(theme.borderOpacity, 0.4)
        }
    }

    func testCodexSilverIsLegibleInBothAppearances() throws {
        let silver = NSColor(ProviderVisualIdentity.codexSilver)
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            var resolved: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                resolved = silver.usingColorSpace(.sRGB)
            }
            let color = try XCTUnwrap(resolved)
            // Neither washed out nor collapsed into the background.
            XCTAssertGreaterThan(color.brightnessComponent, 0.2)
            XCTAssertLessThan(color.brightnessComponent, 0.95)
        }
    }

    func testCodexAndClaudeAppearanceTintsDiffer() throws {
        let silver = try XCTUnwrap(NSColor(ProviderVisualIdentity.codexSilver).usingColorSpace(.sRGB))
        let orange = try XCTUnwrap(NSColor(ProviderVisualIdentity.claudeOrange).usingColorSpace(.sRGB))
        XCTAssertGreaterThan(abs(silver.redComponent - orange.redComponent), 0.05)
    }

    // MARK: - Card rendering

    func testLiveAgentCardsRenderForBothProviders() {
        for provider in [ProviderID.codex, .claude] {
            let card = LiveAgentCard(
                session: session(provider: provider, state: .working),
                now: Date()
            )
            let hostingView = NSHostingView(rootView: AnyView(card.frame(width: 380)))
            hostingView.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(hostingView.fittingSize.height, 60)
        }
    }

    private func session(provider: ProviderID, state: AgentState) -> AgentSession {
        AgentSession(
            id: SessionID("\(provider.rawValue)-1"),
            provider: provider,
            harness: provider == .claude ? .claudeCode : .codexDesktop,
            displayName: provider.displayName,
            projectName: "AgentBar",
            workingDirectory: URL(fileURLWithPath: "/tmp/AgentBar"),
            model: ModelIdentity(
                identifier: "model-1",
                displayName: "model-1",
                reasoningEffortOrVariant: "high",
                provenance: .localSessionMetadata,
                observedAt: Date()
            ),
            state: state,
            currentActivity: "Thinking",
            startedAt: Date().addingTimeInterval(-30),
            updatedAt: Date(),
            source: SourceProvenance(
                confidence: .exact,
                integration: .codexLocalSession,
                observedAt: Date()
            )
        )
    }
}
