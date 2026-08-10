import Foundation

/// Responses from the Cursor account endpoints AgentBar reads.
///
/// Shapes verified against the live account endpoints on 2026-08-10. Two things
/// are worth recording, because both changed how this integration is built:
///
/// 1. `www.cursor.com` now answers every `/api/*` path with a 308 redirect to
///    the apex host, so requests go straight to `cursor.com`.
/// 2. The legacy `/api/usage` endpoint still responds, but only with a stale
///    `gpt-4` bucket whose counters are zero and whose `maxRequestUsage` is
///    `null`. It is no longer a usable source of truth; `/api/usage-summary`
///    is, and it reports the exact used/limit pair for the billing cycle.

// MARK: - /api/usage-summary

struct CursorUsageSummaryResponse: Decodable, Sendable {
    let billingCycleStart: String?
    let billingCycleEnd: String?
    let membershipType: String?
    let limitType: String?
    let isUnlimited: Bool?
    let individualUsage: CursorUsageScope?
    let teamUsage: CursorUsageScope?

    /// The scope that actually governs this account. A team member's limit is
    /// reported under `teamUsage`; an individual's under `individualUsage`.
    var effectiveUsage: CursorUsageScope? {
        if let individualUsage, individualUsage.plan?.enabled == true {
            return individualUsage
        }
        if let teamUsage, teamUsage.plan?.enabled == true {
            return teamUsage
        }
        return individualUsage ?? teamUsage
    }
}

struct CursorUsageScope: Decodable, Sendable {
    let plan: CursorUsageBucket?
    let onDemand: CursorUsageBucket?
}

/// One usage bucket. `used` and `limit` are both reported by Cursor, which is
/// what allows AgentBar to print an exact pair rather than an estimate.
struct CursorUsageBucket: Decodable, Sendable {
    let enabled: Bool?
    let used: Double?
    let limit: Double?
    let remaining: Double?
    let totalPercentUsed: Double?
    let autoPercentUsed: Double?
    let apiPercentUsed: Double?

    /// A limit is only usable as a denominator when it is a positive number.
    /// An unlimited or unreported bucket has none.
    var usableLimit: Double? {
        guard let limit, limit > 0 else { return nil }
        return limit
    }
}

// MARK: - /api/auth/stripe

struct CursorStripeProfileResponse: Decodable, Sendable {
    let membershipType: String?
    let individualMembershipType: String?
    let teamMembershipType: String?
    let subscriptionStatus: String?
    let isTeamMember: Bool?

    /// Prefer the membership that actually governs billing for this account.
    var effectiveMembershipType: String? {
        if isTeamMember == true, let teamMembershipType, !teamMembershipType.isEmpty {
            return teamMembershipType
        }
        if let individualMembershipType, !individualMembershipType.isEmpty {
            return individualMembershipType
        }
        return membershipType
    }
}
