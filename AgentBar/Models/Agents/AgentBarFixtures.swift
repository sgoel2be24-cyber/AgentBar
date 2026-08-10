#if DEBUG
import Foundation

/// Deterministic sample data for previews, snapshot-style tests, and the Debug
/// popover. Nothing here touches a provider, a socket, or a configuration file.
///
/// Every state the popover can render has a fixture, so each one is reviewable
/// before a live adapter exists.
enum AgentBarFixtures {
    /// Fixed anchor so tests do not depend on wall-clock time.
    static let referenceDate = Date(timeIntervalSince1970: 1_775_000_000)

    static func state(now: Date = referenceDate) -> AgentBarState {
        var state = AgentBarState()
        for session in sessions(now: now) {
            state.sessions[session.id] = session
        }
        for request in requests(now: now) {
            state.requests[request.id] = request
        }
        for snapshot in quotaSnapshots(now: now) {
            state.quota[snapshot.provider] = snapshot
        }
        for health in integrations(now: now) {
            state.health[health.integration] = health
        }
        return state
    }

    // MARK: - Sessions

    static func sessions(now: Date = referenceDate) -> [AgentSession] {
        [
            session(
                id: "codex-agentbar",
                provider: .codex,
                harness: .codexCLI,
                name: "Quota projection seam",
                project: "AgentBar",
                model: model(
                    identifier: "gpt-5.6",
                    displayName: "gpt-5.6",
                    variant: "xhigh",
                    provenance: .hookEvent,
                    at: now
                ),
                state: .working,
                activity: "Editing QuotaProjection.swift",
                startedAt: now.addingTimeInterval(-12 * 60),
                updatedAt: now.addingTimeInterval(-4),
                integration: .codexHooks,
                confidence: .exact
            ),
            session(
                id: "claude-main",
                provider: .claude,
                harness: .claudeCode,
                name: "Popover fixtures",
                project: "AgentBar",
                model: model(
                    identifier: "claude-opus-4-1",
                    displayName: "Opus 4.1",
                    variant: nil,
                    provenance: .statusLine,
                    at: now
                ),
                state: .working,
                activity: "Running xcodebuild test",
                startedAt: now.addingTimeInterval(-26 * 60),
                updatedAt: now.addingTimeInterval(-9),
                integration: .claudeHooks,
                confidence: .exact
            ),
            session(
                id: "claude-subagent",
                provider: .claude,
                harness: .claudeCode,
                name: "Reducer test sweep",
                project: "AgentBar",
                parentID: SessionID("claude-main"),
                // No model reported: the row must degrade, not guess.
                model: nil,
                state: .autoApproving,
                activity: "Auto-approving read-only tools",
                startedAt: now.addingTimeInterval(-3 * 60),
                updatedAt: now.addingTimeInterval(-2),
                integration: .claudeHooks,
                confidence: .exact
            ),
            session(
                id: "codex-release-notes",
                provider: .codex,
                harness: .codexDesktop,
                name: "Release notes",
                project: "agentbar-docs",
                model: model(
                    identifier: "gpt-5.6-codex",
                    displayName: "gpt-5.6-codex",
                    variant: "medium",
                    provenance: .appServer,
                    at: now
                ),
                state: .usageLimited,
                activity: nil,
                startedAt: now.addingTimeInterval(-64 * 60),
                updatedAt: now.addingTimeInterval(-5 * 60),
                integration: .codexAppServer,
                confidence: .exact
            ),
            session(
                id: "codex-migration",
                provider: .codex,
                harness: .codexCLI,
                name: "Schema migration",
                project: "ledger-api",
                model: model(
                    identifier: "gpt-5.6",
                    displayName: "gpt-5.6",
                    variant: nil,
                    provenance: .hookEvent,
                    at: now
                ),
                state: .paused,
                activity: nil,
                startedAt: now.addingTimeInterval(-40 * 60),
                updatedAt: now.addingTimeInterval(-11 * 60),
                integration: .codexHooks,
                confidence: .stale
            ),
            session(
                id: "codex-budget",
                provider: .codex,
                harness: .codexCLI,
                name: "Nightly refactor goal",
                project: "ledger-api",
                model: nil,
                state: .budgetLimited,
                activity: nil,
                startedAt: now.addingTimeInterval(-3 * 60 * 60),
                updatedAt: now.addingTimeInterval(-18 * 60),
                integration: .codexAppServer,
                confidence: .exact
            ),
            session(
                id: "codex-permission",
                provider: .codex,
                harness: .codexCLI,
                name: "Dependency audit",
                project: "ledger-api",
                model: model(
                    identifier: "gpt-5.6",
                    displayName: "gpt-5.6",
                    variant: "high",
                    provenance: .hookEvent,
                    at: now
                ),
                state: .waitingPermission,
                activity: "Waiting on a command approval",
                startedAt: now.addingTimeInterval(-8 * 60),
                updatedAt: now.addingTimeInterval(-22),
                integration: .codexHooks,
                confidence: .exact
            ),
            session(
                id: "claude-input",
                provider: .claude,
                harness: .claudeCode,
                name: "Docs rewrite",
                project: "agentbar-docs",
                model: model(
                    identifier: "claude-sonnet-4-5",
                    displayName: "Sonnet 4.5",
                    variant: nil,
                    provenance: .hookEvent,
                    at: now
                ),
                state: .waitingInput,
                activity: "Asked a clarifying question",
                startedAt: now.addingTimeInterval(-31 * 60),
                updatedAt: now.addingTimeInterval(-70),
                integration: .claudeHooks,
                confidence: .exact
            ),
            session(
                id: "codex-completed",
                provider: .codex,
                harness: .codexCLI,
                name: "Fixture cleanup",
                project: "AgentBar",
                model: model(
                    identifier: "gpt-5.6",
                    displayName: "gpt-5.6",
                    variant: "low",
                    provenance: .hookEvent,
                    at: now
                ),
                state: .completed,
                activity: nil,
                startedAt: now.addingTimeInterval(-52 * 60),
                updatedAt: now.addingTimeInterval(-6 * 60),
                integration: .codexHooks,
                confidence: .exact
            ),
            session(
                id: "claude-failed",
                provider: .claude,
                harness: .claudeCode,
                name: "Socket smoke test",
                project: "AgentBar",
                model: model(
                    identifier: "claude-opus-4-1",
                    displayName: "Opus 4.1",
                    variant: nil,
                    provenance: .hookEvent,
                    at: now
                ),
                state: .failed,
                activity: nil,
                startedAt: now.addingTimeInterval(-75 * 60),
                updatedAt: now.addingTimeInterval(-19 * 60),
                integration: .claudeHooks,
                confidence: .exact
            ),
            session(
                id: "gemini-inactive",
                provider: .gemini,
                harness: .geminiCLI,
                name: "Changelog draft",
                project: "agentbar-docs",
                model: nil,
                state: .inactive,
                activity: nil,
                startedAt: now.addingTimeInterval(-4 * 60 * 60),
                updatedAt: now.addingTimeInterval(-96 * 60),
                integration: .geminiNotifications,
                confidence: .estimated
            ),
            session(
                id: "codex-disconnected",
                provider: .codex,
                harness: .codexDesktop,
                name: "Desktop thread",
                project: "ledger-api",
                model: nil,
                state: .disconnected,
                activity: nil,
                startedAt: now.addingTimeInterval(-6 * 60 * 60),
                updatedAt: now.addingTimeInterval(-2 * 60 * 60),
                integration: .codexAppServer,
                confidence: .stale
            )
        ]
    }

