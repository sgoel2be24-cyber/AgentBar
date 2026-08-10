import Foundation

/// Turns a Cursor account summary into a provider-shaped quota snapshot.
///
/// Pure and deterministic so every provenance rule below can be asserted in
/// tests without a network call.
///
/// Cursor is the first provider in AgentBar that reports **both** sides of the
/// pair — `used: 13, limit: 2500` — for the window it is describing. That is why
/// its amounts carry ``QuotaAmountProvenance/providerReported`` and render
/// without an `est.` badge, unlike the Codex plan estimate.
enum CursorQuotaMapper {

    /// Cursor's included-usage bucket. `requests` rather than `tokens`: the
    /// endpoint counts request/credit units and never reports a token figure,
    /// so labelling these as tokens would misdescribe them.
    static let bucketID = "included"
    static let bucketDisplayName = "Included usage"

    /// A calendar month expressed in minutes, used only when Cursor reports a
    /// billing cycle whose length AgentBar can measure directly.
    static func windowMinutes(start: Date?, end: Date?) -> Int64? {
        guard let start, let end else { return nil }
        let seconds = end.timeIntervalSince(start)
        guard seconds > 0 else { return nil }
        return Int64((seconds / 60).rounded())
    }

    /// Percent for the window.
    ///
    /// # Why the reported percentage wins over the pair
    ///
    /// Cursor's `totalPercentUsed` does **not** equal `used / limit`. Two live
    /// captures on 2026-08-10, hours apart:
    ///
    /// | `used` | `limit` | `used/limit` | `totalPercentUsed` | Cursor's own UI |
    /// |--------|---------|--------------|--------------------|-----------------|
    /// | 13     | 2500    | 0.52%        | 0.26               | "1%"            |
    /// | 593    | 2500    | 23.72%       | 11.86              | "12%"           |
    ///
    /// The reported percentage is consistently exactly **half** of the ratio,
    /// and Cursor's own interface displays the reported percentage, not the
    /// ratio. `remaining` (1907) does equal `limit - used`, so the pair is
    /// internally coherent — the two figures simply measure against different
    /// denominators, and only Cursor knows why.
    ///
    /// AgentBar therefore reports the provider's percentage verbatim so its
    /// number matches what the user sees in Cursor, and prints the exact pair
    /// beside it. Both are provider-reported; neither is derived from the
    /// other. ``percentExplanation`` discloses this in the row tooltip.
    static func usedPercent(reported: Double?, used: Double, limit: Double) -> Int {
        if let reported, reported.isFinite, reported >= 0 {
            return Int(min(reported, 100).rounded())
        }
        return derivedPercent(used: used, limit: limit)
    }

    /// Fallback for a window where Cursor reported no percentage at all.
    static func derivedPercent(used: Double, limit: Double) -> Int {
        guard limit > 0 else { return 0 }
        let clamped = min(max(used / limit, 0), 1)
        return Int((clamped * 100).rounded())
    }

    /// Shown when the reported percentage and the reported pair disagree, so
    /// the row never looks like an arithmetic mistake on AgentBar's part.
    static func percentExplanation(reported: Double?, used: Double, limit: Double) -> String? {
        guard let reported, limit > 0 else { return nil }
        let derived = used / limit * 100
        guard abs(derived - reported) >= 1 else { return nil }
        return """
        Cursor reports \(Self.format(reported))% used and \(Self.format(used)) \
        of \(Self.format(limit)) separately, and the two do not agree. \
        Both values are shown exactly as Cursor reports them.
        """
    }

    static func format(_ value: Double) -> String {
        value == value.rounded()
            ? String(Int(value))
            : String(format: "%.2f", value)
    }

    static func window(
        from bucket: CursorUsageBucket,
        start: Date?,
        end: Date?
    ) -> QuotaWindow? {
        guard let used = bucket.used else { return nil }
        guard let limit = bucket.usableLimit else {
            // An unlimited or unreported allowance has no denominator. The used
            // count still stands on its own; nothing is invented to divide it by.
            return QuotaWindow(
                usedPercent: 0,
                durationMinutes: windowMinutes(start: start, end: end),
                resetsAt: end,
                amount: QuotaAmount(
                    used: used,
                    total: nil,
                    unit: .requests,
                    provenance: .providerReported
                )
            )
        }
        return QuotaWindow(
            usedPercent: usedPercent(
                reported: bucket.totalPercentUsed,
                used: used,
                limit: limit
            ),
            durationMinutes: windowMinutes(start: start, end: end),
            resetsAt: end,
            amount: QuotaAmount(
                used: used,
                total: limit,
                unit: .requests,
                provenance: .providerReported
            )
        )
    }

    /// Builds the snapshot. Returns an explicitly unavailable snapshot rather
    /// than a zeroed one when Cursor reported no usable bucket, so the row says
    /// `Unavailable` instead of a confident 0%.
    static func snapshot(
        from response: CursorUsageSummaryResponse,
        observedAt: Date
    ) -> ProviderQuotaSnapshot {
        let start = response.billingCycleStart.flatMap(DateUtils.parseISO8601)
        let end = response.billingCycleEnd.flatMap(DateUtils.parseISO8601)
        let scope = response.effectiveUsage

        guard let planBucket = scope?.plan,
              let primary = window(from: planBucket, start: start, end: end) else {
            return .unavailable(
                provider: .cursor,
                integration: .cursorAccount,
                observedAt: observedAt
            )
        }

        // On-demand spend is a separate allowance and is only reported when the
        // user has enabled it. It is never folded into the included window.
        let onDemand = scope?.onDemand
        let secondary: QuotaWindow? = onDemand?.enabled == true
            ? window(from: onDemand!, start: start, end: end)
            : nil

        let bucket = QuotaBucket(
            id: bucketID,
            displayName: bucketDisplayName,
            primary: primary,
            secondary: secondary
        )

        return ProviderQuotaSnapshot(
            provider: .cursor,
            buckets: [bucket],
            plan: planDisplayName(for: response.membershipType),
            credits: response.isUnlimited == true
                ? CreditSummary(balance: nil, isUnlimited: true)
                : nil,
            provenance: QuotaProvenance(
                confidence: .exact,
                integration: .cursorAccount
            ),
            observedAt: observedAt
        )
    }

    /// The plan name AgentBar shows.
    ///
    /// An unrecognised membership is passed through verbatim rather than being
    /// mapped onto a plan the user may not be on. `nil` stays `nil`; the row
    /// simply shows no plan.
    static func planDisplayName(for membershipType: String?) -> String? {
        guard let membershipType,
              !membershipType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        if let plan = CursorPlan.fromMembershipType(membershipType) {
            return plan.rawValue
        }
        return membershipType
    }
}
