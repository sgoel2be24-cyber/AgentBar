import Foundation

/// Turns Antigravity's `GetUserStatus` response into a provider quota snapshot.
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

    /// One window per metered family, built from the models that share it.
    ///
    /// The worst case in a family wins: if any model in the pool reports less
    /// remaining, that is the number that matters to the user. In practice every
    /// model in a family reported the same fraction, so this only guards against
    /// Antigravity splitting a pool later.
    static func windows(
        from configs: [AntigravityModelConfig]
    ) -> [(family: AntigravityModelFamily, window: QuotaWindow)] {
        var byFamily: [AntigravityModelFamily: (remaining: Double, reset: Date?)] = [:]

        for config in configs {
            guard let modelID = config.modelId,
                  let quota = config.quotaInfo,
                  let remaining = quota.remainingFraction else { continue }
            let family = AntigravityModelFamily.family(forModelID: modelID)
            let reset = quota.resetDate
            if let existing = byFamily[family] {
                byFamily[family] = (
                    min(existing.remaining, remaining),
                    // The soonest reset in the pool is the one that applies.
                    [existing.reset, reset].compactMap { $0 }.min()
                )
            } else {
                byFamily[family] = (remaining, reset)
            }
        }

        return AntigravityModelFamily.allCases.compactMap { family in
            guard let entry = byFamily[family] else { return nil }
            return (
                family,
                QuotaWindow(
                    usedPercent: usedPercent(remainingFraction: entry.remaining),
                    durationMinutes: nil,
                    resetsAt: entry.reset,
                    // Antigravity reports a fraction and a reset, never a token
                    // or request count, so the window carries no amount rather
                    // than a derived one.
                    amount: nil
                )
            )
        }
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

    static func snapshot(
        from response: AntigravityUserStatusResponse,
        observedAt: Date
    ) -> ProviderQuotaSnapshot {
        let configs = response.userStatus?.cascadeModelConfigData?.clientModelConfigs ?? []
        let windows = windows(from: configs)

        guard !windows.isEmpty else {
            return .unavailable(
                provider: .antigravity,
                integration: .antigravityLocalService,
                observedAt: observedAt
            )
        }

        let buckets = windows.map { family, window in
            QuotaBucket(
                id: family.bucketID,
                displayName: family.displayName,
                primary: window
            )
        }

        return ProviderQuotaSnapshot(
            provider: .antigravity,
            buckets: buckets,
            plan: planName(from: response.userStatus),
            provenance: QuotaProvenance(
                confidence: .exact,
                integration: .antigravityLocalService
            ),
            observedAt: observedAt
        )
    }
}
