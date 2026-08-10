import Foundation

/// Content-blind observer for Codex Desktop and Claude Desktop/Code sessions.
///
/// Desktop harnesses do not consistently emit the CLI hook stream. Both do,
/// however, maintain local metadata journals. This observer decodes only IDs,
/// timestamps, project paths, event types, tool names, model IDs, and reasoning
/// effort. Prompt text, assistant text, tool arguments, and tool output are never
/// represented by the decoding types below and therefore cannot enter AgentBar.
@MainActor
final class DesktopAgentActivityObserver {
    private let coordinator: AgentBarStateCoordinator
    private let scanner: DesktopAgentActivityScanner
    private var monitoringTask: Task<Void, Never>?

    init(
        coordinator: AgentBarStateCoordinator,
        scanner: DesktopAgentActivityScanner = DesktopAgentActivityScanner()
    ) {
        self.coordinator = coordinator
        self.scanner = scanner
    }

    func start() {
        guard monitoringTask == nil else { return }
        monitoringTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let events = await scanner.scan(at: Date())
                if !events.isEmpty {
                    await coordinator.ingest(events)
                }
                // Short desktop turns can finish in two or three seconds. Poll
                // quickly enough that SwiftUI receives the working/model states
                // before the completion record moves the task into Recent.
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func stop() {
        monitoringTask?.cancel()
        monitoringTask = nil
    }

    /// One immediate scan, independent of the polling loop.
    func refreshNow() async {
        let events = await scanner.scan(at: Date())
        if !events.isEmpty {
            await coordinator.ingest(events)
        }
    }
}

extension DesktopAgentActivityObserver: ManualRefreshSource {
    /// A local journal scan cannot fail in a way the user needs to see: an empty
    /// scan simply means nothing changed, so this always reports success.
    func performManualRefresh() async -> [ManualRefreshOutcome] {
        await refreshNow()
        return [ManualRefreshOutcome(target: "Agent activity", succeeded: true)]
    }
}

actor DesktopAgentActivityScanner {
    private struct CodexCursor {
        var offset: UInt64 = 0
        var partialLine = Data()
        var accumulator = CodexTranscriptAccumulator()
    }

    private struct ClaudeCursor {
        var offset: UInt64 = 0
        var partialLine = Data()
        var accumulator = ClaudeTranscriptAccumulator()
    }

    private let fileManager: FileManager
    private let codexSessionsDirectory: URL
    private let claudeProjectsDirectory: URL
    private let claudeSessionRegistryDirectory: URL
    private let processList: @Sendable () -> String
    private var codexCursors: [URL: CodexCursor] = [:]
    private var claudeCursors: [URL: ClaudeCursor] = [:]
    private var cachedClaudeRuntimes: [Int: ClaudeRuntimeMetadata] = [:]
    private var lastClaudeRuntimeRefreshAt = Date.distantPast

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        processList: @escaping @Sendable () -> String = DesktopAgentActivityScanner.readProcessList
    ) {
        self.fileManager = fileManager
        self.codexSessionsDirectory = homeDirectory.appendingPathComponent(".codex/sessions")
        self.claudeProjectsDirectory = homeDirectory.appendingPathComponent(".claude/projects")
        self.claudeSessionRegistryDirectory = homeDirectory.appendingPathComponent(".claude/sessions")
        self.processList = processList
    }

