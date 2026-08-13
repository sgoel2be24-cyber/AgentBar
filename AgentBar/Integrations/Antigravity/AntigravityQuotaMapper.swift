import Foundation

/// Turns Antigravity's `RetrieveUserQuotaSummary` response into a provider
/// quota snapshot.
///
/// Pure and deterministic, so every provenance rule is testable without running
/// the editor.
enum AntigravityQuotaMapper {

    /// Antigravity reports how much of the pool is **left**; AgentBar shows how
    /// much is used.
    static func usedPercent(remainingFraction: Double) -> Int {
        let clamped = min(max(remainingFraction, 0), 1)
        return Int(((1 - clamped) * 100).rounded())
    }

    /// Builds the snapshot from the quota-summary RPC.
    ///
    /// Only the Gemini pool is surfaced. The `Claude and GPT models` group
    /// meters third-party models inside Antigravity, which AgentBar already
    /// tracks directly through their own providers — showing it here would be a
    /// second, unrelated number under the same name.
    static func snapshot(
        from response: AntigravityQuotaSummaryResponse,
        plan: String?,
        observedAt: Date
    ) -> ProviderQuotaSnapshot {
        let buckets = (response.response?.groups ?? [])
            .filter(\.isGemini)
            .flatMap { $0.buckets ?? [] }
            .filter { $0.remainingFraction != nil }
            .sorted { $0.sortOrder < $1.sortOrder }

        guard !buckets.isEmpty else {
            return .unavailable(
                provider: .antigravity,
                integration: .antigravityLocalService,
                observedAt: observedAt
            )
        }

        let windows = buckets.map { bucket in
            QuotaWindow(
                usedPercent: usedPercent(remainingFraction: bucket.remainingFraction ?? 1),
                durationMinutes: bucket.durationMinutes,
                resetsAt: bucket.resetDate,
                // Antigravity meters cost proportionally, not tokens or
                // requests, so there is no count to report.
                amount: nil
            )
        }

        return ProviderQuotaSnapshot(
            provider: .antigravity,
            buckets: [
                QuotaBucket(
                    id: "gemini",
                    displayName: nil,
                    primary: windows.first,
                    secondary: windows.count > 1 ? windows[1] : nil
                )
            ],
            plan: plan,
            provenance: QuotaProvenance(
                confidence: .exact,
                integration: .antigravityLocalService
            ),
            observedAt: observedAt
        )
    }

    /// The plan AgentBar displays.
    ///
    /// `userTier.description` is the Google plan the user actually holds
    /// (`Google AI Pro`). It is preferred over `planStatus.planInfo.planName`,
    /// which reports the Codeium-lineage `Pro` and would be misleading.
    static func planName(from status: AntigravityUserStatus?) -> String? {
        guard let description = status?.userTier?.description?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !description.isEmpty else {
            return nil
        }
        return description
    }
}
