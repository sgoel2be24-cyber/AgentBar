import XCTest
@testable import AgentBar

final class CodexAppServerMapperTests: XCTestCase {
    private let observedAt = Date(timeIntervalSince1970: 1_786_295_000)

    func testWireCodecDecodesResponseAndNotification() throws {
        let response = try CodexWireCodec.decodeMessage(from: Data(#"{"id":7,"result":{"ok":true}}"#.utf8))
        XCTAssertEqual(response.id?.integerValue, 7)
        XCTAssertEqual(response.result, .object(["ok": .bool(true)]))

        let notification = try CodexWireCodec.decodeMessage(
            from: Data(#"{"method":"thread/status/changed","params":{"threadId":"abc"}}"#.utf8)
        )
        XCTAssertEqual(notification.method, "thread/status/changed")
        XCTAssertNil(notification.id)
    }

    func testQuotaMappingPreservesProviderBucketsAndExactProvenance() throws {
        let result = try decodeRateLimits(
            #"""
            {
              "rateLimits":{"limitId":"codex","primary":{"usedPercent":29,"windowDurationMins":10080,"resetsAt":1786832288},"secondary":null,"credits":{"hasCredits":false,"unlimited":false,"balance":"0"},"individualLimit":null,"spendControlReached":false,"planType":"plus","rateLimitReachedType":null},
              "rateLimitsByLimitId":{
                "codex":{"limitId":"codex","limitName":null,"primary":{"usedPercent":29,"windowDurationMins":10080,"resetsAt":1786832288},"secondary":null,"credits":{"hasCredits":false,"unlimited":false,"balance":"0"},"individualLimit":null,"spendControlReached":false,"planType":"plus","rateLimitReachedType":null},
                "codex_team":{"limitId":"codex_team","limitName":"Team","primary":{"usedPercent":42,"windowDurationMins":60,"resetsAt":1786835888},"secondary":null,"credits":null,"individualLimit":{"limit":"250.00","used":"10.00","remainingPercent":96,"resetsAt":1786835888},"spendControlReached":false,"planType":"plus","rateLimitReachedType":null}
              },
              "rateLimitResetCredits":{"availableCount":2,"credits":[]}
            }
            """#
        )

        let snapshot = CodexAppServerMapper.quotaSnapshot(from: result, observedAt: observedAt)

        XCTAssertEqual(snapshot.provider, .codex)
        XCTAssertEqual(snapshot.buckets.map(\.id), ["codex", "codex_team"])
        XCTAssertEqual(snapshot.buckets[0].primary?.usedPercent, 29)
        XCTAssertEqual(snapshot.buckets[0].primary?.durationMinutes, 10_080)
        XCTAssertEqual(snapshot.buckets[1].displayName, "Team")
        XCTAssertEqual(snapshot.buckets[1].individualLimit?.limitAmount, "250.00")
        XCTAssertEqual(snapshot.plan, "Plus")
        XCTAssertEqual(snapshot.credits?.balance, "0")
        XCTAssertEqual(snapshot.resetCredits?.available, 2)
        XCTAssertEqual(snapshot.provenance.confidence, .exact)
        XCTAssertEqual(snapshot.provenance.integration, .codexAppServer)
    }

    func testQuotaMappingClampsMalformedPercentWithoutInventingAmounts() throws {
        let result = try decodeRateLimits(
            #"{"rateLimits":{"limitId":"codex","primary":{"usedPercent":140,"windowDurationMins":15,"resetsAt":null},"secondary":{"usedPercent":-4,"windowDurationMins":60,"resetsAt":null},"credits":null,"individualLimit":null,"spendControlReached":null,"planType":null,"rateLimitReachedType":null},"rateLimitsByLimitId":null,"rateLimitResetCredits":null}"#
        )

        let snapshot = CodexAppServerMapper.quotaSnapshot(
            from: result,
            observedAt: observedAt,
            allowance: nil
        )
        XCTAssertEqual(snapshot.buckets[0].primary?.usedPercent, 100)
        XCTAssertEqual(snapshot.buckets[0].secondary?.usedPercent, 0)
        XCTAssertNil(
            snapshot.buckets[0].primary?.amount,
            "With no plan allowance there is nothing to estimate against."
        )
        XCTAssertNil(snapshot.plan)
    }

    /// Codex reports percentages only, so any token pair is the reported
    /// percentage applied to the plan allowance — and it must say so.
    func testQuotaMappingMarksPlanDerivedTokenAmountsAsEstimates() throws {
        let result = try decodeRateLimits(
            #"{"rateLimits":{"limitId":"codex","primary":{"usedPercent":50,"windowDurationMins":300,"resetsAt":null},"secondary":{"usedPercent":92,"windowDurationMins":10080,"resetsAt":null},"credits":null,"individualLimit":null,"spendControlReached":null,"planType":"plus","rateLimitReachedType":null},"rateLimitsByLimitId":null,"rateLimitResetCredits":null}"#
        )

        let allowance = try XCTUnwrap(CodexTokenAllowance(plan: .plus))
        let snapshot = CodexAppServerMapper.quotaSnapshot(
            from: result,
            observedAt: observedAt,
            allowance: allowance
        )

        let primary = try XCTUnwrap(snapshot.buckets[0].primary?.amount)
        XCTAssertEqual(primary.unit, .tokens)
        XCTAssertEqual(primary.provenance, .planEstimate)
        XCTAssertEqual(primary.total, CodexPlan.plus.fiveHourTokenLimit)
        XCTAssertEqual(primary.used, CodexPlan.plus.fiveHourTokenLimit * 0.5)

        let secondary = try XCTUnwrap(snapshot.buckets[0].secondary?.amount)
        XCTAssertEqual(secondary.total, CodexPlan.plus.weeklyTokenLimit)
        XCTAssertEqual(secondary.provenance, .planEstimate)

        // The percentages Codex actually reported are untouched.
        XCTAssertEqual(snapshot.buckets[0].primary?.usedPercent, 50)
        XCTAssertEqual(snapshot.buckets[0].secondary?.usedPercent, 92)

        for chip in QuotaProjection.chips(from: snapshot) {
            XCTAssertFalse(chip.tokenUsage.isExact, "Codex never reports exact tokens.")
            XCTAssertTrue(chip.tokenUsage.isEstimated)
            XCTAssertNotNil(chip.tokenUsage.estimateBadge)
        }
    }

    func testQuotaMappingResolvesTheAllowanceFromTheConfiguredPlan() throws {
        let result = try decodeRateLimits(
            #"{"rateLimits":{"limitId":"codex","primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":null},"secondary":null,"credits":null,"individualLimit":null,"spendControlReached":null,"planType":null,"rateLimitReachedType":null},"rateLimitsByLimitId":null,"rateLimitResetCredits":null}"#
        )
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "mapper-\(UUID().uuidString)"))
        defaults.set(CodexPlan.pro.rawValue, forKey: "codexPlan")

        let snapshot = CodexAppServerMapper.quotaSnapshot(
            from: result,
            observedAt: observedAt,
            defaults: defaults
        )

        XCTAssertEqual(
            snapshot.buckets[0].primary?.amount?.total,
            CodexPlan.pro.fiveHourTokenLimit
        )
    }

    func testQuotaMappingAddsNoAmountsWhenNoPlanConfiguresAnAllowance() throws {
        let result = try decodeRateLimits(
            #"{"rateLimits":{"limitId":"codex","primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":null},"secondary":null,"credits":null,"individualLimit":null,"spendControlReached":null,"planType":null,"rateLimitReachedType":null},"rateLimitsByLimitId":null,"rateLimitResetCredits":null}"#
        )
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "mapper-\(UUID().uuidString)"))
        defaults.set(CodexPlan.custom.rawValue, forKey: "codexPlan")

        let snapshot = CodexAppServerMapper.quotaSnapshot(
            from: result,
            observedAt: observedAt,
            defaults: defaults
        )

        XCTAssertNil(snapshot.buckets[0].primary?.amount)
        XCTAssertEqual(
            QuotaProjection.chips(from: snapshot).first?.amountSlot,
            .unavailable(text: "tokens n/a")
        )
    }

    func testThreadMappingNeverUsesPromptPreviewOrGuessesModel() throws {
        let result = try decodeThreads(
            #"{"data":[{"id":"thread-1","parentThreadId":null,"name":null,"preview":"SECRET USER PROMPT","createdAt":1786200000,"updatedAt":1786290000,"cwd":"/Users/shikhar/dev/AgentBar","cliVersion":"0.147.0-alpha.6.5","source":"vscode","status":{"type":"notLoaded"}}],"nextCursor":null}"#
        )

        let session = CodexAppServerMapper.session(from: result.data[0], observedAt: observedAt)
        XCTAssertEqual(session.displayName, "Codex thread")
        XCTAssertFalse(session.displayName.contains("SECRET"))
        XCTAssertEqual(session.projectName, "AgentBar")
        XCTAssertEqual(session.harness, .codexDesktop)
        XCTAssertEqual(session.state, .inactive)
        XCTAssertEqual(session.source.confidence, .stale)
        XCTAssertNil(session.model)
        XCTAssertEqual(session.harnessModelLabel, "Codex Desktop · Model unavailable")
    }

    func testActiveFlagsMapToAttentionStates() throws {
        let result = try decodeThreads(
            #"""
            {"data":[
              {"id":"approval","parentThreadId":null,"name":"Approval","preview":"x","createdAt":1,"updatedAt":2,"cwd":"/tmp/a","cliVersion":"0.146.0","source":"cli","status":{"type":"active","activeFlags":["waitingOnApproval"]}},
              {"id":"input","parentThreadId":"approval","name":"Input","preview":"y","createdAt":1,"updatedAt":3,"cwd":"/tmp/a","cliVersion":"0.146.0","source":{"subAgent":"threadSpawn"},"status":{"type":"active","activeFlags":["waitingOnUserInput"]}},
              {"id":"working","parentThreadId":null,"name":"Working","preview":"z","createdAt":1,"updatedAt":4,"cwd":"/tmp/a","cliVersion":"0.146.0","source":"appServer","status":{"type":"active","activeFlags":[]}}
            ],"nextCursor":null}
            """#
        )

        let sessions = result.data.map { CodexAppServerMapper.session(from: $0, observedAt: observedAt) }
        XCTAssertEqual(sessions.map(\.state), [.waitingPermission, .waitingInput, .working])
        XCTAssertEqual(sessions[1].parentID, SessionID("approval"))
        XCTAssertEqual(sessions[2].harness, .codexAppServer)
    }

    func testHealthExplainsVersionMismatchAndReadOnlyBoundary() throws {
        let threads = try decodeThreads(
            #"{"data":[{"id":"thread-1","parentThreadId":null,"name":"Task","preview":"x","createdAt":1,"updatedAt":2,"cwd":"/tmp/a","cliVersion":"0.147.0-alpha.6.5","source":"vscode","status":{"type":"notLoaded"}}],"nextCursor":null}"#
        ).data
        let initialize = CodexInitializeResult(
            userAgent: "Codex Desktop/0.146.0 (Mac OS 26.6.1; arm64) dumb (agentbar_macos; 0.1.0)",
            codexHome: "/Users/shikhar/.codex"
        )

        let health = CodexAppServerMapper.health(
            binaryURL: URL(fileURLWithPath: "/Users/shikhar/.local/bin/codex"),
            initializeResult: initialize,
            threads: threads,
            observedAt: observedAt
        )

        XCTAssertEqual(health.harness, .codexAppServer)
        XCTAssertEqual(health.trust, .notRequired)
        XCTAssertTrue(health.capabilities.contains(.readsExactQuota))
        XCTAssertFalse(health.capabilities.contains(.observesModelIdentity))
        XCTAssertFalse(health.status.isHealthy)
        XCTAssertTrue(health.diagnostics.contains { $0.contains("does not install hooks") })
        XCTAssertTrue(health.diagnostics.contains { $0.contains("0.147.0-alpha.6.5") })
    }

    func testRuntimeVersionParsesSelectedAppServerBuild() {
        XCTAssertEqual(
            CodexRuntimeDiscovery.version(
                from: "Codex Desktop/0.146.0 (Mac OS 26.6.1; arm64) dumb (agentbar_macos; 0.1.0)"
            ),
            "0.146.0"
        )
    }

    private func decodeRateLimits(_ json: String) throws -> CodexRateLimitsResult {
        try JSONDecoder().decode(CodexRateLimitsResult.self, from: Data(json.utf8))
    }

    private func decodeThreads(_ json: String) throws -> CodexThreadListResult {
        try JSONDecoder().decode(CodexThreadListResult.self, from: Data(json.utf8))
    }
}