    // MARK: - Permission requests

    static func requests(now: Date = referenceDate) -> [PermissionRequest] {
        [
            // High risk, urgent countdown, requires a second confirmation.
            PermissionRequest(
                id: RequestID("req-command"),
                sessionID: SessionID("codex-permission"),
                provider: .codex,
                harness: .codexCLI,
                kind: .command,
                title: "Codex wants to run a command",
                summary: "Clear the shared build cache before re-running the audit.",
                commandPreview: "sudo rm -rf /tmp/ledger-build-cache",
                workingDirectory: URL(fileURLWithPath: "/Users/shikhar/dev/ledger-api"),
                projectName: "ledger-api",
                model: model(
                    identifier: "gpt-5.6",
                    displayName: "gpt-5.6",
                    variant: "high",
                    provenance: .hookEvent,
                    at: now
                ),
                providerRisk: RiskAssessment(
                    level: .high,
                    rationale: "Recursive delete outside the workspace",
                    provenance: .providerReported
                ),
                interactionMode: .promptCapable,
                createdAt: now.addingTimeInterval(-98),
                decisionDeadline: now.addingTimeInterval(22)
            ),
            // Low risk, unrated by the provider, plenty of time left.
            PermissionRequest(
                id: RequestID("req-read"),
                sessionID: SessionID("claude-input"),
                provider: .claude,
                harness: .claudeCode,
                kind: .fileRead,
                title: "Claude Code wants to read files",
                summary: "Read docs/AGENTBAR_PRODUCT_ARCHITECTURE.md to answer a question.",
                commandPreview: "Read docs/AGENTBAR_PRODUCT_ARCHITECTURE.md",
                workingDirectory: URL(fileURLWithPath: "/Users/shikhar/dev/agentbar-docs"),
                projectName: "agentbar-docs",
                model: model(
                    identifier: "claude-sonnet-4-5",
                    displayName: "Sonnet 4.5",
                    variant: nil,
                    provenance: .hookEvent,
                    at: now
                ),
                providerRisk: RiskAssessment(
                    level: .low,
                    rationale: "Read-only access inside the workspace",
                    provenance: .providerReported
                ),
                interactionMode: .promptCapable,
                createdAt: now.addingTimeInterval(-14),
                decisionDeadline: now.addingTimeInterval(106)
            ),
            // Delivered but not yet confirmed by the provider.
            PermissionRequest(
                id: RequestID("req-delivered"),
                sessionID: SessionID("codex-agentbar"),
                provider: .codex,
                harness: .codexCLI,
                kind: .network,
                title: "Codex wants network access",
                summary: "Fetch the pinned schema bundle for the installed CLI version.",
                commandPreview: "GET https://schemas.internal/codex/0.146.0",
                projectName: "AgentBar",
                providerRisk: nil,
                interactionMode: .promptCapable,
                createdAt: now.addingTimeInterval(-45),
                decisionDeadline: now.addingTimeInterval(75),
                status: .delivered,
                resolution: DecisionResolution(
                    decision: .allowOnce,
                    deliveredAt: now.addingTimeInterval(-6)
                )
            ),
            // Deadline passed with no decision from AgentBar; headless session,
            // so the provider denies rather than falling back to a prompt.
            PermissionRequest(
                id: RequestID("req-expired"),
                sessionID: SessionID("codex-migration"),
                provider: .codex,
                harness: .codexCLI,
                kind: .fileWrite,
                title: "Codex wants to write files",
                summary: "Apply the generated migration to db/schema.sql.",
                commandPreview: "Write db/schema.sql",
                projectName: "ledger-api",
                providerRisk: RiskAssessment.unrated,
                interactionMode: .headless,
                createdAt: now.addingTimeInterval(-320),
                decisionDeadline: now.addingTimeInterval(-200),
                status: .expired,
                resolution: DecisionResolution(
                    decision: .abstain,
                    deliveredAt: now.addingTimeInterval(-200),
                    note: SessionInteractionMode.headless.noDecisionOutcomeDescription
                )
            ),
            // Answered in the terminal before AgentBar responded.
            PermissionRequest(
                id: RequestID("req-elsewhere"),
                sessionID: SessionID("claude-failed"),
                provider: .claude,
                harness: .claudeCode,
                kind: .tool,
                title: "Claude Code wants to use a tool",
                summary: "Run the repository's socket smoke test helper.",
                commandPreview: "Bash scripts/test.sh --socket",
                projectName: "AgentBar",
                providerRisk: RiskAssessment.unrated,
                interactionMode: .promptCapable,
                createdAt: now.addingTimeInterval(-640),
                decisionDeadline: now.addingTimeInterval(-520),
                status: .resolvedElsewhere,
                resolution: DecisionResolution(
                    decision: .abstain,
                    deliveredAt: now.addingTimeInterval(-560),
                    reconciledAt: now.addingTimeInterval(-555),
                    note: "Answered in the terminal session."
                )
            )
        ]
    }

