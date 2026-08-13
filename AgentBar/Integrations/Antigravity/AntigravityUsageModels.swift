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
    let cascadeModelConfigData: AntigravityModelConfigData?

    enum CodingKeys: String, CodingKey {
        case userTier
        case cascadeModelConfigData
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

struct AntigravityModelConfigData: Decodable, Sendable {
    let clientModelConfigs: [AntigravityModelConfig]?

    init(clientModelConfigs: [AntigravityModelConfig]? = nil) {
        self.clientModelConfigs = clientModelConfigs
    }
}

struct AntigravityModelConfig: Decodable, Sendable {
    let modelId: String?
    let quotaInfo: AntigravityQuotaInfo?

    init(modelId: String? = nil, quotaInfo: AntigravityQuotaInfo? = nil) {
        self.modelId = modelId
        self.quotaInfo = quotaInfo
    }
}

/// The only two fields Antigravity reports for a quota. There is no token or
/// request count, so AgentBar shows a percentage and a reset and invents no
/// denominator.
struct AntigravityQuotaInfo: Decodable, Sendable {
    let remainingFraction: Double?
    let resetTime: String?

    init(remainingFraction: Double? = nil, resetTime: String? = nil) {
        self.remainingFraction = remainingFraction
        self.resetTime = resetTime
    }

    var resetDate: Date? {
        resetTime.flatMap(DateUtils.parseISO8601)
    }
}

/// Antigravity meters two pools, which is exactly how its own usage panel
/// groups them: "Gemini Models" and "Claude and GPT models". Verified on
/// 2026-08-14 — the eleven Gemini models shared one `remainingFraction` and
/// reset, and the three Claude/GPT models shared another.
enum AntigravityModelFamily: String, Hashable, Sendable, CaseIterable {
    case gemini
    case claudeAndGPT

    var displayName: String {
        switch self {
        case .gemini: "Gemini"
        case .claudeAndGPT: "Claude & GPT"
        }
    }

    /// Bucket id used by the quota snapshot.
    var bucketID: String { rawValue }

    static func family(forModelID modelID: String) -> AntigravityModelFamily {
        modelID.lowercased().hasPrefix("gemini") ? .gemini : .claudeAndGPT
    }
}
