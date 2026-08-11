import Foundation

struct CodexHookMapping: Sendable {
    let events: [AgentEvent]
    let permissionRequestID: RequestID?
}

enum CodexHookEventMapper {
    static func map(_ input: CodexHookInput, observedAt: Date) -> CodexHookMapping {
        let parentID = SessionID(input.sessionID)
        let isSubagentEvent = input.hookEventName == "SubagentStart"
            || input.hookEventName == "SubagentStop"
        let sessionID = isSubagentEvent
            ? SessionID(input.agentID ?? "\(input.sessionID).unknown-subagent")
            : parentID
        let state = agentState(for: input.hookEventName)
        let model = modelIdentity(input.model, observedAt: observedAt)
        let workingDirectory = URL(fileURLWithPath: input.cwd)
        let session = AgentSession(
            id: sessionID,
            provider: .codex,
            harness: .codexRuntime,
            displayName: isSubagentEvent
                ? normalized(input.agentType) ?? "Codex subagent"
                : "Codex agent",
            projectName: workingDirectory.lastPathComponent,
            workingDirectory: workingDirectory,
            parentID: isSubagentEvent ? parentID : nil,
            model: model,
            state: state,
            currentActivity: activity(for: input),
            startedAt: state.isFinished ? nil : observedAt,
            updatedAt: observedAt,
            source: SourceProvenance(
                confidence: .exact,
                integration: .codexHooks,
                observedAt: observedAt
            )
        )

        let identity = eventIdentity(input)
        var events = [
            AgentEvent(
                id: EventID("codex-hook.session.\(identity)"),
                integration: .codexHooks,
                occurredAt: observedAt,
                payload: .sessionObserved(session)
            )
        ]

        guard input.hookEventName == "PermissionRequest" else {
            return CodexHookMapping(events: events, permissionRequestID: nil)
        }

        let requestID = RequestID(input.toolUseID ?? "\(input.sessionID).\(input.turnID ?? identity)")
        let kind = permissionKind(toolName: input.toolName)
        let description = stringField("description", in: input.toolInput)
        let command = stringField("command", in: input.toolInput)
        let request = PermissionRequest(
            id: requestID,
            sessionID: parentID,
            provider: .codex,
            harness: .codexRuntime,
            kind: kind,
            title: kind.displayName,
            summary: description ?? fallbackSummary(toolName: input.toolName),
            commandPreview: command,
            workingDirectory: workingDirectory,
            projectName: workingDirectory.lastPathComponent,
            model: model,
            providerRisk: nil,
            interactionMode: .unknown,
            createdAt: observedAt,
            decisionDeadline: observedAt.addingTimeInterval(PermissionDeadlinePolicy.defaultSeconds)
        )
        events.append(
            AgentEvent(
                id: EventID("codex-hook.permission.\(identity)"),
                integration: .codexHooks,
                occurredAt: observedAt,
                payload: .permissionRequested(request)
            )
        )
        return CodexHookMapping(events: events, permissionRequestID: requestID)
    }

    private static func agentState(for event: String) -> AgentState {
        switch event {
        case "PermissionRequest": .waitingPermission
        case "Stop", "SubagentStop": .completed
        case "SessionEnd": .inactive
        // Opening a session is not work. The harness sits idle at its prompt
        // until the user submits something, and `Stop` is what ends a turn —
        // so a session whose only hook was `SessionStart` would otherwise sit
        // in Working now, captioned "Session started", for as long as it
        // stayed open. Work begins at `UserPromptSubmit`.
        case "SessionStart": .inactive
        default: .working
        }
    }

    private static func activity(for input: CodexHookInput) -> String? {
        switch input.hookEventName {
        case "SessionStart": nil
        case "UserPromptSubmit": "Working on the current request"
        case "PermissionRequest": "Waiting for your approval"
        case "SubagentStart": "Subagent working"
        case "Stop", "SubagentStop": nil
        case "SessionEnd": nil
        default: "Codex event: \(input.hookEventName)"
        }
    }

    private static func permissionKind(toolName: String?) -> PermissionKind {
        switch toolName {
        case "Bash": .command
        case "apply_patch", "Edit", "Write": .fileWrite
        case .some(let name) where name.lowercased().contains("network"): .network
        case .some: .tool
        case .none: .other
        }
    }

    private static func fallbackSummary(toolName: String?) -> String {
        guard let toolName = normalized(toolName) else {
            return "Codex requested permission to continue."
        }
        return "Codex requested permission to use \(toolName)."
    }

    private static func modelIdentity(_ identifier: String?, observedAt: Date) -> ModelIdentity? {
        guard let identifier = normalized(identifier) else { return nil }
        return ModelIdentity(
            identifier: identifier,
            displayName: identifier,
            reasoningEffortOrVariant: nil,
            provenance: .hookEvent,
            observedAt: observedAt
        )
    }

    private static func eventIdentity(_ input: CodexHookInput) -> String {
        [
            input.sessionID,
            input.turnID,
            input.agentID,
            input.toolUseID,
            input.hookEventName
        ]
        .compactMap(normalized)
        .joined(separator: ".")
    }

    private static func stringField(_ key: String, in value: CodexJSONValue?) -> String? {
        guard case .object(let object) = value,
              case .string(let string) = object[key] else { return nil }
        return normalized(string)
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}

