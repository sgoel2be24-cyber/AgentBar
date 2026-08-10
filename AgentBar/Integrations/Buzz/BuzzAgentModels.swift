import Foundation

/// One managed agent in Buzz's local registry.
///
/// # Privacy boundary
///
/// `managed-agents.json` stores far more than AgentBar needs: `system_prompt`
/// (the agent's instructions), `auth_tag` and `pubkey` (relay credentials and
/// identity), and `agent_command` / `acp_command` / `mcp_command` /
/// `agent_args` (spawn command lines, which routinely carry API keys).
/// **None of those may enter AgentBar.**
///
/// As with the Cursor integration, the boundary is structural rather than a
/// convention: this type declares only the allowlisted keys and `Decodable`
/// discards everything else. ``allowedKeys`` exists so a test can assert the
/// allowlist has not grown to include a secret or a prompt.
///
/// The `logs/` directory beside the registry holds full agent transcripts and is
/// deliberately never opened.
struct BuzzAgentDefinition: Hashable, Sendable, Decodable {
    let slug: String
    let name: String?
    let displayName: String?
    /// Buzz's word for "enabled", **not** "running" — every agent in the live
    /// registry was `true` while none was running. It gates nothing here.
    let isActive: Bool
    let isBuiltin: Bool
    /// The harness Buzz runs this agent on: `codex`, `claude`, `cursor`,
    /// `buzz-agent`, …
    let runtime: String?
    /// Set by Buzz while the agent has a live process. Liveness is still
    /// verified before this counts as working.
    let runtimePID: Int?
    let model: String?
    let startedAt: Date?
    let stoppedAt: Date?
    let lastExitCode: Int?

    enum CodingKeys: String, CodingKey {
        case slug
        case name
        case displayName = "display_name"
        case isActive = "is_active"
        case isBuiltin = "is_builtin"
        case runtime
        case runtimePID = "runtime_pid"
        case model
        case startedAt = "last_started_at"
        case stoppedAt = "last_stopped_at"
        case lastExitCode = "last_exit_code"
    }

    /// Every key this type will ever read out of Buzz's registry.
    static let allowedKeys: Set<String> = Set(CodingKeys.allCases.map(\.rawValue))

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        slug = try container.decode(String.self, forKey: .slug)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        isActive = try container.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
        isBuiltin = try container.decodeIfPresent(Bool.self, forKey: .isBuiltin) ?? false
        runtime = try container.decodeIfPresent(String.self, forKey: .runtime)
        runtimePID = try container.decodeIfPresent(Int.self, forKey: .runtimePID)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        startedAt = Self.date(
            try container.decodeIfPresent(String.self, forKey: .startedAt)
        )
        stoppedAt = Self.date(
            try container.decodeIfPresent(String.self, forKey: .stoppedAt)
        )
        lastExitCode = try container.decodeIfPresent(Int.self, forKey: .lastExitCode)
    }

    init(
        slug: String,
        name: String? = nil,
        displayName: String? = nil,
        isActive: Bool = true,
        isBuiltin: Bool = false,
        runtime: String? = nil,
        runtimePID: Int? = nil,
        model: String? = nil,
        startedAt: Date? = nil,
        stoppedAt: Date? = nil,
        lastExitCode: Int? = nil
    ) {
        self.slug = slug
        self.name = name
        self.displayName = displayName
        self.isActive = isActive
        self.isBuiltin = isBuiltin
        self.runtime = runtime
        self.runtimePID = runtimePID
        self.model = model
        self.startedAt = startedAt
        self.stoppedAt = stoppedAt
        self.lastExitCode = lastExitCode
    }

    static func date(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return DateUtils.parseISO8601(raw)
    }

    /// What the row is called. Buzz's own display name wins; the slug is a UUID
    /// and is only a last resort.
    var label: String {
        for candidate in [displayName, name] {
            if let candidate,
               !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return candidate
            }
        }
        return "Buzz agent \(slug.prefix(8))"
    }
}

extension BuzzAgentDefinition.CodingKeys: CaseIterable {}

/// A pid Buzz recorded for a running agent, and whether that process is still
/// alive right now.
struct BuzzRunningAgent: Hashable, Sendable {
    let slug: String
    let pid: Int
}