    func scan(at now: Date) -> [AgentEvent] {
        let codexFiles = recentJSONLFiles(in: codexSessionsDirectory, at: now)
        for file in codexFiles {
            updateCodexCursor(for: file)
        }

        let claudeFiles = recentJSONLFiles(in: claudeProjectsDirectory, at: now)
        for file in claudeFiles {
            updateClaudeCursor(for: file)
        }

        if now.timeIntervalSince(lastClaudeRuntimeRefreshAt) >= 1 {
            cachedClaudeRuntimes = ClaudeProcessMetadataParser.parse(processList())
            lastClaudeRuntimeRefreshAt = now
        }
        let runtimes = cachedClaudeRuntimes
        let registry = claudeSessionRegistry()

        var events = codexCursors.values.compactMap { cursor in
            cursor.accumulator.session(at: now).map(Self.event(for:))
        }

        // Claude can leave more than one journal for the same session (for
        // example after a compact or resume). Keep the newest metadata instead
        // of assuming session IDs are unique across files.
        var transcriptsBySession: [String: ClaudeTranscriptAccumulator] = [:]
        for cursor in claudeCursors.values {
            guard let sessionID = cursor.accumulator.sessionID else { continue }
            let existing = transcriptsBySession[sessionID]
            if existing == nil
                || (cursor.accumulator.updatedAt ?? .distantPast) > (existing?.updatedAt ?? .distantPast) {
                transcriptsBySession[sessionID] = cursor.accumulator
            }
        }
        var emittedClaudeSessionIDs = Set<String>()

        for entry in registry.values {
            var accumulator = transcriptsBySession[entry.sessionID]
                ?? ClaudeTranscriptAccumulator(
                    sessionID: entry.sessionID,
                    cwd: entry.cwd,
                    sessionStartedAt: entry.startedAt
                )
            let runtime = runtimes[entry.pid]
            accumulator.applyRuntime(runtime, observedAt: now)
            let processIsRunning = runtime != nil
            if var session = accumulator.session(at: now, processIsRunning: processIsRunning) {
                // Claude Code's own reported status outranks the liveness
                // inference: an interactive session parked at its prompt keeps
                // its process alive but is not working.
                let resolved = ClaudeSessionStatusPolicy.resolvedState(
                    inferred: session.state,
                    reported: entry.reportedStatus
                )
                session.currentActivity = ClaudeSessionStatusPolicy.resolvedActivity(
                    inferredState: session.state,
                    resolvedState: resolved,
                    activity: session.currentActivity
                )
                session.state = resolved
                events.append(Self.event(for: session))
                emittedClaudeSessionIDs.insert(entry.sessionID)
            }
        }

        for cursor in claudeCursors.values {
            guard let sessionID = cursor.accumulator.sessionID,
                  !emittedClaudeSessionIDs.contains(sessionID),
                  let session = cursor.accumulator.session(at: now, processIsRunning: false) else {
                continue
            }
            events.append(Self.event(for: session))
        }

        return events
            .sorted { $0.occurredAt < $1.occurredAt }
            .suffix(80)
    }

    private static func event(for session: AgentSession) -> AgentEvent {
        let model = session.model?.identifier ?? "unknown"
        let variant = session.model?.reasoningEffortOrVariant ?? "default"
        let activity = session.currentActivity ?? "idle"
        let identity = [
            session.id.rawValue,
            session.state.rawValue,
            model,
            variant,
            String(Int64(session.updatedAt.timeIntervalSince1970 * 1_000)),
            activity
        ].joined(separator: ".")
        return AgentEvent(
            id: EventID("\(session.source.integration.rawValue).\(identity)"),
            integration: session.source.integration,
            occurredAt: session.updatedAt,
            payload: .sessionObserved(session)
        )
    }

    private func recentJSONLFiles(in root: URL, at now: Date) -> [URL] {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let cutoff = now.addingTimeInterval(-24 * 60 * 60)
        var candidates: [(url: URL, modifiedAt: Date)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let modifiedAt = values.contentModificationDate,
                  modifiedAt >= cutoff else { continue }
            candidates.append((url, modifiedAt))
        }
        return candidates
            .sorted { $0.modifiedAt > $1.modifiedAt }
            .prefix(30)
            .map(\.url)
    }

    private func updateCodexCursor(for url: URL) {
        var cursor = codexCursors[url] ?? CodexCursor()
        consumeAppendedLines(at: url, offset: &cursor.offset, partialLine: &cursor.partialLine) { line in
            guard let record = try? JSONDecoder().decode(CodexTranscriptRecord.self, from: line) else {
                return
            }
            cursor.accumulator.consume(record)
        }
        codexCursors[url] = cursor
    }

    private func updateClaudeCursor(for url: URL) {
        var cursor = claudeCursors[url] ?? ClaudeCursor()
        consumeAppendedLines(at: url, offset: &cursor.offset, partialLine: &cursor.partialLine) { line in
            guard let record = try? JSONDecoder().decode(ClaudeTranscriptRecord.self, from: line) else {
                return
            }
            cursor.accumulator.consume(record)
        }
        claudeCursors[url] = cursor
    }

    private func consumeAppendedLines(
        at url: URL,
        offset: inout UInt64,
        partialLine: inout Data,
        consume: (Data) -> Void
    ) {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let fileSize = (attributes[.size] as? NSNumber)?.uint64Value else { return }
        if fileSize < offset {
            offset = 0
            partialLine.removeAll(keepingCapacity: true)
        }
        guard fileSize > offset,
              let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }

