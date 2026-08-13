import XCTest
@testable import AgentBar

/// Antigravity's usage panel is fed by a loopback Connect RPC, not by anything
/// on disk. Captured from the live language server on 2026-08-14:
///
/// ```
/// POST https://127.0.0.1:<port>/exa.language_server_pb.LanguageServerService/GetUserStatus
/// x-codeium-csrf-token: <token from the process command line>
/// ```
///
/// Fourteen models came back in two pools, matching the panel's own grouping:
/// eleven Gemini models sharing `remainingFraction 0.9993016`, and three
/// Claude/GPT models sharing `1.0`.
final class AntigravityQuotaTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Trimmed to the fields the reader decodes, but otherwise the real shape —
    /// including the identity fields that must be discarded.
    private let liveResponse = """
    {"userStatus":{
      "name":"A Person","email":"person@example.com",
      "planStatus":{"planInfo":{"planName":"Pro","teamsTier":"TEAMS_TIER_PRO"}},
      "cascadeModelConfigData":{"clientModelConfigs":[
        {"modelId":"gemini-3.7-flash-high",
         "quotaInfo":{"remainingFraction":0.9993016,"resetTime":"2026-08-13T23:30:37Z"}},
        {"modelId":"gemini-pro-agent",
         "quotaInfo":{"remainingFraction":0.9993016,"resetTime":"2026-08-13T23:30:37Z"}},
        {"modelId":"claude-opus-4-6-thinking",
         "quotaInfo":{"remainingFraction":1,"resetTime":"2026-08-13T23:41:33Z"}},
        {"modelId":"gpt-oss-120b-medium",
         "quotaInfo":{"remainingFraction":1,"resetTime":"2026-08-13T23:41:33Z"}}
      ]},
      "userTier":{"id":"g1-pro-tier","description":"Google AI Pro"}
    }}
    """

    private func decodeLive() throws -> AntigravityUserStatusResponse {
        try JSONDecoder().decode(
            AntigravityUserStatusResponse.self,
            from: Data(liveResponse.utf8)
        )
    }

    // MARK: - The captured response

    func testLiveResponseDecodes() throws {
        let response = try decodeLive()
        let configs = try XCTUnwrap(
            response.userStatus?.cascadeModelConfigData?.clientModelConfigs
        )
        XCTAssertEqual(configs.count, 4)
        XCTAssertEqual(response.userStatus?.userTier?.description, "Google AI Pro")
    }

    /// The plan comes from `userTier.description`, which is the Google plan the
    /// user actually holds — not `planInfo.planName`, which reports the
    /// Codeium-lineage "Pro" and would be misleading.
    func testPlanIsTheGoogleTierNotTheCodeiumPlanName() throws {
        XCTAssertEqual(
            AntigravityQuotaMapper.planName(from: try decodeLive().userStatus),
            "Google AI Pro"
        )
    }

    func testTwoPoolsBecomeTwoBuckets() throws {
        let snapshot = AntigravityQuotaMapper.snapshot(
            from: try decodeLive(),
            observedAt: now
        )
        XCTAssertEqual(snapshot.provider, .antigravity)
        XCTAssertEqual(snapshot.plan, "Google AI Pro")
        XCTAssertEqual(snapshot.provenance.confidence, .exact)
        XCTAssertEqual(snapshot.buckets.count, 2)
        XCTAssertEqual(snapshot.buckets.map(\.displayName), ["Gemini", "Claude & GPT"])
    }

    /// Antigravity reports what is **left**; AgentBar shows what is used.
    func testRemainingFractionIsInvertedIntoUsage() {
        XCTAssertEqual(AntigravityQuotaMapper.usedPercent(remainingFraction: 1), 0)
        XCTAssertEqual(AntigravityQuotaMapper.usedPercent(remainingFraction: 0), 100)
        XCTAssertEqual(AntigravityQuotaMapper.usedPercent(remainingFraction: 0.25), 75)
        // The captured Gemini pool: 0.07% used, which rounds to 0.
        XCTAssertEqual(AntigravityQuotaMapper.usedPercent(remainingFraction: 0.9993016), 0)
    }

    func testOutOfRangeFractionsAreClamped() {
        XCTAssertEqual(AntigravityQuotaMapper.usedPercent(remainingFraction: 1.5), 0)
        XCTAssertEqual(AntigravityQuotaMapper.usedPercent(remainingFraction: -0.5), 100)
    }

    func testResetTimesArePreservedPerPool() throws {
        let snapshot = AntigravityQuotaMapper.snapshot(
            from: try decodeLive(),
            observedAt: now
        )
        let gemini = try XCTUnwrap(snapshot.buckets.first { $0.id == "gemini" }?.primary)
        let other = try XCTUnwrap(snapshot.buckets.first { $0.id == "claudeAndGPT" }?.primary)

        XCTAssertEqual(gemini.resetsAt, DateUtils.parseISO8601("2026-08-13T23:30:37Z"))
        XCTAssertEqual(other.resetsAt, DateUtils.parseISO8601("2026-08-13T23:41:33Z"))
    }

    /// Antigravity reports a fraction and a reset, never a token or request
    /// count, so no amount is attached — and therefore no denominator can be
    /// invented for it.
    func testNoAmountIsFabricatedFromAFraction() throws {
        let snapshot = AntigravityQuotaMapper.snapshot(
            from: try decodeLive(),
            observedAt: now
        )
        for window in snapshot.buckets.compactMap(\.primary) {
            XCTAssertNil(window.amount)
        }
    }

    /// The worst case in a pool is what matters, in case Antigravity ever
    /// splits a family across differing quotas.
    func testWorstCaseInAPoolWins() {
        let configs = [
            AntigravityModelConfig(
                modelId: "gemini-a",
                quotaInfo: AntigravityQuotaInfo(remainingFraction: 0.9, resetTime: nil)
            ),
            AntigravityModelConfig(
                modelId: "gemini-b",
                quotaInfo: AntigravityQuotaInfo(remainingFraction: 0.4, resetTime: nil)
            )
        ]
        let windows = AntigravityQuotaMapper.windows(from: configs)
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(windows.first?.window.usedPercent, 60)
    }

    func testModelsAreGroupedIntoTheTwoMeteredPools() {
        XCTAssertEqual(AntigravityModelFamily.family(forModelID: "gemini-3.7-flash-high"), .gemini)
        XCTAssertEqual(AntigravityModelFamily.family(forModelID: "gemini-pro-agent"), .gemini)
        XCTAssertEqual(AntigravityModelFamily.family(forModelID: "claude-sonnet-4-6"), .claudeAndGPT)
        XCTAssertEqual(AntigravityModelFamily.family(forModelID: "gpt-oss-120b-medium"), .claudeAndGPT)
    }

    /// No models, or no quota at all, must read as Unavailable rather than 0%.
    func testEmptyResponseIsUnavailable() throws {
        let response = try JSONDecoder().decode(
            AntigravityUserStatusResponse.self,
            from: Data("{\"userStatus\":{}}".utf8)
        )
        let snapshot = AntigravityQuotaMapper.snapshot(from: response, observedAt: now)
        XCTAssertEqual(snapshot.provenance.confidence, .unavailable)
        XCTAssertFalse(snapshot.isAvailable)
    }

    /// The pools have no reported duration, so without a bucket name they
    /// rendered as "Window 1" twice over. The bucket names itself, so that is
    /// what the row shows.
    func testWindowsAreLabelledByTheirPoolNotByPosition() throws {
        let snapshot = AntigravityQuotaMapper.snapshot(
            from: try decodeLive(),
            observedAt: now
        )
        let labels = QuotaProjection.chips(from: snapshot).map(\.windowLabel)
        XCTAssertEqual(labels, ["Gemini", "Claude & GPT"])
        XCTAssertFalse(labels.contains { $0.hasPrefix("Window ") })
    }

    /// Antigravity has no `ServiceType`, so without a provider-keyed lookup its
    /// usage row drew in the accent blue — indistinguishable from Cursor —
    /// while its card and menu-bar pulse were green.
    func testUsageRowUsesTheSameGreenAsTheCard() {
        XCTAssertEqual(
            ProviderVisualIdentity.statusItemTint(for: .antigravity),
            ProviderVisualIdentity.antigravityGreen
        )
        XCTAssertNotEqual(
            ProviderVisualIdentity.statusItemTint(for: .antigravity),
            ProviderVisualIdentity.statusItemTint(for: .cursor)
        )
    }

    // MARK: - Privacy

    /// The response carries the signed-in user's name and email. Neither may be
    /// decoded.
    func testIdentityFieldsAreNotDecoded() throws {
        XCTAssertEqual(AntigravityUserStatus.allowedKeys, ["userTier", "cascadeModelConfigData"])
        XCTAssertFalse(AntigravityUserStatus.allowedKeys.contains("name"))
        XCTAssertFalse(AntigravityUserStatus.allowedKeys.contains("email"))

        let dumped = String(describing: try decodeLive())
        for secret in ["A Person", "person@example.com"] {
            XCTAssertFalse(dumped.contains(secret), "identity leaked: \(secret)")
        }
    }

    // MARK: - Discovery

    /// The port is assigned at runtime (`--https_server_port 0`), so it is read
    /// from the live socket; the CSRF token is on the command line.
    func testProcessDiscoveryFindsThePIDAndToken() throws {
        let listing = """
        501 /usr/libexec/other --csrf_token nope
        60832 /Applications/Antigravity.app/Contents/Resources/bin/language_server --standalone --https_server_port 0 --csrf_token d599b6fa-9ef2-460d-9d1f-e9ec907d2348
        """
        let process = try XCTUnwrap(AntigravityLocalService.parseProcess(listing))
        XCTAssertEqual(process.pid, 60832)
        XCTAssertEqual(process.csrfToken, "d599b6fa-9ef2-460d-9d1f-e9ec907d2348")
    }

    /// Only Antigravity's own bundled binary is ever matched, so no unrelated
    /// process is inspected or contacted.
    func testDiscoveryIgnoresUnrelatedProcesses() {
        XCTAssertNil(
            AntigravityLocalService.parseProcess(
                "123 /usr/bin/some_language_server --csrf_token abc"
            )
        )
        XCTAssertNil(AntigravityLocalService.parseProcess(""))
    }

    func testPortsAreParsedFromTheSocketListing() {
        let lsof = """
        COMMAND     PID    USER   FD   TYPE  DEVICE SIZE/OFF NODE NAME
        language_ 60832 Shikhar    7u  IPv4  0xabcd      0t0  TCP 127.0.0.1:49999 (LISTEN)
        language_ 60832 Shikhar    8u  IPv4  0xdcba      0t0  TCP 127.0.0.1:50000 (LISTEN)
        """
        XCTAssertEqual(AntigravityLocalService.parsePorts(lsof), [49999, 50000])
    }

    func testEndpointDiscoveryPairsEveryPortWithTheToken() {
        let service = AntigravityLocalService(
            processList: {
                "1 /Applications/Antigravity.app/Contents/Resources/bin/language_server --csrf_token tok"
            },
            listeningPorts: { _ in "TCP 127.0.0.1:49999 (LISTEN)\nTCP 127.0.0.1:50000 (LISTEN)" }
        )
        let endpoints = service.discoverEndpoints()
        XCTAssertEqual(endpoints.map(\.port), [49999, 50000])
        XCTAssertTrue(endpoints.allSatisfy { $0.csrfToken == "tok" })
    }

    func testNoEndpointsWhenAntigravityIsNotRunning() {
        let service = AntigravityLocalService(
            processList: { "" },
            listeningPorts: { _ in "" }
        )
        XCTAssertTrue(service.discoverEndpoints().isEmpty)
    }

    func testRPCPathAndHeaderMatchTheVerifiedEndpoint() {
        XCTAssertEqual(
            AntigravityLocalService.rpcPath,
            "/exa.language_server_pb.LanguageServerService/GetUserStatus"
        )
        XCTAssertEqual(AntigravityLocalService.csrfHeader, "x-codeium-csrf-token")
    }
}

