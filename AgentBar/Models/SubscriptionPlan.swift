import Foundation

enum CodexPlan: String, CaseIterable, Codable, Sendable {
    case plus = "Plus"
    case pro = "Pro"
    case custom = "Custom"

    var fiveHourTokenLimit: Double {
        switch self {
        case .plus: return 1_000_000
        case .pro: return 10_000_000
        case .custom: return 0
        }
    }

    var weeklyTokenLimit: Double {
        switch self {
        case .plus: return 10_000_000
        case .pro: return 100_000_000
        case .custom: return 0
        }
    }
}

/// The token allowance AgentBar applies to a Codex percentage window.
///
/// Codex reports `used_percent` and never a token count, so this is the only
/// denominator available. It is a **plan estimate**: everything derived from it
/// reaches the UI through ``TokenUsageDisplay/estimated(used:total:basis:)`` and
/// is always rendered beside a visible `est.` badge.
struct CodexTokenAllowance: Hashable, Sendable {
    let fiveHourTokens: Double
    let weeklyTokens: Double

    init?(plan: CodexPlan) {
        // `Custom` configures no numbers, so there is no defensible denominator.
        guard plan.fiveHourTokenLimit > 0, plan.weeklyTokenLimit > 0 else { return nil }
        self.fiveHourTokens = plan.fiveHourTokenLimit
        self.weeklyTokens = plan.weeklyTokenLimit
    }

    /// Prefers the plan the account itself reported, then the plan the user
    /// selected in Settings, and otherwise supplies nothing at all.
    static func resolve(
        reportedPlanName: String?,
        defaults: UserDefaults = .standard
    ) -> CodexTokenAllowance? {
        if let reportedPlanName,
           let reported = CodexPlan(rawValue: reportedPlanName),
           let allowance = CodexTokenAllowance(plan: reported) {
            return allowance
        }
        guard let stored = defaults.string(forKey: "codexPlan"),
              let configured = CodexPlan(rawValue: stored) else {
            return nil
        }
        return CodexTokenAllowance(plan: configured)
    }

    /// Codex reports the window length explicitly; anything a day or longer is
    /// the weekly bucket. A window with no reported length gets no allowance
    /// rather than being guessed into one.
    func tokens(forWindowMinutes minutes: Int64?) -> Double? {
        guard let minutes, minutes > 0 else { return nil }
        return minutes >= 1_440 ? weeklyTokens : fiveHourTokens
    }
}

enum ClaudePlan: String, CaseIterable, Codable, Sendable {
    case free = "Free"
    case pro = "Pro"
    case max5x = "Max 5x"
    case max20x = "Max 20x"
    case team = "Team"
}

enum CopilotPlan: String, CaseIterable, Codable, Sendable {
    case free = "Free"
    case pro = "Pro"
    case proPlus = "Pro+"
    case business = "Business"
    case enterprise = "Enterprise"
    case custom = "Custom"
}

enum CursorPlan: String, CaseIterable, Codable, Sendable {
    case free = "Free"
    case start = "Start plan"
    case pro = "Pro"
    case proPlus = "Pro+"
    case ultra = "Ultra"
    case teams = "Teams"
    case custom = "Custom"

    /// Approximate monthly premium request estimate (varies by model).
    /// Claude Sonnet ~225, GPT-5 ~500, Gemini ~550 per $20.
    ///
    /// This is only a fallback for a provider that cannot reach the account
    /// endpoint. `usage-summary` reports the real allowance, so a plan with no
    /// defensible published figure returns `0`, which renders as "no total"
    /// rather than as an invented one.
    var monthlyRequestEstimate: Double {
        switch self {
        case .free: return 50
        case .pro: return 500
        case .proPlus: return 1500
        case .ultra: return 5000
        case .teams: return 1000
        // The account endpoint reports the Start plan allowance exactly; there
        // is no published figure worth hard-coding beside it.
        case .start, .custom: return 0
        }
    }

    /// Maps the `membershipType` Cursor reports for the account onto the plan
    /// AgentBar displays.
    ///
    /// `express` is the internal identifier for the plan Cursor sells in India
    /// as **Start plan** (verified against `/api/auth/stripe` and
    /// `/api/usage-summary` on 2026-08-10). An unrecognised membership returns
    /// `nil` rather than defaulting to Pro, so an unknown plan can never be
    /// displayed as a plan the user is not on.
    static func fromMembershipType(_ membershipType: String?) -> CursorPlan? {
        guard let normalized = membershipType?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            !normalized.isEmpty else {
            return nil
        }
        switch normalized {
        case "express": return .start
        case "free", "free_trial": return .free
        case "pro": return .pro
        case "pro_plus", "pro-plus", "proplus": return .proPlus
        case "ultra": return .ultra
        case "team", "teams", "business", "enterprise": return .teams
        default: return nil
        }
    }

    static func migrateLegacyRawValue(_ rawValue: String) -> String {
        switch rawValue {
        case "Business":
            return CursorPlan.teams.rawValue
        default:
            return rawValue
        }
    }

    static func resolveAndMigrateStoredPlan(in defaults: UserDefaults = .standard) -> CursorPlan {
        let storedRawValue = defaults.string(forKey: "cursorPlan") ?? CursorPlan.pro.rawValue
        let migratedRawValue = migrateLegacyRawValue(storedRawValue)

        if migratedRawValue != storedRawValue {
            defaults.set(migratedRawValue, forKey: "cursorPlan")
        }

        if let resolvedPlan = CursorPlan(rawValue: migratedRawValue) {
            return resolvedPlan
        }

        defaults.set(CursorPlan.pro.rawValue, forKey: "cursorPlan")
        return .pro
    }
}
