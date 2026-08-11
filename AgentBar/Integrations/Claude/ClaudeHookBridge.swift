import Foundation
import Darwin
import os.log

/// Documented Claude Code hook input subset needed by AgentBar. Transcript paths,
/// prompts, and assistant messages are intentionally not decoded so conversation
/// content cannot cross this boundary.
struct ClaudeHookInput: Decodable, Sendable {
    let sessionID: String
    let cwd: String
    let hookEventName: String
    let permissionMode: String?
    let model: String?
    let source: String?
    let toolName: String?
    let toolUseID: String?
    let toolInput: CodexJSONValue?
    let agentID: String?
    let agentType: String?
    let reason: String?

    enum CodingKeys: String, CodingKey {
        case cwd, model, source, reason
        case sessionID = "session_id"
        case hookEventName = "hook_event_name"
        case permissionMode = "permission_mode"
        case toolName = "tool_name"
        case toolUseID = "tool_use_id"
        case toolInput = "tool_input"
        case agentID = "agent_id"
        case agentType = "agent_type"
    }
}

enum ClaudeHookResponse {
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

struct ClaudeHookMapping: Sendable {
    let events: [AgentEvent]
    let permissionRequestID: RequestID?
}

enum ClaudeHookEventMapper {
    static func map(
        _ input: ClaudeHookInput,
        observedAt: Date,
        knownModel: ModelIdentity? = nil
    ) -> ClaudeHookMapping {
        let parentID = SessionID(input.sessionID)
        let isSubagentEvent = input.hookEventName == "SubagentStart"
            || input.hookEventName == "SubagentStop"
        let sessionID = isSubagentEvent
            ? SessionID(input.agentID ?? "\(input.sessionID).unknown-subagent")
            : parentID
        let model = modelIdentity(input.model, observedAt: observedAt) ?? knownModel
        let state = agentState(for: input.hookEventName)
        let workingDirectory = URL(fileURLWithPath: input.cwd)
        let session = AgentSession(
            id: sessionID,
            provider: .claude,
            harness: .claudeCode,
            displayName: isSubagentEvent
                ? normalized(input.agentType) ?? "Claude subagent"
                : "Claude agent",
            projectName: workingDirectory.lastPathComponent,
            workingDirectory: workingDirectory,
            parentID: isSubagentEvent ? parentID : nil,
            model: model,
            state: state,
            currentActivity: activity(for: input),
            startedAt: startsSession(input.hookEventName) ? observedAt : nil,
            updatedAt: observedAt,
            source: SourceProvenance(
                confidence: .exact,
                integration: .claudeHooks,
                observedAt: observedAt
            )
        )

        let identity = eventIdentity(input, observedAt: observedAt)
        var events = [
            AgentEvent(
                id: EventID("claude-hook.session.\(identity)"),
                integration: .claudeHooks,
                occurredAt: observedAt,
                payload: .sessionObserved(session)
            )
        ]

        guard input.hookEventName == "PermissionRequest" else {
            return ClaudeHookMapping(events: events, permissionRequestID: nil)
        }

        let requestID = RequestID(
            input.toolUseID ?? "\(input.sessionID).\(observedAt.timeIntervalSince1970)"
        )
        let kind = permissionKind(toolName: input.toolName)
        let description = stringField("description", in: input.toolInput)
        let command = stringField("command", in: input.toolInput)
        let request = PermissionRequest(
            id: requestID,
            sessionID: parentID,
            provider: .claude,
            harness: .claudeCode,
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
                id: EventID("claude-hook.permission.\(identity)"),
                integration: .claudeHooks,
                occurredAt: observedAt,
                payload: .permissionRequested(request)
            )
        )
        return ClaudeHookMapping(events: events, permissionRequestID: requestID)
    }

