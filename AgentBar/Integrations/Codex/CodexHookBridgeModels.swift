import Foundation

/// Documented Codex hook input subset needed by AgentBar. `transcript_path` is
/// intentionally absent so chat transcripts cannot enter the app through this
/// boundary.
struct CodexHookInput: Decodable, Sendable {
    let sessionID: String
    let cwd: String
    let hookEventName: String
    let model: String?
    let permissionMode: String?
    let turnID: String?
    let toolName: String?
    let toolUseID: String?
    let toolInput: CodexJSONValue?
    let agentID: String?
    let agentType: String?

    enum CodingKeys: String, CodingKey {
        case cwd, model
        case sessionID = "session_id"
        case hookEventName = "hook_event_name"
        case permissionMode = "permission_mode"
        case turnID = "turn_id"
        case toolName = "tool_name"
        case toolUseID = "tool_use_id"
        case toolInput = "tool_input"
        case agentID = "agent_id"
        case agentType = "agent_type"
    }
}

enum CodexHookResponse {
    static func permission(_ decision: PermissionDecision) -> String? {
        let behavior: String
        switch decision {
        case .allowOnce: behavior = "allow"
        case .deny: behavior = "deny"
        case .abstain: return nil
        }

        var decisionObject: [String: CodexJSONValue] = [
            "behavior": .string(behavior)
        ]
        if decision == .deny {
            decisionObject["message"] = .string("Denied in AgentBar.")
        }
        let response = CodexJSONValue.object([
            "hookSpecificOutput": .object([
                "hookEventName": .string("PermissionRequest"),
                "decision": .object(decisionObject)
            ])
        ])
        guard let data = try? JSONEncoder().encode(response) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

