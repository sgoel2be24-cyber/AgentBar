import Foundation

struct CodexInitializeResult: Decodable, Sendable {
    let userAgent: String
    let codexHome: String
}

struct CodexThreadListResult: Decodable, Sendable {
    let data: [CodexThreadRecord]
    let nextCursor: String?
}

struct CodexThreadRecord: Decodable, Sendable {
    let id: String
    let parentThreadId: String?
    let name: String?
    let createdAt: Int64
    let updatedAt: Int64
    let cwd: String
    let cliVersion: String
    let source: CodexJSONValue
    let status: CodexThreadStatus

    // `preview` is deliberately not decoded. It can contain the user's original
    // prompt and AgentBar has no product need to retain it.
}

struct CodexThreadStatus: Decodable, Sendable {
    let type: String
    let activeFlags: [String]?
}

struct CodexRateLimitsResult: Decodable, Sendable {
    let rateLimits: CodexRateLimitSnapshot
    let rateLimitsByLimitId: [String: CodexRateLimitSnapshot]?
    let rateLimitResetCredits: CodexResetCredits?
}

struct CodexRateLimitSnapshot: Decodable, Sendable {
    let limitId: String?
    let limitName: String?
    let primary: CodexRateLimitWindow?
    let secondary: CodexRateLimitWindow?
    let credits: CodexCreditsSnapshot?
    let individualLimit: CodexSpendControlSnapshot?
    let spendControlReached: Bool?
    let planType: String?
    let rateLimitReachedType: String?
}

struct CodexRateLimitWindow: Decodable, Sendable {
    let usedPercent: Int
    let windowDurationMins: Int64?
    let resetsAt: Int64?
}

struct CodexCreditsSnapshot: Decodable, Sendable {
    let balance: String?
    let unlimited: Bool
}

struct CodexSpendControlSnapshot: Decodable, Sendable {
    let limit: String
}

struct CodexResetCredits: Decodable, Sendable {
    let availableCount: Int64
}

