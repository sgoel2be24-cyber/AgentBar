import Foundation

enum CodexAppServerMapper {
    /// Production entry point. Resolves the token allowance from the plan the
    /// account reported, then from the plan configured in Settings.
    static func quotaSnapshot(
        from response: CodexRateLimitsResult,
        observedAt: Date,
        defaults: UserDefaults = .standard
    ) -> ProviderQuotaSnapshot {
        let reportedPlan = (response.rateLimitsByLimitId?["codex"] ?? response.rateLimits)
            .planType
            .map(displayPlan)
        return quotaSnapshot(
            from: response,
            observedAt: observedAt,
            allowance: CodexTokenAllowance.resolve(
                reportedPlanName: reportedPlan,
                defaults: defaults
            )
        )
    }

    /// - Parameter allowance: the plan token allowance applied to the reported
    ///   percentages. `nil` keeps every window a percentage-only window with no
    ///   token pair at all, which is what happens when no plan configures one.
    static func quotaSnapshot(
        from response: CodexRateLimitsResult,
        observedAt: Date,
        allowance: CodexTokenAllowance?
    ) -> ProviderQuotaSnapshot {
        let sourceBuckets: [(String, CodexRateLimitSnapshot)]
        if let byID = response.rateLimitsByLimitId, !byID.isEmpty {
            sourceBuckets = byID.sorted { $0.key < $1.key }
        } else {
            let fallbackID = response.rateLimits.limitId ?? "codex"
            sourceBuckets = [(fallbackID, response.rateLimits)]
        }

        let preferred = sourceBuckets.first { $0.0 == "codex" }?.1
            ?? sourceBuckets.first?.1
        let planName = preferred?.planType.map(displayPlan)
        let resolvedAllowance = allowance

        let buckets = sourceBuckets.map { key, snapshot in
            QuotaBucket(
                id: snapshot.limitId ?? key,
                displayName: normalized(snapshot.limitName),
                primary: snapshot.primary.map { quotaWindow($0, allowance: resolvedAllowance) },
                secondary: snapshot.secondary.map { quotaWindow($0, allowance: resolvedAllowance) },
                individualLimit: snapshot.individualLimit.map { limit in
                    SpendControlLimit(
                        limitAmount: normalized(limit.limit),
                        reached: snapshot.spendControlReached ?? false
                    )
                },
                reachedType: normalized(snapshot.rateLimitReachedType)
            )
        }

        let credits = preferred?.credits.map {
            CreditSummary(balance: $0.balance, isUnlimited: $0.unlimited)
        }
        let spendStates = sourceBuckets.compactMap { $0.1.spendControlReached }
        let spendControlReached: Bool? = spendStates.isEmpty ? nil : spendStates.contains(true)
        let resetCredits = response.rateLimitResetCredits.map {
            ResetCreditSummary(available: max(0, Int(clamping: $0.availableCount)))
        }

        return ProviderQuotaSnapshot(
            provider: .codex,
            buckets: buckets,
            plan: planName,
            credits: credits,
            spendControlReached: spendControlReached,
            resetCredits: resetCredits,
            provenance: QuotaProvenance(confidence: .exact, integration: .codexAppServer),
            observedAt: observedAt
        )
    }

    static func session(from record: CodexThreadRecord, observedAt: Date) -> AgentSession {
        let mappedState = agentState(from: record.status)
        let providerUpdatedAt = Date(timeIntervalSince1970: TimeInterval(record.updatedAt))
        let harness = harness(from: record.source)
        let confidence: DataConfidence = record.status.type == "notLoaded" ? .stale : .exact

        return AgentSession(
            id: SessionID(record.id),
            provider: .codex,
            harness: harness,
            displayName: normalized(record.name) ?? "Codex thread",
            projectName: URL(fileURLWithPath: record.cwd).lastPathComponent,
            workingDirectory: URL(fileURLWithPath: record.cwd),
            parentID: record.parentThreadId.map { SessionID($0) },
            model: nil,
            state: mappedState,
            currentActivity: activity(for: record.status),
            startedAt: Date(timeIntervalSince1970: TimeInterval(record.createdAt)),
            updatedAt: providerUpdatedAt,
            source: SourceProvenance(
                confidence: confidence,
                integration: .codexAppServer,
                observedAt: observedAt
            )
        )
    }