        do {
            try handle.seek(toOffset: offset)
            let appended = try handle.readToEnd() ?? Data()
            offset += UInt64(appended.count)
            var buffer = partialLine
            buffer.append(appended)
            partialLine.removeAll(keepingCapacity: true)

            var lineStart = buffer.startIndex
            for index in buffer.indices where buffer[index] == UInt8(ascii: "\n") {
                if index > lineStart {
                    consume(Data(buffer[lineStart..<index]))
                }
                lineStart = buffer.index(after: index)
            }
            if lineStart < buffer.endIndex {
                partialLine.append(contentsOf: buffer[lineStart...])
            }
        } catch {
            return
        }
    }

    private func claudeSessionRegistry() -> [String: ClaudeSessionRegistryEntry] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: claudeSessionRegistryDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [:] }

        var entries: [String: ClaudeSessionRegistryEntry] = [:]
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let entry = try? JSONDecoder().decode(ClaudeSessionRegistryEntry.self, from: data) else {
                continue
            }
            entries[entry.sessionID] = entry
        }
        return entries
    }

    private nonisolated static func readProcessList() -> String {
        ProcessOutputReader.read(
            executableURL: URL(fileURLWithPath: "/bin/ps"),
            arguments: ["-axo", "pid=,command="]
        )
    }
}

enum ProcessOutputReader {
    static func read(executableURL: URL, arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            // Drain stdout while the child is running. Waiting first can deadlock
            // when output exceeds the pipe buffer—which prevented the desktop
            // observer from ever publishing its first Codex/Claude event.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        } catch {
            return ""
        }
    }
}

// MARK: - Codex transcript metadata

struct CodexTranscriptRecord: Decodable, Sendable {
    let timestamp: String?
    let type: String?
    let payload: Payload?

    struct Payload: Decodable, Sendable {
        let type: String?
        let sessionID: String?
        let timestamp: String?
        let cwd: String?
        let originator: String?
        let model: String?
        let effort: String?
        let turnID: String?
        let name: String?
        let phase: String?
        let requiresApproval: Bool

        enum CodingKeys: String, CodingKey {
            case type, timestamp, cwd, originator, model, effort, name, phase
            case input, arguments
            case sessionID = "session_id"
            case turnID = "turn_id"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try? container.decode(String.self, forKey: .type)
            timestamp = try? container.decode(String.self, forKey: .timestamp)
            cwd = try? container.decode(String.self, forKey: .cwd)
            originator = try? container.decode(String.self, forKey: .originator)
            model = try? container.decode(String.self, forKey: .model)
            effort = try? container.decode(String.self, forKey: .effort)
            name = try? container.decode(String.self, forKey: .name)
            phase = try? container.decode(String.self, forKey: .phase)
            sessionID = try? container.decode(String.self, forKey: .sessionID)
            turnID = try? container.decode(String.self, forKey: .turnID)

            // Decode the tool payload only long enough to derive the approval
            // state. Commands, arguments, prompts, and outputs are never stored
            // in the record or exposed to the rest of AgentBar.
            let input = try? container.decode(String.self, forKey: .input)
            let arguments = try? container.decode(String.self, forKey: .arguments)
            requiresApproval = [input, arguments]
                .compactMap { $0 }
                .contains(where: Self.containsEscalationRequest)
        }

        private static func containsEscalationRequest(_ value: String) -> Bool {
            let compact = value.replacingOccurrences(
                of: "\\s+",
                with: "",
                options: .regularExpression
            )
            return compact.contains("\"sandbox_permissions\":\"require_escalated\"")
                || compact.contains("\\\"sandbox_permissions\\\":\\\"require_escalated\\\"")
        }
    }
}

struct CodexTranscriptAccumulator: Sendable {
    var sessionID: String?
    var cwd: String?
    var originator: String?
    var sessionStartedAt: Date?
    var turnStartedAt: Date?
    var model: String?
    var effort: String?
    var state: AgentState = .inactive
    var activity: String?
    var updatedAt: Date?

