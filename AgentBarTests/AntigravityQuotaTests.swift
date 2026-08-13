import XCTest
@testable import AgentBar

/// Antigravity's usage panel is fed by a loopback Connect RPC, not by anything
/// on disk. `RetrieveUserQuotaSummary`, captured from the live language server
/// on 2026-08-14, is the one that carries the real per-window split — a
/// `weekly` and a `5h` bucket per group, each with its own `remainingFraction`
/// and `resetTime`.
final class AntigravityQuotaTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Verbatim shape of the captured response.
    private let liveSummary = """
    {"response":{"groups":[
      {"displayName":"Gemini Models",
       "description":"Models within this group: Gemini Flash, Gemini Pro",
       "buckets":[
         {"bucketId":"gemini-weekly","displayName":"Weekly Limit Remaining",
          "window":"weekly","remainingFraction":0.99776334,
          "resetTime":"2026-08-20T18:30:37Z"},
         {"bucketId":"gemini-5h","displayName":"Five Hour Limit Remaining",
          "window":"5h","remainingFraction":0.9865801,
          "resetTime":"2026-08-13T23:30:37Z"}]},
      {"displayName":"Claude and GPT models",
       "buckets":[
         {"bucketId":"3p-weekly","window":"weekly","remainingFraction":1,
          "resetTime":"2026-08-20T18:52:41Z"},
         {"bucketId":"3p-5h","window":"5h","remainingFraction":1,
          "resetTime":"2026-08-13T23:52:41Z"}]}]}}
    """

    private func decodeLive() throws -> AntigravityQuotaSummaryResponse {
        try JSONDecoder().decode(
            AntigravityQuotaSummaryResponse.self,
            from: Data(liveSummary.utf8)
        )
    }

    private func snapshot() throws -> ProviderQuotaSnapshot {
        AntigravityQuotaMapper.snapshot(
            from: try decodeLive(),
            plan: "Google AI Pro",
            observedAt: now
        )
    }

    // MARK: - Shape

    func testLiveSummaryDecodes() throws {
        let groups = try XCTUnwrap(decodeLive().response?.groups)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first?.buckets?.count, 2)
    }

    /// Only the Gemini pool is surfaced. The Claude/GPT pool meters models
    /// AgentBar already tracks through their own providers, so showing it here
    /// would be a second, unrelated number under the same name.
    func testOnlyTheGeminiPoolIsSurfaced() throws {
        let snapshot = try snapshot()
        XCTAssertEqual(snapshot.buckets.count, 1)
        XCTAssertEqual(snapshot.buckets.first?.id, "gemini")
        XCTAssertEqual(snapshot.buckets.flatMap(\.windows).count, 2)
    }

    /// 5h first, then weekly — the same order every other multi-window provider
    /// uses.
    func testFiveHourComesBeforeWeekly() throws {
        let windows = try snapshot().buckets.flatMap(\.windows)
        XCTAssertEqual(windows.map(\.durationLabel), ["5h", "7d"])
    }

    /// Antigravity reports what is **left**; AgentBar shows what is used.
    func testRemainingFractionIsInvertedIntoUsage() throws {
        let windows = try snapshot().buckets.flatMap(\.windows)
        // 0.9865801 remaining -> 1% used; 0.99776334 -> 0%.
        XCTAssertEqual(windows.map(\.usedPercent), [1, 0])

        XCTAssertEqual(AntigravityQuotaMapper.usedPercent(remainingFraction: 1), 0)
        XCTAssertEqual(AntigravityQuotaMapper.usedPercent(remainingFraction: 0), 100)
        XCTAssertEqual(AntigravityQuotaMapper.usedPercent(remainingFraction: 0.25), 75)
    }

    func testOutOfRangeFractionsAreClamped() {
        XCTAssertEqual(AntigravityQuotaMapper.usedPercent(remainingFraction: 1.5), 0)
        XCTAssertEqual(AntigravityQuotaMapper.usedPercent(remainingFraction: -0.5), 100)
    }

    func testEachWindowKeepsItsOwnReset() throws {
        let windows = try snapshot().buckets.flatMap(\.windows)
        XCTAssertEqual(windows[0].resetsAt, DateUtils.parseISO8601("2026-08-13T23:30:37Z"))
        XCTAssertEqual(windows[1].resetsAt, DateUtils.parseISO8601("2026-08-20T18:30:37Z"))
    }

    func testPlanIsCarriedThrough() throws {
        XCTAssertEqual(try snapshot().plan, "Google AI Pro")
        XCTAssertEqual(try snapshot().provenance.confidence, .exact)
    }

    /// Antigravity meters cost proportionally, not tokens or requests, so no
    /// amount is attached — and therefore no denominator can be invented.
    func testNoAmountIsFabricated() throws {
        for window in try snapshot().buckets.flatMap(\.windows) {
            XCTAssertNil(window.amount)
        }
    }

    /// `tokens n/a` is the right disclosure for a provider that *is* token
    /// metered but reported no counts. Antigravity has no token concept, so
    /// that text would name a unit that was never missing.
    func testNoTokenDisclosureForANonTokenProvider() throws {
        let slots = QuotaProjection.chips(from: try snapshot()).map(\.amountSlot)
        XCTAssertEqual(slots, [.empty, .empty])
    }

    /// The providers that *are* token metered must keep the disclosure.
    func testTokenMeteredProvidersKeepTheirDisclosure() {
        let slot = TokenUsageAvailability.amountSlot(
            tokenUsage: .notTokenBased,
            unit: .percent,
            used: 0,
            total: 0,
            provider: .claude
        )
        XCTAssertEqual(slot, .unavailable(text: TokenUsageAvailability.compactUnavailableText))
    }

    func testWindowsAreLabelledByDurationNotByPosition() throws {
        let labels = QuotaProjection.chips(from: try snapshot()).map(\.windowLabel)
        XCTAssertEqual(labels, ["5h", "7d"])
        XCTAssertFalse(labels.contains { $0.hasPrefix("Window ") })
    }

    /// No Gemini pool, or no quota at all, must read as Unavailable — never 0%.
    func testEmptySummaryIsUnavailable() throws {
        let response = try JSONDecoder().decode(
            AntigravityQuotaSummaryResponse.self,
            from: Data("{\"response\":{\"groups\":[]}}".utf8)
        )
        let snapshot = AntigravityQuotaMapper.snapshot(
            from: response,
            plan: nil,
            observedAt: now
        )
        XCTAssertEqual(snapshot.provenance.confidence, .unavailable)
        XCTAssertFalse(snapshot.isAvailable)
    }

    func testPlanComesFromTheGoogleTierNotTheCodeiumPlanName() throws {
        let status = try JSONDecoder().decode(
            AntigravityUserStatusResponse.self,
            from: Data("""
            {"userStatus":{"name":"A Person","email":"person@example.com",
             "planStatus":{"planInfo":{"planName":"Pro"}},
             "userTier":{"id":"g1-pro-tier","description":"Google AI Pro"}}}
            """.utf8)
        )
        XCTAssertEqual(
            AntigravityQuotaMapper.planName(from: status.userStatus),
            "Google AI Pro"
        )
        // Identity must not survive the decode.
        let dumped = String(describing: status)
        XCTAssertFalse(dumped.contains("A Person"))
        XCTAssertFalse(dumped.contains("person@example.com"))
    }

    func testIdentityIsNotDecoded() {
        XCTAssertEqual(AntigravityUserStatus.allowedKeys, ["userTier"])
    }

    // MARK: - Discovery

    func testProcessDiscoveryFindsThePIDAndToken() throws {
        let listing = """
        501 /usr/libexec/other --csrf_token nope
        60832 /Applications/Antigravity.app/Contents/Resources/bin/language_server --standalone --https_server_port 0 --csrf_token d599b6fa
        """
        let process = try XCTUnwrap(AntigravityLocalService.parseProcess(listing))
        XCTAssertEqual(process.pid, 60832)
        XCTAssertEqual(process.csrfToken, "d599b6fa")
    }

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
        language_ 60832 Shikhar    7u  IPv4  0xabcd      0t0  TCP 127.0.0.1:50252 (LISTEN)
        language_ 60832 Shikhar    8u  IPv4  0xdcba      0t0  TCP 127.0.0.1:50253 (LISTEN)
        """
        XCTAssertEqual(AntigravityLocalService.parsePorts(lsof), [50252, 50253])
    }

    func testEndpointDiscoveryPairsEveryPortWithTheToken() {
        let service = AntigravityLocalService(
            processList: {
                "1 /Applications/Antigravity.app/Contents/Resources/bin/language_server --csrf_token tok"
            },
            listeningPorts: { _ in "TCP 127.0.0.1:50252 (LISTEN)\nTCP 127.0.0.1:50253 (LISTEN)" }
        )
        XCTAssertEqual(service.discoverEndpoints().map(\.port), [50252, 50253])
    }

    func testNoEndpointsWhenAntigravityIsNotRunning() {
        let service = AntigravityLocalService(processList: { "" }, listeningPorts: { _ in "" })
        XCTAssertTrue(service.discoverEndpoints().isEmpty)
    }

    func testRPCPathsMatchTheVerifiedEndpoints() {
        XCTAssertEqual(
            AntigravityLocalService.quotaSummaryPath,
            "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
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