    static func sessionEvents(
        from records: [CodexThreadRecord],
        observedAt: Date
    ) -> [AgentEvent] {
        records.map { record in
            let session = session(from: record, observedAt: observedAt)
            let flags = record.status.activeFlags?.sorted().joined(separator: ",") ?? ""
            return AgentEvent(
                id: EventID(
                    "codex-appserver.session.\(record.id).\(record.updatedAt).\(record.status.type).\(flags)"
                ),
                integration: .codexAppServer,
                occurredAt: session.updatedAt,
                payload: .sessionObserved(session)
            )
        }
    }

    static func health(
        binaryURL: URL,
        initializeResult: CodexInitializeResult,
        threads: [CodexThreadRecord],
        observedAt: Date
    ) -> IntegrationHealth {
        let selectedVersion = CodexRuntimeDiscovery.version(from: initializeResult.userAgent) ?? "unknown"
        let otherVersions = Set(threads.map(\.cliVersion))
            .subtracting([selectedVersion])
            .sorted()
        var diagnostics = [
            "Read-only App Server observer; it does not install hooks or own existing sessions.",
            "A foreign running session may appear inactive until lifecycle hooks are enabled."
        ]
        let status: IntegrationStatus
        if otherVersions.isEmpty {
            status = .healthy
        } else {
            diagnostics.append("Recent threads were created by: \(otherVersions.joined(separator: ", ")).")
            status = .degraded(reason: "Recent threads use a different Codex build")
        }

        return IntegrationHealth(
            integration: .codexAppServer,
            provider: .codex,
            harness: .codexAppServer,
            capabilities: [.observesSessions, .observesSubagents, .readsExactQuota],
            runtime: RuntimeDescriptor(
                binaryPath: binaryURL,
                version: selectedVersion,
                configHome: URL(fileURLWithPath: initializeResult.codexHome)
            ),
            trust: .notRequired,
            permissionMode: .unknown,
            status: status,
            lastEventAt: observedAt,
            diagnostics: diagnostics
        )
    }

    static func unavailableHealth(
        binaryURL: URL?,
        reason: String,
        observedAt: Date
    ) -> IntegrationHealth {
        IntegrationHealth(
            integration: .codexAppServer,
            provider: .codex,
            harness: .codexAppServer,
            capabilities: [.observesSessions, .observesSubagents, .readsExactQuota],
            runtime: binaryURL.map {
                RuntimeDescriptor(binaryPath: $0, version: "unknown")
            },
            trust: .notRequired,
            permissionMode: .unknown,
            status: .unavailable(reason: reason),
            lastEventAt: nil,
            diagnostics: [reason]
        )
    }

    /// The percentage and the reset stay exactly as Codex reported them. The
    /// token amount, when a plan allowance exists, is explicitly marked
    /// `planEstimate` so it can only ever render behind an `est.` badge.
    private static func quotaWindow(
        _ window: CodexRateLimitWindow,
        allowance: CodexTokenAllowance?
    ) -> QuotaWindow {
        let usedPercent = min(max(window.usedPercent, 0), 100)
        let allowanceTokens = allowance?.tokens(forWindowMinutes: window.windowDurationMins)

        return QuotaWindow(
            usedPercent: usedPercent,
            durationMinutes: window.windowDurationMins,
            resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            amount: allowanceTokens.map { total in
                QuotaAmount(
                    used: total * Double(usedPercent) / 100,
                    total: total,
                    unit: .tokens,
                    provenance: .planEstimate
                )
            }
        )
    }

    private static func agentState(from status: CodexThreadStatus) -> AgentState {
        switch status.type {
        case "active":
            let flags = Set(status.activeFlags ?? [])
            if flags.contains("waitingOnApproval") { return .waitingPermission }
            if flags.contains("waitingOnUserInput") { return .waitingInput }
            return .working
        case "systemError": return .failed
        case "idle", "notLoaded": return .inactive
        default: return .disconnected
        }
    }

    private static func activity(for status: CodexThreadStatus) -> String? {
        switch agentState(from: status) {
        case .waitingPermission: "Waiting for approval in the owning Codex client"
        case .waitingInput: "Waiting for input in the owning Codex client"
        case .working: "Working in the selected Codex runtime"
        case .failed: "Codex runtime reported a system error"
        default: nil
        }
    }

    private static func harness(from source: CodexJSONValue) -> HarnessID {
        switch source {
        case .string("vscode"):
            return .codexDesktop
        case .string("appServer"):
            return .codexAppServer
        case .string("cli"), .string("exec"):
            return .codexCLI
        case .object(let value) where value["subAgent"] != nil:
            return .codexCLI
        default:
            return .codexCLI
        }
    }

    private static func displayPlan(_ raw: String) -> String {
        raw.split(separator: "_").map { $0.capitalized }.joined(separator: " ")
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}