    mutating func consume(_ record: CodexTranscriptRecord) {
        guard let recordType = record.type else { return }
        let timestamp = DateUtils.parseISO8601(record.timestamp ?? record.payload?.timestamp ?? "")

        switch recordType {
        case "session_meta":
            sessionID = normalized(record.payload?.sessionID) ?? sessionID
            cwd = normalized(record.payload?.cwd) ?? cwd
            originator = normalized(record.payload?.originator) ?? originator
            sessionStartedAt = timestamp ?? sessionStartedAt
            updatedAt = updatedAt ?? timestamp

        case "turn_context":
            cwd = normalized(record.payload?.cwd) ?? cwd
            model = normalized(record.payload?.model) ?? model
            effort = normalized(record.payload?.effort) ?? effort
            if let timestamp {
                turnStartedAt = timestamp
                mark(.working, activity: "Preparing the request", at: timestamp)
            }

        case "event_msg":
            guard let event = record.payload?.type, let timestamp else { return }
            switch event {
            case "task_started":
                turnStartedAt = timestamp
                mark(.working, activity: "Starting work", at: timestamp)
            case "task_complete":
                mark(.completed, activity: nil, at: timestamp)
            case "agent_reasoning":
                mark(.working, activity: "Thinking", at: timestamp)
            case "agent_message":
                mark(.working, activity: "Writing the response", at: timestamp)
            case "context_compacted":
                mark(.working, activity: "Compacting context", at: timestamp)
            case "patch_apply_begin":
                mark(.working, activity: "Editing files", at: timestamp)
            case "patch_apply_end":
                mark(.working, activity: "Reviewing changes", at: timestamp)
            case "web_search_begin":
                mark(.working, activity: "Searching the web", at: timestamp)
            case "web_search_end":
                mark(.working, activity: "Reviewing web results", at: timestamp)
            default:
                break
            }

        case "response_item":
            guard let item = record.payload?.type, let timestamp else { return }
            switch item {
            case "reasoning":
                mark(.working, activity: "Thinking", at: timestamp)
            case "function_call", "custom_tool_call":
                if record.payload?.requiresApproval == true {
                    mark(.waitingPermission, activity: "Approval needed in Codex", at: timestamp)
                } else {
                    let tool = normalized(record.payload?.name)
                    mark(.working, activity: Self.toolActivity(tool), at: timestamp)
                }
            case "function_call_output", "custom_tool_call_output":
                mark(.working, activity: "Reviewing tool results", at: timestamp)
            case "message":
                if record.payload?.phase == "final_answer" {
                    mark(.working, activity: "Finishing the response", at: timestamp)
                }
            default:
                break
            }

        default:
            break
        }
    }

    func session(at now: Date) -> AgentSession? {
        guard let sessionID, let cwd, let updatedAt else { return nil }
        var resolvedState = state
        var resolvedActivity = activity
        if state.isWorking, now.timeIntervalSince(updatedAt) > 10 * 60 {
            resolvedState = .disconnected
            resolvedActivity = nil
        }
        let workingDirectory = URL(fileURLWithPath: cwd)
        let isDesktop = originator?.localizedCaseInsensitiveContains("desktop") == true
        let harness: HarnessID = isDesktop ? .codexDesktop : .codexCLI
        let identity = model.map {
            ModelIdentity(
                identifier: $0,
                displayName: $0,
                reasoningEffortOrVariant: effort,
                provenance: .localSessionMetadata,
                observedAt: updatedAt
            )
        }
        return AgentSession(
            id: SessionID(sessionID),
            provider: .codex,
            harness: harness,
            displayName: isDesktop ? "Codex Desktop" : "Codex",
            projectName: workingDirectory.lastPathComponent,
            workingDirectory: workingDirectory,
            model: identity,
            state: resolvedState,
            currentActivity: resolvedActivity,
            startedAt: turnStartedAt ?? sessionStartedAt,
            updatedAt: updatedAt,
            source: SourceProvenance(
                confidence: .exact,
                integration: .codexLocalSession,
                observedAt: now
            )
        )
    }

    private mutating func mark(_ state: AgentState, activity: String?, at timestamp: Date) {
        self.state = state
        self.activity = activity
        self.updatedAt = max(updatedAt ?? timestamp, timestamp)
    }

    static func toolActivity(_ name: String?) -> String {
        guard let name else { return "Using a tool" }
        let lower = name.lowercased()
        if lower == "bash" || lower == "shell"
            || lower.contains("exec") || lower.contains("command") {
            return "Running a command"
        }
        if lower.contains("patch") || lower.contains("edit") { return "Editing files" }
        if lower.contains("search") || lower.contains("web") { return "Searching" }
        if lower.contains("image") { return "Working with an image" }
        return "Using \(name)"
    }
}