    // MARK: - Quota

    static func quotaSnapshots(now: Date = referenceDate) -> [ProviderQuotaSnapshot] {
        [
            ProviderQuotaSnapshot(
                provider: .codex,
                buckets: [
                    QuotaBucket(
                        id: "account",
                        displayName: nil,
                        primary: QuotaWindow(
                            usedPercent: 62,
                            durationMinutes: 300,
                            resetsAt: now.addingTimeInterval(2 * 60 * 60 + 14 * 60)
                        ),
                        secondary: QuotaWindow(
                            usedPercent: 41,
                            durationMinutes: 10_080,
                            resetsAt: now.addingTimeInterval(3 * 24 * 60 * 60)
                        )
                    ),
                    QuotaBucket(
                        id: "team",
                        displayName: "Team",
                        primary: QuotaWindow(
                            usedPercent: 88,
                            durationMinutes: 43_200,
                            resetsAt: now.addingTimeInterval(9 * 24 * 60 * 60)
                        ),
                        individualLimit: SpendControlLimit(limitAmount: "250.00", reached: false),
                        reachedType: nil
                    )
                ],
                plan: "Pro",
                credits: CreditSummary(balance: "18.4200", isUnlimited: false),
                spendControlReached: false,
                resetCredits: ResetCreditSummary(available: 2),
                provenance: QuotaProvenance(confidence: .exact, integration: .codexAppServer),
                observedAt: now.addingTimeInterval(-30)
            ),
            ProviderQuotaSnapshot(
                provider: .claude,
                buckets: [
                    QuotaBucket(
                        id: "account",
                        primary: QuotaWindow(
                            usedPercent: 78,
                            durationMinutes: 300,
                            resetsAt: now.addingTimeInterval(51 * 60)
                        )
                    )
                ],
                plan: "Max",
                provenance: QuotaProvenance(confidence: .estimated, integration: .claudeStatusLine),
                observedAt: now.addingTimeInterval(-9 * 60)
            ),
            // No supported source: shown as unavailable rather than as 0%.
            ProviderQuotaSnapshot.unavailable(
                provider: .gemini,
                integration: .geminiNotifications,
                observedAt: now.addingTimeInterval(-40 * 60)
            )
        ]
    }