import AppKit
import SwiftUI

/// The window-label column was a fixed 30pt, sized for `5h`/`7d`. Once
/// Antigravity started naming its pools, `Gemini` wrapped to two lines and
/// `Claude & GPT` to three inside that width.
@MainActor
final class AntigravityRowLayoutTests: XCTestCase {

    private func rowHeight(forLabel label: String) -> CGFloat {
        let chip = QuotaChip(
            id: "antigravity.\(label)",
            provider: .antigravity,
            bucketName: label,
            windowLabel: label,
            usedPercent: 0,
            amountLabel: nil,
            resetsAt: Date().addingTimeInterval(3_600),
            confidence: .exact,
            provenanceDescription: "Exact · antigravity.local-service",
            tokenUsage: .notTokenBased,
            amountSlot: .empty
        )
        let view = ProviderQuotaDetailRow(
            snapshot: ProviderQuotaSnapshot(
                provider: .antigravity,
                buckets: [
                    QuotaBucket(
                        id: label,
                        displayName: label,
                        primary: QuotaWindow(usedPercent: chip.usedPercent, resetsAt: chip.resetsAt)
                    )
                ],
                plan: "Google AI Pro",
                provenance: QuotaProvenance(confidence: .exact, integration: .antigravityLocalService),
                observedAt: Date()
            ),
            now: Date()
        )
        let host = NSHostingView(rootView: AnyView(view.frame(width: 398)))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    /// A named pool must occupy exactly as much vertical space as a short
    /// duration label — i.e. one line.
    func testNamedPoolsRenderOnOneLine() {
        let baseline = rowHeight(forLabel: "5h")
        for label in ["Gemini", "Claude & GPT"] {
            XCTAssertEqual(
                rowHeight(forLabel: label),
                baseline,
                accuracy: 1,
                "\(label) should not wrap"
            )
        }
    }
}