// MARK: - Claude transcript and process metadata

struct ClaudeTranscriptRecord: Decodable, Sendable {
    let type: String?
    let timestamp: String?
    let sessionID: String?
    let cwd: String?
    let isSidechain: Bool?
    let agentID: String?
    let message: Message?

    enum CodingKeys: String, CodingKey {
        case type, timestamp, cwd, message
        case sessionID = "sessionId"
        case isSidechain
        case agentID = "agentId"
    }

    struct Message: Decodable, Sendable {
        let role: String?
        let model: String?
        let stopReason: String?
        let blocks: [Block]

        enum CodingKeys: String, CodingKey {
            case role, model, content
            case stopReason = "stop_reason"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            role = try? container.decode(String.self, forKey: .role)
            model = try? container.decode(String.self, forKey: .model)
            stopReason = try? container.decode(String.self, forKey: .stopReason)
            blocks = (try? container.decode([Block].self, forKey: .content)) ?? []
        }
    }

    struct Block: Decodable, Sendable {
        let type: String?
        let name: String?
    }
}

struct ClaudeTranscriptAccumulator: Sendable {
    var sessionID: String?
    var cwd: String?
    var sessionStartedAt: Date?
    var turnStartedAt: Date?
    var model: String?
    var effort: String?
    var state: AgentState = .inactive
    var activity: String?
    var updatedAt: Date?
    var isSubagent = false
    var agentID: String?

    init(
        sessionID: String? = nil,
        cwd: String? = nil,
        sessionStartedAt: Date? = nil
    ) {
        self.sessionID = sessionID
        self.cwd = cwd
        self.sessionStartedAt = sessionStartedAt
        self.updatedAt = sessionStartedAt
    }

    mutating func consume(_ record: ClaudeTranscriptRecord) {
        sessionID = normalized(record.sessionID) ?? sessionID
        cwd = normalized(record.cwd) ?? cwd
        isSubagent = record.isSidechain == true
        agentID = normalized(record.agentID) ?? agentID
        guard let timestamp = DateUtils.parseISO8601(record.timestamp ?? "") else { return }
        sessionStartedAt = sessionStartedAt ?? timestamp

        switch record.type {
        case "user":
            let isToolResult = record.message?.blocks.contains { $0.type == "tool_result" } == true
            if !isToolResult {
                turnStartedAt = timestamp
                mark(.working, activity: "Thinking", at: timestamp)
            } else {
                mark(.working, activity: "Reviewing tool results", at: timestamp)
            }

        case "assistant":
            model = normalized(record.message?.model) ?? model
            if record.message?.stopReason == "end_turn" {
                mark(.completed, activity: nil, at: timestamp)
                return
            }
            if let tool = record.message?.blocks.last(where: { $0.type == "tool_use" })?.name {
                mark(.working, activity: CodexTranscriptAccumulator.toolActivity(tool), at: timestamp)
            } else {
                mark(.working, activity: "Writing the response", at: timestamp)
            }

        default:
            break
        }
    }

    mutating func applyRuntime(_ runtime: ClaudeRuntimeMetadata?, observedAt: Date) {
        guard let runtime else { return }
        model = normalized(runtime.model) ?? model
        effort = normalized(runtime.effort) ?? effort
        if updatedAt == nil {
            updatedAt = observedAt
        }
    }

    func session(at now: Date, processIsRunning: Bool) -> AgentSession? {
        guard let sessionID, let cwd, let updatedAt else { return nil }
        var resolvedState = state
        var resolvedActivity = activity
        if state.isWorking, !processIsRunning {
            resolvedState = .disconnected
            resolvedActivity = nil
        } else if state == .inactive,
                  processIsRunning,
                  now.timeIntervalSince(sessionStartedAt ?? updatedAt) < 30 {
            resolvedState = .working
            resolvedActivity = "Starting Claude Code"
        }

        let workingDirectory = URL(fileURLWithPath: cwd)
        let identity = model.map {
            ModelIdentity(
                identifier: $0,
                displayName: $0,
                reasoningEffortOrVariant: effort,
                provenance: .localSessionMetadata,
                observedAt: updatedAt
            )
        }
        let resolvedID = isSubagent && agentID != nil ? "\(sessionID).\(agentID!)" : sessionID
        return AgentSession(
            id: SessionID(resolvedID),
            provider: .claude,
            harness: .claudeCode,
            displayName: isSubagent ? "Claude subagent" : "Claude Code",
            projectName: workingDirectory.lastPathComponent,
            workingDirectory: workingDirectory,
            parentID: isSubagent ? SessionID(sessionID) : nil,
            model: identity,
            state: resolvedState,
            currentActivity: resolvedActivity,
            startedAt: turnStartedAt ?? sessionStartedAt,
            updatedAt: updatedAt,
            source: SourceProvenance(
                confidence: .exact,
                integration: .claudeLocalSession,
                observedAt: now
            )
        )
    }