    // MARK: - Integration health

    static func integrations(now: Date = referenceDate) -> [IntegrationHealth] {
        [
            IntegrationHealth(
                integration: .codexHooks,
                provider: .codex,
                harness: .codexCLI,
                capabilities: [
                    .observesSessions,
                    .observesSubagents,
                    .observesPermissions,
                    .resolvesPermissions,
                    .observesModelIdentity,
                    .supportsAbstention
                ],
                runtime: RuntimeDescriptor(
                    binaryPath: URL(fileURLWithPath: "/Users/shikhar/.local/bin/codex"),
                    version: "0.146.0",
                    configHome: URL(fileURLWithPath: "/Users/shikhar/.codex"),
                    daemonVersion: "0.147.0-alpha.6.5"
                ),
                trust: .trustedActive,
                permissionMode: .ask,
                status: .degraded(reason: "Running daemon is a different build than the pinned CLI"),
                lastEventAt: now.addingTimeInterval(-22),
                diagnostics: ["Pinned CLI 0.146.0; observed daemon 0.147.0-alpha.6.5"]
            ),
            IntegrationHealth(
                integration: .claudeHooks,
                provider: .claude,
                harness: .claudeCode,
                capabilities: [
                    .observesSessions,
                    .observesSubagents,
                    .observesPermissions,
                    .resolvesPermissions,
                    .observesModelIdentity,
                    .reportsAppliedDecision
                ],
                runtime: RuntimeDescriptor(
                    binaryPath: URL(fileURLWithPath: "/Users/shikhar/.local/bin/claude"),
                    version: "2.1.220",
                    configHome: URL(fileURLWithPath: "/Users/shikhar/.claude")
                ),
                trust: .installedUntrusted,
                permissionMode: .ask,
                status: .degraded(reason: "Hook not yet reviewed in /hooks"),
                lastEventAt: now.addingTimeInterval(-70),
                diagnostics: ["Installation completes after the exact hook is reviewed"]
            ),
            IntegrationHealth(
                integration: .geminiNotifications,
                provider: .gemini,
                harness: .geminiCLI,
                capabilities: [.observesSessions, .observesPermissions, .readsEstimatedUsage],
                trust: .notInstalled,
                permissionMode: .unknown,
                status: .unavailable(reason: "Observer-only; cannot grant permissions"),
                lastEventAt: now.addingTimeInterval(-96 * 60)
            )
        ]
    }

    // MARK: - Helpers

    private static func session(
        id: String,
        provider: ProviderID,
        harness: HarnessID,
        name: String,
        project: String?,
        parentID: SessionID? = nil,
        model: ModelIdentity?,
        state: AgentState,
        activity: String?,
        startedAt: Date?,
        updatedAt: Date,
        integration: IntegrationID,
        confidence: DataConfidence
    ) -> AgentSession {
        AgentSession(
            id: SessionID(id),
            provider: provider,
            harness: harness,
            displayName: name,
            projectName: project,
            workingDirectory: project.map { URL(fileURLWithPath: "/Users/shikhar/dev/\($0)") },
            parentID: parentID,
            model: model,
            state: state,
            currentActivity: activity,
            startedAt: startedAt,
            updatedAt: updatedAt,
            source: SourceProvenance(
                confidence: confidence,
                integration: integration,
                observedAt: updatedAt
            )
        )
    }

    private static func model(
        identifier: String,
        displayName: String,
        variant: String?,
        provenance: IdentityProvenance,
        at observedAt: Date
    ) -> ModelIdentity {
        ModelIdentity(
            identifier: identifier,
            displayName: displayName,
            reasoningEffortOrVariant: variant,
            provenance: provenance,
            observedAt: observedAt
        )
    }
}
#endif
