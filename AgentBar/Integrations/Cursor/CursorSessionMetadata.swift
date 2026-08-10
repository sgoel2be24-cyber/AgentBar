import Foundation

/// Content-blind metadata for one Cursor composer (chat/agent session).
///
/// # Privacy boundary
///
/// Cursor's `composerData` blob contains prompt text, assistant text, tool
/// output, todo items, and code blocks in sibling fields (`text`, `richText`,
/// `conversationMap`, `todos`, `codeBlockData`, `context`, `queueItems`, …).
/// **None of those may enter AgentBar.**
///
/// The boundary is enforced structurally rather than by convention: this type
/// declares only the allowlisted keys, and `Decodable` silently discards every
/// other key in the payload. There is therefore no code path that can carry
/// conversation content into the app, and ``allowedKeys`` exists so a test can
/// assert the allowlist has not grown to include a content field.
struct CursorComposerMetadata: Hashable, Sendable, Decodable {
    let composerId: String
    let status: String?
    let unifiedMode: String?
    let modelConfig: CursorModelConfig?
    /// Only the count matters: a non-empty list means the composer is currently
    /// producing output. The identifiers themselves are never retained.
    let generatingBubbleCount: Int
    let isContinuationInProgress: Bool
    let totalLinesAdded: Int?
    let totalLinesRemoved: Int?

    enum CodingKeys: String, CodingKey {
        case composerId
        case status
        case unifiedMode
        case modelConfig
        case generatingBubbleIds
        case isContinuationInProgress
        case totalLinesAdded
        case totalLinesRemoved
    }

    /// The complete set of keys this type will ever read out of Cursor's blob.
    /// Asserted by `CursorPrivacyBoundaryTests`.
    static let allowedKeys: Set<String> = Set(
        CodingKeys.allCases.map(\.rawValue)
    )

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        composerId = try container.decode(String.self, forKey: .composerId)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        unifiedMode = try container.decodeIfPresent(String.self, forKey: .unifiedMode)
        modelConfig = try container.decodeIfPresent(
            CursorModelConfig.self,
            forKey: .modelConfig
        )
        // Decoded as opaque identifiers and immediately reduced to a count.
        let generating = try container.decodeIfPresent(
            [String].self,
            forKey: .generatingBubbleIds
        ) ?? []
        generatingBubbleCount = generating.count
        isContinuationInProgress = try container.decodeIfPresent(
            Bool.self,
            forKey: .isContinuationInProgress
        ) ?? false
        totalLinesAdded = try container.decodeIfPresent(Int.self, forKey: .totalLinesAdded)
        totalLinesRemoved = try container.decodeIfPresent(Int.self, forKey: .totalLinesRemoved)
    }

    init(
        composerId: String,
        status: String? = nil,
        unifiedMode: String? = nil,
        modelConfig: CursorModelConfig? = nil,
        generatingBubbleCount: Int = 0,
        isContinuationInProgress: Bool = false,
        totalLinesAdded: Int? = nil,
        totalLinesRemoved: Int? = nil
    ) {
        self.composerId = composerId
        self.status = status
        self.unifiedMode = unifiedMode
        self.modelConfig = modelConfig
        self.generatingBubbleCount = generatingBubbleCount
        self.isContinuationInProgress = isContinuationInProgress
        self.totalLinesAdded = totalLinesAdded
        self.totalLinesRemoved = totalLinesRemoved
    }
}

extension CursorComposerMetadata.CodingKeys: CaseIterable {}

/// The model Cursor is configured to use for a composer, plus its parameters.
///
/// Verified shape (2026-08-10):
/// `{"modelName":"grok-4.5","maxMode":false,
///   "selectedModels":[{"modelId":"grok-4.5",
///     "parameters":[{"id":"effort","value":"medium"},{"id":"fast","value":"false"}]}]}`
struct CursorModelConfig: Hashable, Sendable, Decodable {
    let modelName: String?
    let maxMode: Bool?
    let selectedModels: [CursorSelectedModel]?

    init(
        modelName: String? = nil,
        maxMode: Bool? = nil,
        selectedModels: [CursorSelectedModel]? = nil
    ) {
        self.modelName = modelName
        self.maxMode = maxMode
        self.selectedModels = selectedModels
    }

    /// Cursor's placeholder for "whatever the auto-router picks". It names no
    /// actual model, so AgentBar must not present it as one.
    static let autoModelName = "default"

    /// The model identifier, or `nil` when Cursor reported only the auto
    /// placeholder — in which case the session shows no model rather than a
    /// model the user is not demonstrably running.
    var resolvedModelIdentifier: String? {
        let candidate = selectedModels?.first?.modelId ?? modelName
        guard let candidate,
              !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              candidate.lowercased() != Self.autoModelName else {
            return nil
        }
        return candidate
    }

    /// The reasoning effort Cursor reports for the selected model, if any.
    var reasoningEffort: String? {
        selectedModels?.first?.parameter(named: CursorSelectedModel.effortParameter)
    }
}

struct CursorSelectedModel: Hashable, Sendable, Decodable {
    let modelId: String?
    let parameters: [CursorModelParameter]?

    init(modelId: String? = nil, parameters: [CursorModelParameter]? = nil) {
        self.modelId = modelId
        self.parameters = parameters
    }

    static let effortParameter = "effort"

    /// Parameter identifiers AgentBar is willing to read. Anything else Cursor
    /// starts emitting is ignored rather than surfaced blind.
    static let allowedParameterIDs: Set<String> = [effortParameter, "fast"]

    func parameter(named name: String) -> String? {
        guard Self.allowedParameterIDs.contains(name) else { return nil }
        guard let raw = parameters?.first(where: { $0.id == name })?.value,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return raw
    }
}

struct CursorModelParameter: Hashable, Sendable, Decodable {
    let id: String?
    let value: String?

    init(id: String?, value: String?) {
        self.id = id
        self.value = value
    }

    /// Cursor writes booleans as strings here (`"false"`), but a future numeric
    /// or boolean value should not abort the whole decode.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        if let string = try? container.decodeIfPresent(String.self, forKey: .value) {
            value = string
        } else if let bool = try? container.decodeIfPresent(Bool.self, forKey: .value) {
            value = bool ? "true" : "false"
        } else if let number = try? container.decodeIfPresent(Double.self, forKey: .value) {
            value = String(number)
        } else {
            value = nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, value
    }
}

/// Row-level metadata from the `composerHeaders` table, which carries the
/// timestamps and the blocking-action flag that `composerData` does not.
struct CursorComposerHeader: Hashable, Sendable {
    let composerId: String
    let workspaceId: String?
    let createdAt: Date?
    let lastUpdatedAt: Date?
    let isArchived: Bool
    let isSubagent: Bool
    let hasBlockingPendingActions: Bool
    let hasUnreadMessages: Bool
    let isDraft: Bool

    init(
        composerId: String,
        workspaceId: String? = nil,
        createdAt: Date? = nil,
        lastUpdatedAt: Date? = nil,
        isArchived: Bool = false,
        isSubagent: Bool = false,
        hasBlockingPendingActions: Bool = false,
        hasUnreadMessages: Bool = false,
        isDraft: Bool = false
    ) {
        self.composerId = composerId
        self.workspaceId = workspaceId
        self.createdAt = createdAt
        self.lastUpdatedAt = lastUpdatedAt
        self.isArchived = isArchived
        self.isSubagent = isSubagent
        self.hasBlockingPendingActions = hasBlockingPendingActions
        self.hasUnreadMessages = hasUnreadMessages
        self.isDraft = isDraft
    }
}