    private mutating func mark(_ state: AgentState, activity: String?, at timestamp: Date) {
        self.state = state
        self.activity = activity
        self.updatedAt = max(updatedAt ?? timestamp, timestamp)
    }
}

struct ClaudeSessionRegistryEntry: Decodable, Sendable {
    let pid: Int
    let sessionID: String
    let cwd: String
    private let startedAtMilliseconds: Double
    /// Claude Code publishes its own status here (`idle` observed on 2.1.220
    /// CLI sessions). It is authoritative and outranks anything AgentBar could
    /// infer from process liveness. Absent on `claude-desktop` entries, which
    /// is why a missing value must never be read as idle.
    let status: String?

    enum CodingKeys: String, CodingKey {
        case pid, cwd, status
        case sessionID = "sessionId"
        case startedAtMilliseconds = "startedAt"
    }

    var startedAt: Date {
        Date(timeIntervalSince1970: startedAtMilliseconds / 1_000)
    }

    var reportedStatus: ClaudeSessionStatus {
        ClaudeSessionStatus(reported: status)
    }
}

/// The status Claude Code reports for one of its own sessions.
enum ClaudeSessionStatus: Hashable, Sendable {
    /// The session exists and is doing nothing — sitting at its prompt.
    case idle
    /// No status was published, or one AgentBar does not recognise.
    case unknown

    init(reported: String?) {
        switch reported?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "idle": self = .idle
        default: self = .unknown
        }
    }
}

/// Reconciles AgentBar's inferred session state with the status Claude Code
/// reports for itself.
///
/// An interactive `claude` session left open at its prompt keeps its process
/// alive, so the liveness check in `session(at:processIsRunning:)` never demotes
/// it and the card sat in **Working now** indefinitely. The registry entry says
/// `status: "idle"` the whole time; this trusts that over the inference.
enum ClaudeSessionStatusPolicy {
    /// Only ever demotes self-driven progress. A session that needs a human, has
    /// failed, or is already finished keeps the state it has — an idle status
    /// must never be able to hide an approval prompt or an error.
    static func resolvedState(
        inferred: AgentState,
        reported: ClaudeSessionStatus
    ) -> AgentState {
        guard reported == .idle, inferred.isWorking else { return inferred }
        return .inactive
    }

    /// The activity line describes work in progress, so it goes when the work
    /// does. Keeping "Session started" on an idle card is what made the stale
    /// row look live.
    static func resolvedActivity(
        inferredState: AgentState,
        resolvedState: AgentState,
        activity: String?
    ) -> String? {
        resolvedState == inferredState ? activity : nil
    }
}

struct ClaudeRuntimeMetadata: Hashable, Sendable {
    let pid: Int
    let model: String?
    let effort: String?
}

enum ClaudeProcessMetadataParser {
    static func parse(_ processList: String) -> [Int: ClaudeRuntimeMetadata] {
        var result: [Int: ClaudeRuntimeMetadata] = [:]
        for rawLine in processList.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let space = line.firstIndex(where: \.isWhitespace),
                  let pid = Int(line[..<space]) else { continue }
            let command = String(line[space...]).trimmingCharacters(in: .whitespaces)
            guard command.contains("/claude"),
                  command.contains("--output-format stream-json") else { continue }
            result[pid] = ClaudeRuntimeMetadata(
                pid: pid,
                model: option("model", in: command),
                effort: option("effort", in: command)
            )
        }
        return result
    }

    private static func option(_ name: String, in command: String) -> String? {
        for marker in ["--\(name)=", "--\(name) "] {
            guard let range = command.range(of: marker) else { continue }
            let suffix = command[range.upperBound...]
            let value = suffix.prefix { !$0.isWhitespace }
            if !value.isEmpty { return String(value) }
        }
        return nil
    }
}

private func normalized(_ value: String?) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
          !value.isEmpty else { return nil }
    return value
}