    private static func startsSession(_ event: String) -> Bool {
        event == "SessionStart" || event == "SubagentStart"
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

    private static func activity(for input: ClaudeHookInput) -> String? {
        switch input.hookEventName {
        case "SessionStart": nil
        case "UserPromptSubmit": "Working on the current request"
        case "PermissionRequest": "Waiting for your approval"
        case "SubagentStart": "Subagent working"
        case "Stop", "SubagentStop", "SessionEnd": nil
        default: "Claude event: \(input.hookEventName)"
        }
    }

    private static func permissionKind(toolName: String?) -> PermissionKind {
        switch toolName {
        case "Bash": .command
        case "Edit", "MultiEdit", "Write", "NotebookEdit": .fileWrite
        case "Read", "Glob", "Grep": .fileRead
        case "WebFetch", "WebSearch": .network
        case .some: .tool
        case .none: .other
        }
    }

    private static func fallbackSummary(toolName: String?) -> String {
        guard let toolName = normalized(toolName) else {
            return "Claude Code requested permission to continue."
        }
        return "Claude Code requested permission to use \(toolName)."
    }

    private static func modelIdentity(_ identifier: String?, observedAt: Date) -> ModelIdentity? {
        guard let identifier = normalized(identifier) else { return nil }
        return ModelIdentity(
            identifier: identifier,
            displayName: identifier,
            provenance: .hookEvent,
            observedAt: observedAt
        )
    }

    private static func eventIdentity(_ input: ClaudeHookInput, observedAt: Date) -> String {
        [
            input.sessionID,
            input.agentID,
            input.toolUseID,
            input.hookEventName,
            String(Int64(observedAt.timeIntervalSince1970 * 1_000))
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

/// Main-actor bridge between synchronous Claude Code permission hooks and the
/// normalized in-memory AgentBar stores.
@MainActor
final class ClaudeHookBridgeController {
    private let coordinator: AgentBarStateCoordinator
    private let now: @Sendable () -> Date
    private let pollNanoseconds: UInt64

    init(
        coordinator: AgentBarStateCoordinator,
        now: @escaping @Sendable () -> Date = Date.init,
        pollNanoseconds: UInt64 = 100_000_000
    ) {
        self.coordinator = coordinator
        self.now = now
        self.pollNanoseconds = pollNanoseconds
    }

    func handle(_ input: ClaudeHookInput) async -> String? {
        let observedAt = now()
        let model = knownModel(for: input.sessionID)
        let mapping = ClaudeHookEventMapper.map(
            input,
            observedAt: observedAt,
            knownModel: model
        )
        await coordinator.ingest(mapping.events)

        guard let requestID = mapping.permissionRequestID else { return nil }
        let deadline = observedAt.addingTimeInterval(PermissionDeadlinePolicy.defaultSeconds)
        while now() < deadline {
            if let decision = deliveredDecision(for: requestID) {
                await reconcileReturnedResponse(
                    requestID: requestID,
                    decision: decision,
                    at: now()
                )
                return ClaudeHookResponse.permission(decision)
            }
            // The blocked hook is gone — the agent was stopped mid-prompt. See
            // the matching comment in `CodexHookBridgeController`.
            if Task.isCancelled {
                await coordinator.abandonRequests([requestID], at: now())
                return nil
            }
            try? await Task.sleep(nanoseconds: pollNanoseconds)
        }
        await coordinator.expireRequests(at: now())
        return nil
    }

    private func knownModel(for sessionID: String) -> ModelIdentity? {
        let id = SessionID(sessionID)
        let sessions = coordinator.sessionStore.attentionSessions
            + coordinator.sessionStore.workingSessions
            + coordinator.sessionStore.recentSessions
        return sessions.first { $0.id == id }?.model
    }

    private func deliveredDecision(for requestID: RequestID) -> PermissionDecision? {
        let requests = coordinator.permissionStore.outstanding + coordinator.permissionStore.resolved
        return requests.first { $0.id == requestID }?.resolution?.decision
    }

    /// Claude's permission hook completes when AgentBar returns this synchronous
    /// response. Claude does not emit a second acknowledgement event afterward.
    private func reconcileReturnedResponse(
        requestID: RequestID,
        decision: PermissionDecision,
        at returnedAt: Date
    ) async {
        let outcome: ProviderDecisionOutcome = decision == .deny ? .denied : .applied
        await coordinator.ingest(
            AgentEvent(
                id: EventID("claude-hook.permission-response.\(requestID.rawValue)"),
                integration: .claudeHooks,
                occurredAt: returnedAt,
                payload: .permissionOutcomeObserved(requestID: requestID, outcome: outcome)
            )
        )
    }
}

/// Private newline-delimited Unix socket used only by the installed Claude Code
/// launcher. The socket is owner-only and accepts one bounded JSON input per connection.
final class ClaudeHookBridgeServer: @unchecked Sendable {
    typealias RequestHandler = @Sendable (ClaudeHookInput) async -> String?
    static let maximumRequestBytes = 1_048_576

    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.agentbar.app",
        category: "ClaudeHookBridge"
    )
    private let socketPath: String
    private let fileManager: FileManager
    private let queue = DispatchQueue(label: "com.agentbar.claude-hook-bridge")
    private let requestHandler: RequestHandler
    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var clients: [Int32: DispatchSourceRead] = [:]
    private var buffers: [Int32: Data] = [:]
    private var processing: Set<Int32> = []

    init(
        socketPath: String? = nil,
        fileManager: FileManager = .default,
        requestHandler: @escaping RequestHandler
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        self.socketPath = socketPath ?? "\(home)/.agentbar/claude-hooks.sock"
        self.fileManager = fileManager
        self.requestHandler = requestHandler
    }

    func start() {
        queue.sync { startOnQueue() }
    }

    func stop() {
        queue.sync { stopOnQueue() }
    }

    private func startOnQueue() {
        stopOnQueue()
        let directory = (socketPath as NSString).deletingLastPathComponent
        do {
            try fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: socketPath) {
                try fileManager.removeItem(atPath: socketPath)
            }
        } catch {
            logger.error("Could not prepare Claude hook socket: \(error.localizedDescription, privacy: .public)")
            return
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            return
        }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: pathBytes.count) { destination in
                for (index, byte) in pathBytes.enumerated() {
                    destination[index] = byte
                }
            }
        }

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            close(fd)
            try? fileManager.removeItem(atPath: socketPath)
            return
        }
        _ = chmod(socketPath, S_IRUSR | S_IWUSR)
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        serverFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptClient() }
        source.setCancelHandler { close(fd) }
        acceptSource = source
        source.resume()
    }

    private func stopOnQueue() {
        for source in clients.values { source.cancel() }
        clients.removeAll()
        buffers.removeAll()
        processing.removeAll()

        if let acceptSource {
            self.acceptSource = nil
            serverFD = -1
            acceptSource.cancel()
        } else if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
        if fileManager.fileExists(atPath: socketPath) {
            try? fileManager.removeItem(atPath: socketPath)
        }
    }

    private func acceptClient() {
        let fd = accept(serverFD, nil, nil)
        guard fd >= 0 else { return }
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        buffers[fd] = Data()
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readClient(fd) }
        source.setCancelHandler { close(fd) }
        clients[fd] = source
        source.resume()
    }

    private func readClient(_ fd: Int32) {
        guard !processing.contains(fd) else { return }
        var bytes = [UInt8](repeating: 0, count: 8_192)
        let count = read(fd, &bytes, bytes.count)
        if count > 0 {
            buffers[fd, default: Data()].append(contentsOf: bytes[..<count])
            guard let buffer = buffers[fd], buffer.count <= Self.maximumRequestBytes else {
                finishClient(fd, response: nil)
                return
            }
            guard let newline = buffer.firstIndex(of: 0x0A) else { return }
            let line = Data(buffer[..<newline])
            processing.insert(fd)
            guard let input = try? JSONDecoder().decode(ClaudeHookInput.self, from: line) else {
                finishClient(fd, response: nil)
                return
            }
            let handler = requestHandler
            Task { [weak self] in
                let response = await handler(input)
                self?.queue.async { [weak self] in
                    self?.finishClient(fd, response: response)
                }
            }
        } else if count == 0 || (errno != EAGAIN && errno != EWOULDBLOCK) {
            finishClient(fd, response: nil)
        }
    }

    private func finishClient(_ fd: Int32, response: String?) {
        guard clients[fd] != nil else { return }
        var output = Data((response ?? "").utf8)
        output.append(0x0A)
        output.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let result = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if result <= 0 { break }
                written += result
            }
        }
        buffers.removeValue(forKey: fd)
        processing.remove(fd)
        clients.removeValue(forKey: fd)?.cancel()
    }
}
