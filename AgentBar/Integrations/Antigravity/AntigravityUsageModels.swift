import Foundation

/// Response models for Antigravity's local `GetUserStatus` RPC.
///
/// # Privacy boundary
///
/// The real response carries the signed-in user's `name` and `email` at the top
/// level of `userStatus`. **Neither is decoded here.** As with the Cursor and
/// Buzz integrations the boundary is structural: these types declare only the
/// quota fields, and `Decodable` discards everything else. ``allowedKeys``
/// exists so a test can assert the allowlist has not grown to include identity.
///
/// Endpoint verified on 2026-08-14 against Antigravity 2.8.0:
/// `POST https://127.0.0.1:<port>/exa.language_server_pb.LanguageServerService/GetUserStatus`
/// with `x-codeium-csrf-token`. It reports `quotaInfo.remainingFraction` and
/// `quotaInfo.resetTime` per model — both provider-reported, so nothing here is
/// estimated.
struct AntigravityUserStatusResponse: Decodable, Sendable {
    let userStatus: AntigravityUserStatus?
}

struct AntigravityUserStatus: Decodable, Sendable {
    let userTier: AntigravityUserTier?

    enum CodingKeys: String, CodingKey {
        case userTier
    }

    /// Everything this type will read from `userStatus`. Deliberately excludes
    /// `name`, `email`, and `planStatus`.
    static let allowedKeys: Set<String> = Set(CodingKeys.allCases.map(\.rawValue))
}

extension AntigravityUserStatus.CodingKeys: CaseIterable {}

struct AntigravityUserTier: Decodable, Sendable {
    /// `g1-pro-tier`.
    let id: String?
    /// The human plan name — `Google AI Pro`. Deliberately preferred over
    /// `planStatus.planInfo.planName`, which reports the Codeium-lineage
    /// `Pro` rather than the Google plan the user actually holds.
    let description: String?

    init(id: String? = nil, description: String? = nil) {
        self.id = id
        self.description = description
    }
}

// MARK: - RetrieveUserQuotaSummary

/// Response of `RetrieveUserQuotaSummary`, the RPC Antigravity's own usage panel
/// reads. Verified on 2026-08-14.
///
/// Unlike `GetUserStatus` — which reports a single fraction per model — this
/// gives the real per-window split: each group carries a `weekly` and a `5h`
/// bucket with its own `remainingFraction` and `resetTime`.
struct AntigravityQuotaSummaryResponse: Decodable, Sendable {
    let response: AntigravityQuotaSummary?
}

struct AntigravityQuotaSummary: Decodable, Sendable {
    let groups: [AntigravityQuotaGroup]?

    init(groups: [AntigravityQuotaGroup]? = nil) { self.groups = groups }
}

struct AntigravityQuotaGroup: Decodable, Sendable {
    /// `Gemini Models` / `Claude and GPT models`.
    let displayName: String?
    let buckets: [AntigravityQuotaBucket]?

    init(displayName: String? = nil, buckets: [AntigravityQuotaBucket]? = nil) {
        self.displayName = displayName
        self.buckets = buckets
    }

    /// The Gemini pool is the one AgentBar shows; the third-party pool is the
    /// user's other editors and is deliberately not surfaced here.
    var isGemini: Bool {
        (displayName ?? "").lowercased().contains("gemini")
    }
}

struct AntigravityQuotaBucket: Decodable, Sendable {
    /// `gemini-weekly`, `gemini-5h`, …
    let bucketId: String?
    /// `weekly` or `5h`.
    let window: String?
    let remainingFraction: Double?
    let resetTime: String?

    init(
        bucketId: String? = nil,
        window: String? = nil,
        remainingFraction: Double? = nil,
        resetTime: String? = nil
    ) {
        self.bucketId = bucketId
        self.window = window
        self.remainingFraction = remainingFraction
        self.resetTime = resetTime
    }

    var resetDate: Date? { resetTime.flatMap(DateUtils.parseISO8601) }

    /// Mapped onto the durations AgentBar already labels, so these rows read
    /// `5h` and `7d` exactly like every other provider's.
    var durationMinutes: Int64? {
        switch window?.lowercased() {
        case "5h": return 300
        case "weekly": return 7 * 24 * 60
        default: return nil
        }
    }

    /// `5h` sorts above `weekly`, matching the other multi-window providers.
    var sortOrder: Int {
        window?.lowercased() == "5h" ? 0 : 1
    }
}
