import Foundation

struct AgentHookSourceStatus: Equatable {
    let isConfigured: Bool
    let detail: String
}

struct AgentHookConfigurationStatus: Equatable {
    let codex: AgentHookSourceStatus
    let claude: AgentHookSourceStatus
    let checkedAt: Date

    static let unknown = AgentHookConfigurationStatus(
        codex: AgentHookSourceStatus(
            isConfigured: false,
            detail: "Not checked yet."
        ),
        claude: AgentHookSourceStatus(
            isConfigured: false,
            detail: "Not checked yet."
        ),
        checkedAt: .distantPast
    )
}

struct AgentHookConfigurationChecker {
    private let fileManager: FileManager
    private let codexConfigURL: URL
    private let claudeConfigURLs: [URL]

    init(
        fileManager: FileManager = .default,
        codexConfigURL: URL? = nil,
        claudeConfigURLs: [URL]? = nil
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.fileManager = fileManager
        self.codexConfigURL = codexConfigURL ?? home.appendingPathComponent(".codex/config.toml")
        self.claudeConfigURLs = claudeConfigURLs ?? [
            home.appendingPathComponent(".claude/settings.json"),
            home.appendingPathComponent(".claude/hooks/config.json")
        ]
    }

    func check(now: Date = Date()) -> AgentHookConfigurationStatus {
        AgentHookConfigurationStatus(
            codex: checkCodexConfig(),
            claude: checkClaudeConfig(),
            checkedAt: now
        )
    }

    private func checkCodexConfig() -> AgentHookSourceStatus {
        guard fileManager.fileExists(atPath: codexConfigURL.path) else {
            return AgentHookSourceStatus(
                isConfigured: false,
                detail: "Codex config file not found."
            )
        }

        guard let content = try? String(contentsOf: codexConfigURL, encoding: .utf8) else {
            return AgentHookSourceStatus(
                isConfigured: false,
                detail: "Codex config exists but could not be read."
            )
        }

        let lines = content.components(separatedBy: .newlines)
        let firstTableIndex = lines.firstIndex { line in
            line.trimmingCharacters(in: .whitespaces).hasPrefix("[")
        } ?? lines.count
        let topLevelContent = lines.prefix(firstTableIndex).joined(separator: "\n")

        let hasNotifySetting = topLevelContent.range(
            of: #"(?m)^\s*notify\s*="#,
            options: .regularExpression
        ) != nil
        let hasAgentBarCommand = topLevelContent.contains("agentbar-codex-hook.sh")
            || topLevelContent.contains(".agentbar/events.sock")
            || topLevelContent.contains("AGENTBAR_SOCKET")

        if hasNotifySetting && hasAgentBarCommand {
            return AgentHookSourceStatus(
                isConfigured: true,
                detail: "Codex notify hook is configured for AgentBar."
            )
        }

        if hasNotifySetting {
            return AgentHookSourceStatus(
                isConfigured: false,
                detail: "Codex notify is configured, but AgentBar hook was not detected."
            )
        }

        return AgentHookSourceStatus(
            isConfigured: false,
            detail: "Codex notify hook is not configured."
        )
    }

    private func checkClaudeConfig() -> AgentHookSourceStatus {
        var readableConfigs: [String] = []
        for url in claudeConfigURLs where fileManager.fileExists(atPath: url.path) {
            if let content = try? String(contentsOf: url, encoding: .utf8) {
                readableConfigs.append(content)
            }
        }

        guard !readableConfigs.isEmpty else {
            return AgentHookSourceStatus(
                isConfigured: false,
                detail: "Claude hook config file was not found."
            )
        }

        let mergedContent = readableConfigs.joined(separator: "\n")
        let hasAgentBarCommand = mergedContent.contains("agentbar-hook.sh")
            || mergedContent.contains("agentbar-claude-bridge")
            || mergedContent.contains("claude-hook-notify-bridge.sh")
            || mergedContent.contains(".agentbar/events.sock")
            || mergedContent.contains(".agentbar/claude-hooks.sock")
            || mergedContent.contains("AGENTBAR_CLAUDE_HOOK_LOG")
            || mergedContent.contains(".claude/agentbar/hook-events.jsonl")

        if hasAgentBarCommand {
            return AgentHookSourceStatus(
                isConfigured: true,
                detail: "Claude hook command is configured for AgentBar."
            )
        }

        return AgentHookSourceStatus(
            isConfigured: false,
            detail: "Claude hooks exist, but AgentBar command was not detected."
        )
    }
}

// MARK: - Codex lifecycle hook readiness

/// Read-only audit of the modern Codex lifecycle-hook integration. This is kept
/// separate from the legacy `notify` checker because AgentBar must preserve an
/// existing notify command and use `hooks.json` for lifecycle and approvals.
struct CodexHookReadinessReport: Equatable {
    let hooksURL: URL
    let bridgeCommand: String
    let hookFileExists: Bool
    let hookFeatureEnabled: Bool
    let existingNotifyConfigured: Bool
    let installedEvents: Set<String>
    let missingEvents: Set<String>
    let trust: HookTrustState
    let detail: String
    let checkedAt: Date

    static let unknown = CodexHookReadinessReport(
        hooksURL: URL(fileURLWithPath: "/.codex/hooks.json"),
        bridgeCommand: "agentbar-codex-bridge",
        hookFileExists: false,
        hookFeatureEnabled: true,
        existingNotifyConfigured: false,
        installedEvents: [],
        missingEvents: CodexHookReadinessAuditor.requiredEvents,
        trust: .notInstalled,
        detail: "Not checked yet.",
        checkedAt: .distantPast
    )

    var hasCompleteDefinition: Bool {
        hookFileExists && missingEvents.isEmpty
    }

    var statusLabel: String {
        if !hookFeatureEnabled { return "Hooks disabled" }
        if hasCompleteDefinition { return "Installed · trust review required" }
        if hookFileExists { return "Incomplete setup" }
        return "Not installed"
    }
}

struct CodexHookReadinessAuditor {
    static let requiredEvents: Set<String> = [
        "SessionStart",
        "SessionEnd",
        "UserPromptSubmit",
        "PermissionRequest",
        "SubagentStart",
        "SubagentStop",
        "Stop"
    ]

    private let fileManager: FileManager
    private let configURL: URL
    private let hooksURL: URL
    private let bridgeCommand: String

    init(
        fileManager: FileManager = .default,
        homeDirectory: URL? = nil,
        configURL: URL? = nil,
        hooksURL: URL? = nil,
        bridgeCommand: String? = nil
    ) {
        let home = homeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        self.fileManager = fileManager
        self.configURL = configURL ?? home.appendingPathComponent(".codex/config.toml")
        self.hooksURL = hooksURL ?? home.appendingPathComponent(".codex/hooks.json")
        self.bridgeCommand = bridgeCommand
            ?? home.appendingPathComponent(".agentbar/bin/agentbar-codex-bridge").path
    }

    func audit(now: Date = Date()) -> CodexHookReadinessReport {
        let config = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let featureEnabled = Self.hookFeatureEnabled(in: config)
        let hasNotify = Self.hasTopLevelNotify(in: config)
        let hookFileExists = fileManager.fileExists(atPath: hooksURL.path)
        let installedEvents = installedAgentBarEvents()
        let missingEvents = Self.requiredEvents.subtracting(installedEvents)

        let trust: HookTrustState
        let detail: String
        if !featureEnabled {
            trust = .disabled
            detail = "Codex lifecycle hooks are disabled in the active features settings."
        } else if !hookFileExists {
            trust = .notInstalled
            detail = "AgentBar lifecycle hooks have not been installed. Existing Codex notify settings will remain untouched."
        } else if missingEvents.isEmpty {
            trust = .installedUntrusted
            detail = "The complete AgentBar definition is present. Codex must still review and trust its exact definition in /hooks."
        } else {
            trust = .installedUntrusted
            detail = "A hooks file exists, but the AgentBar lifecycle definition is incomplete."
        }

        return CodexHookReadinessReport(
            hooksURL: hooksURL,
            bridgeCommand: bridgeCommand,
            hookFileExists: hookFileExists,
            hookFeatureEnabled: featureEnabled,
            existingNotifyConfigured: hasNotify,
            installedEvents: installedEvents,
            missingEvents: missingEvents,
            trust: trust,
            detail: detail,
            checkedAt: now
        )
    }

    /// Future installer input. Generating this value does not write it anywhere.
    func proposedHooksDocument() -> Data? {
        let ordinaryTimeout = 3
        // Leave a small transport margin after AgentBar's visible decision
        // deadline so an explicit abstention can reach Codex cleanly.
        let permissionTimeout = Int(PermissionDeadlinePolicy.defaultSeconds) + 5
        var hooks: [String: Any] = [:]

        for event in Self.requiredEvents.sorted() {
            let timeout = event == "PermissionRequest" ? permissionTimeout : ordinaryTimeout
            hooks[event] = [[
                "hooks": [[
                    "type": "command",
                    "command": bridgeCommand,
                    "timeout": timeout,
                    "statusMessage": event == "PermissionRequest"
                        ? "Waiting for AgentBar approval"
                        : "Updating AgentBar"
                ]]
            ]]
        }

        let document: [String: Any] = [
            "description": "Private local AgentBar lifecycle and permission bridge.",
            "hooks": hooks
        ]
        return try? JSONSerialization.data(
            withJSONObject: document,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private func installedAgentBarEvents() -> Set<String> {
        guard let data = try? Data(contentsOf: hooksURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else {
            return []
        }

        return Set(Self.requiredEvents.filter { event in
            guard let groups = hooks[event] as? [[String: Any]] else { return false }
            return groups.contains { group in
                guard let handlers = group["hooks"] as? [[String: Any]] else { return false }
                return handlers.contains { handler in
                    handler["type"] as? String == "command"
                        && handler["command"] as? String == bridgeCommand
                }
            }
        })
    }

    private static func hasTopLevelNotify(in config: String) -> Bool {
        for line in config.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { return false }
            if assignmentValue(named: "notify", in: trimmed) != nil { return true }
        }
        return false
    }

    private static func hookFeatureEnabled(in config: String) -> Bool {
        var inFeatures = false
        for line in config.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                inFeatures = trimmed == "[features]"
                continue
            }
            guard inFeatures,
                  let value = assignmentValue(named: "hooks", in: trimmed)?.lowercased() else {
                continue
            }
            return value != "false"
        }
        return true
    }

    private static func assignmentValue(named name: String, in line: String) -> String? {
        guard !line.hasPrefix("#"), let separator = line.firstIndex(of: "=") else { return nil }
        let key = line[..<separator].trimmingCharacters(in: .whitespaces)
        guard key == name else { return nil }
        return line[line.index(after: separator)...]
            .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum CodexHookInstallAction: String, Equatable {
    case create
    case update
    case unchanged

    var displayName: String { rawValue.capitalized }
}

struct CodexHookInstallationPreview: Equatable {
    let hooksAction: CodexHookInstallAction
    let bridgeAction: CodexHookInstallAction
    let backupPaths: [URL]
    let preservesExistingHooks: Bool
    let preservesNotify: Bool
    let blockingIssue: String?

    static let unavailable = CodexHookInstallationPreview(
        hooksAction: .unchanged,
        bridgeAction: .unchanged,
        backupPaths: [],
        preservesExistingHooks: true,
        preservesNotify: true,
        blockingIssue: "Installation preview is not available yet."
    )

    var isReady: Bool { blockingIssue == nil }
}

/// Produces the exact merge and backup plan without writing anything. The later
/// install action will execute this reviewed plan only after explicit approval.
struct CodexHookInstallationPlanner {
    private let fileManager: FileManager
    private let hooksURL: URL
    private let bridgeSourceURL: URL?
    private let bridgeTargetURL: URL
    private let auditor: CodexHookReadinessAuditor

    init(
        fileManager: FileManager = .default,
        homeDirectory: URL? = nil,
        hooksURL: URL? = nil,
        bridgeSourceURL: URL?,
        bridgeTargetURL: URL? = nil
    ) {
        let home = homeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        let target = bridgeTargetURL
            ?? home.appendingPathComponent(".agentbar/bin/agentbar-codex-bridge")
        let hooks = hooksURL ?? home.appendingPathComponent(".codex/hooks.json")
        self.fileManager = fileManager
        self.hooksURL = hooks
        self.bridgeSourceURL = bridgeSourceURL
        self.bridgeTargetURL = target
        self.auditor = CodexHookReadinessAuditor(
            fileManager: fileManager,
            homeDirectory: home,
            hooksURL: hooks,
            bridgeCommand: target.path
        )
    }

    func preview() -> CodexHookInstallationPreview {
        guard let bridgeSourceURL,
              let bridgeSource = try? Data(contentsOf: bridgeSourceURL) else {
            return CodexHookInstallationPreview(
                hooksAction: .unchanged,
                bridgeAction: .unchanged,
                backupPaths: [],
                preservesExistingHooks: true,
                preservesNotify: true,
                blockingIssue: "The bundled Codex bridge launcher is missing."
            )
        }

        let existingHooks = try? Data(contentsOf: hooksURL)
        let mergedHooks: Data
        do {
            mergedHooks = try renderMergedHooks(existing: existingHooks)
        } catch {
            return CodexHookInstallationPreview(
                hooksAction: .unchanged,
                bridgeAction: action(existingAt: bridgeTargetURL, desired: bridgeSource),
                backupPaths: [],
                preservesExistingHooks: true,
                preservesNotify: true,
                blockingIssue: "The existing hooks.json is not valid JSON, so AgentBar will not alter it."
            )
        }

        let hooksAction = action(existing: existingHooks, desired: mergedHooks)
        let bridgeAction = action(existingAt: bridgeTargetURL, desired: bridgeSource)
        var backups: [URL] = []
        if hooksAction == .update { backups.append(hooksURL) }
        if bridgeAction == .update { backups.append(bridgeTargetURL) }
        return CodexHookInstallationPreview(
            hooksAction: hooksAction,
            bridgeAction: bridgeAction,
            backupPaths: backups,
            preservesExistingHooks: true,
            preservesNotify: true,
            blockingIssue: nil
        )
    }

    func renderMergedHooks(existing: Data?) throws -> Data {
        let proposedData = auditor.proposedHooksDocument() ?? Data()
        guard let proposedRoot = try JSONSerialization.jsonObject(with: proposedData) as? [String: Any],
              let proposedHooks = proposedRoot["hooks"] as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }

        var root: [String: Any]
        if let existing, !existing.isEmpty {
            guard let decoded = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            root = decoded
        } else {
            root = ["description": "Private local Codex hooks."]
        }

        var hooks: [String: Any]
        if let existingHooks = root["hooks"] {
            guard let dictionary = existingHooks as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            hooks = dictionary
        } else {
            hooks = [:]
        }

        for event in CodexHookReadinessAuditor.requiredEvents.sorted() {
            var groups = hooks[event] as? [[String: Any]] ?? []
            let alreadyInstalled = groups.contains { group in
                guard let handlers = group["hooks"] as? [[String: Any]] else { return false }
                return handlers.contains { handler in
                    handler["type"] as? String == "command"
                        && handler["command"] as? String == bridgeTargetURL.path
                }
            }
            if !alreadyInstalled, let proposedGroups = proposedHooks[event] as? [[String: Any]] {
                groups.append(contentsOf: proposedGroups)
            }
            hooks[event] = groups
        }
        root["hooks"] = hooks
        return try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private func action(existingAt url: URL, desired: Data) -> CodexHookInstallAction {
        action(existing: try? Data(contentsOf: url), desired: desired)
    }

    private func action(existing: Data?, desired: Data) -> CodexHookInstallAction {
        guard let existing else { return .create }
        return existing == desired ? .unchanged : .update
    }
}

struct CodexHookInstallationResult: Equatable {
    let changedPaths: [URL]
    let backupRoot: URL?
    let hooksURL: URL
    let bridgeURL: URL
}

enum CodexHookInstallerError: LocalizedError {
    case blocked(String)
    case missingBridge
    case rollbackFailed(String)

    var errorDescription: String? {
        switch self {
        case .blocked(let reason): reason
        case .missingBridge: "The bundled Codex bridge launcher is missing."
        case .rollbackFailed(let reason): "Installation failed and rollback was incomplete: \(reason)"
        }
    }
}

/// Executes the already-previewed installation plan. It writes only the stable
/// launcher and user-level `hooks.json`; `config.toml` and its occupied `notify`
/// setting are never opened for writing.
struct CodexHookInstaller {
    private struct Snapshot {
        let data: Data?
        let permissions: NSNumber?
    }

    private let fileManager: FileManager
    private let homeDirectory: URL
    private let hooksURL: URL
    private let bridgeSourceURL: URL?
    private let bridgeTargetURL: URL
    private let planner: CodexHookInstallationPlanner

    init(
        fileManager: FileManager = .default,
        homeDirectory: URL? = nil,
        hooksURL: URL? = nil,
        bridgeSourceURL: URL?,
        bridgeTargetURL: URL? = nil
    ) {
        let home = homeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        let hooks = hooksURL ?? home.appendingPathComponent(".codex/hooks.json")
        let bridge = bridgeTargetURL
            ?? home.appendingPathComponent(".agentbar/bin/agentbar-codex-bridge")
        self.fileManager = fileManager
        self.homeDirectory = home
        self.hooksURL = hooks
        self.bridgeSourceURL = bridgeSourceURL
        self.bridgeTargetURL = bridge
        self.planner = CodexHookInstallationPlanner(
            fileManager: fileManager,
            homeDirectory: home,
            hooksURL: hooks,
            bridgeSourceURL: bridgeSourceURL,
            bridgeTargetURL: bridge
        )
    }

    func install(now: Date = Date()) throws -> CodexHookInstallationResult {
        let preview = planner.preview()
        if let issue = preview.blockingIssue {
            throw CodexHookInstallerError.blocked(issue)
        }
        guard let bridgeSourceURL,
              let desiredBridge = try? Data(contentsOf: bridgeSourceURL) else {
            throw CodexHookInstallerError.missingBridge
        }

        let hooksSnapshot = snapshot(at: hooksURL)
        let bridgeSnapshot = snapshot(at: bridgeTargetURL)
        let desiredHooks = try planner.renderMergedHooks(existing: hooksSnapshot.data)
        let changedPaths = [
            preview.bridgeAction == .unchanged ? nil : bridgeTargetURL,
            preview.hooksAction == .unchanged ? nil : hooksURL
        ].compactMap { $0 }

        if changedPaths.isEmpty {
            try setPermissions(0o700, at: bridgeTargetURL)
            try setPermissions(0o600, at: hooksURL)
            return CodexHookInstallationResult(
                changedPaths: [],
                backupRoot: nil,
                hooksURL: hooksURL,
                bridgeURL: bridgeTargetURL
            )
        }

        let backupRoot = try createBackupsIfNeeded(
            preview: preview,
            hooksSnapshot: hooksSnapshot,
            bridgeSnapshot: bridgeSnapshot,
            now: now
        )

        do {
            if preview.bridgeAction != .unchanged {
                try write(desiredBridge, to: bridgeTargetURL, permissions: 0o700)
            }
            if preview.hooksAction != .unchanged {
                try write(desiredHooks, to: hooksURL, permissions: 0o600)
            }
        } catch {
            do {
                try restore(bridgeSnapshot, at: bridgeTargetURL)
                try restore(hooksSnapshot, at: hooksURL)
            } catch let rollbackError {
                throw CodexHookInstallerError.rollbackFailed(rollbackError.localizedDescription)
            }
            throw error
        }

        return CodexHookInstallationResult(
            changedPaths: changedPaths,
            backupRoot: backupRoot,
            hooksURL: hooksURL,
            bridgeURL: bridgeTargetURL
        )
    }

    private func snapshot(at url: URL) -> Snapshot {
        let data = try? Data(contentsOf: url)
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        return Snapshot(data: data, permissions: attributes?[.posixPermissions] as? NSNumber)
    }

    private func createBackupsIfNeeded(
        preview: CodexHookInstallationPreview,
        hooksSnapshot: Snapshot,
        bridgeSnapshot: Snapshot,
        now: Date
    ) throws -> URL? {
        guard !preview.backupPaths.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        var root = homeDirectory
            .appendingPathComponent(".agentbar/backups")
            .appendingPathComponent("codex-hooks-\(formatter.string(from: now))")
        if fileManager.fileExists(atPath: root.path) {
            root.appendPathExtension(String(UUID().uuidString.prefix(8)))
        }

        if preview.hooksAction == .update, let data = hooksSnapshot.data {
            try writeBackup(data, original: hooksURL, root: root, permissions: hooksSnapshot.permissions)
        }
        if preview.bridgeAction == .update, let data = bridgeSnapshot.data {
            try writeBackup(
                data,
                original: bridgeTargetURL,
                root: root,
                permissions: bridgeSnapshot.permissions
            )
        }
        return root
    }

    private func writeBackup(
        _ data: Data,
        original: URL,
        root: URL,
        permissions: NSNumber?
    ) throws {
        let prefix = homeDirectory.path.hasSuffix("/")
            ? homeDirectory.path
            : homeDirectory.path + "/"
        guard original.path.hasPrefix(prefix) else {
            throw CodexHookInstallerError.blocked("A backup target resolved outside the user home directory.")
        }
        let relativePath = String(original.path.dropFirst(prefix.count))
        let backupURL = root.appendingPathComponent(relativePath)
        try write(data, to: backupURL, permissions: permissions?.intValue ?? 0o600)
    }

    private func write(_ data: Data, to url: URL, permissions: Int) throws {
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
        try setPermissions(permissions, at: url)
    }

    private func setPermissions(_ permissions: Int, at url: URL) throws {
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: permissions)],
            ofItemAtPath: url.path
        )
    }

    private func restore(_ snapshot: Snapshot, at url: URL) throws {
        if let data = snapshot.data {
            try write(data, to: url, permissions: snapshot.permissions?.intValue ?? 0o600)
        } else if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }
}

// MARK: - Claude Code lifecycle hook readiness and installation

struct ClaudeHookReadinessReport: Equatable {
    let settingsURL: URL
    let bridgeCommand: String
    let settingsFileExists: Bool
    let hooksDisabled: Bool
    let installedEvents: Set<String>
    let missingEvents: Set<String>
    let detail: String
    let checkedAt: Date

    static let unknown = ClaudeHookReadinessReport(
        settingsURL: URL(fileURLWithPath: "/.claude/settings.json"),
        bridgeCommand: "agentbar-claude-bridge",
        settingsFileExists: false,
        hooksDisabled: false,
        installedEvents: [],
        missingEvents: ClaudeHookReadinessAuditor.requiredEvents,
        detail: "Not checked yet.",
        checkedAt: .distantPast
    )

    var hasCompleteDefinition: Bool {
        settingsFileExists && !hooksDisabled && missingEvents.isEmpty
    }

    var statusLabel: String {
        if hooksDisabled { return "Hooks disabled" }
        if hasCompleteDefinition { return "Installed" }
        if settingsFileExists && !installedEvents.isEmpty { return "Incomplete setup" }
        return "Not installed"
    }
}

struct ClaudeHookReadinessAuditor {
    static let requiredEvents: Set<String> = [
        "SessionStart",
        "SessionEnd",
        "UserPromptSubmit",
        "PermissionRequest",
        "SubagentStart",
        "SubagentStop",
        "Stop"
    ]

    private let fileManager: FileManager
    private let settingsURL: URL
    private let bridgeCommand: String

    init(
        fileManager: FileManager = .default,
        homeDirectory: URL? = nil,
        settingsURL: URL? = nil,
        bridgeCommand: String? = nil
    ) {
        let home = homeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        self.fileManager = fileManager
        self.settingsURL = settingsURL ?? home.appendingPathComponent(".claude/settings.json")
        self.bridgeCommand = bridgeCommand
            ?? home.appendingPathComponent(".agentbar/bin/agentbar-claude-bridge").path
    }

    func audit(now: Date = Date()) -> ClaudeHookReadinessReport {
        let exists = fileManager.fileExists(atPath: settingsURL.path)
        let root = decodedRoot()
        let disabled = root?["disableAllHooks"] as? Bool == true
        let installed = installedAgentBarEvents(in: root)
        let missing = Self.requiredEvents.subtracting(installed)

        let detail: String
        if disabled {
            detail = "Claude Code has disableAllHooks enabled. AgentBar will not change that setting."
        } else if missing.isEmpty, exists {
            detail = "The complete private Claude Code lifecycle and permission bridge is installed."
        } else if !installed.isEmpty {
            detail = "Claude Code has a partial AgentBar hook definition."
        } else {
            detail = "AgentBar lifecycle and permission hooks have not been installed for Claude Code."
        }

        return ClaudeHookReadinessReport(
            settingsURL: settingsURL,
            bridgeCommand: bridgeCommand,
            settingsFileExists: exists,
            hooksDisabled: disabled,
            installedEvents: installed,
            missingEvents: missing,
            detail: detail,
            checkedAt: now
        )
    }

    func proposedHooks() -> [String: Any] {
        let ordinaryTimeout = 3
        let permissionTimeout = Int(PermissionDeadlinePolicy.defaultSeconds) + 5
        var hooks: [String: Any] = [:]
        for event in Self.requiredEvents.sorted() {
            hooks[event] = [[
                "hooks": [[
                    "type": "command",
                    "command": bridgeCommand,
                    "timeout": event == "PermissionRequest" ? permissionTimeout : ordinaryTimeout,
                    "statusMessage": event == "PermissionRequest"
                        ? "Waiting for AgentBar approval"
                        : "Updating AgentBar"
                ]]
            ]]
        }
        return hooks
    }

    private func decodedRoot() -> [String: Any]? {
        guard let data = try? Data(contentsOf: settingsURL), !data.isEmpty else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func installedAgentBarEvents(in root: [String: Any]?) -> Set<String> {
        guard let hooks = root?["hooks"] as? [String: Any] else { return [] }
        return Set(Self.requiredEvents.filter { event in
            guard let groups = hooks[event] as? [[String: Any]] else { return false }
            return groups.contains { group in
                guard let handlers = group["hooks"] as? [[String: Any]] else { return false }
                return handlers.contains { handler in
                    handler["type"] as? String == "command"
                        && handler["command"] as? String == bridgeCommand
                }
            }
        })
    }
}

struct ClaudeHookInstallationPreview: Equatable {
    let settingsAction: CodexHookInstallAction
    let bridgeAction: CodexHookInstallAction
    let backupPaths: [URL]
    let preservesExistingSettings: Bool
    let blockingIssue: String?

    static let unavailable = ClaudeHookInstallationPreview(
        settingsAction: .unchanged,
        bridgeAction: .unchanged,
        backupPaths: [],
        preservesExistingSettings: true,
        blockingIssue: "Installation preview is not available yet."
    )

    var isReady: Bool { blockingIssue == nil }
}

struct ClaudeHookInstallationPlanner {
    private let fileManager: FileManager
    private let settingsURL: URL
    private let bridgeSourceURL: URL?
    private let bridgeTargetURL: URL
    private let auditor: ClaudeHookReadinessAuditor

    init(
        fileManager: FileManager = .default,
        homeDirectory: URL? = nil,
        settingsURL: URL? = nil,
        bridgeSourceURL: URL?,
        bridgeTargetURL: URL? = nil
    ) {
        let home = homeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        let settings = settingsURL ?? home.appendingPathComponent(".claude/settings.json")
        let bridge = bridgeTargetURL
            ?? home.appendingPathComponent(".agentbar/bin/agentbar-claude-bridge")
        self.fileManager = fileManager
        self.settingsURL = settings
        self.bridgeSourceURL = bridgeSourceURL
        self.bridgeTargetURL = bridge
        self.auditor = ClaudeHookReadinessAuditor(
            fileManager: fileManager,
            homeDirectory: home,
            settingsURL: settings,
            bridgeCommand: bridge.path
        )
    }

    func preview() -> ClaudeHookInstallationPreview {
        guard let bridgeSourceURL,
              let bridgeSource = try? Data(contentsOf: bridgeSourceURL) else {
            return ClaudeHookInstallationPreview(
                settingsAction: .unchanged,
                bridgeAction: .unchanged,
                backupPaths: [],
                preservesExistingSettings: true,
                blockingIssue: "The bundled Claude Code bridge launcher is missing."
            )
        }

        let existingSettings = try? Data(contentsOf: settingsURL)
        let mergedSettings: Data
        do {
            mergedSettings = try renderMergedSettings(existing: existingSettings)
        } catch {
            return ClaudeHookInstallationPreview(
                settingsAction: .unchanged,
                bridgeAction: action(existingAt: bridgeTargetURL, desired: bridgeSource),
                backupPaths: [],
                preservesExistingSettings: true,
                blockingIssue: "The existing Claude settings.json is not a valid JSON object, so AgentBar will not alter it."
            )
        }

        let settingsAction = action(existing: existingSettings, desired: mergedSettings)
        let bridgeAction = action(existingAt: bridgeTargetURL, desired: bridgeSource)
        var backups: [URL] = []
        if settingsAction == .update { backups.append(settingsURL) }
        if bridgeAction == .update { backups.append(bridgeTargetURL) }
        return ClaudeHookInstallationPreview(
            settingsAction: settingsAction,
            bridgeAction: bridgeAction,
            backupPaths: backups,
            preservesExistingSettings: true,
            blockingIssue: nil
        )
    }

    func renderMergedSettings(existing: Data?) throws -> Data {
        var root: [String: Any]
        if let existing, !existing.isEmpty {
            guard let decoded = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            root = decoded
        } else {
            root = [:]
        }

        var hooks: [String: Any]
        if let existingHooks = root["hooks"] {
            guard let dictionary = existingHooks as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            hooks = dictionary
        } else {
            hooks = [:]
        }

        let proposedHooks = auditor.proposedHooks()
        for event in ClaudeHookReadinessAuditor.requiredEvents.sorted() {
            var groups = hooks[event] as? [[String: Any]] ?? []
            let alreadyInstalled = groups.contains { group in
                guard let handlers = group["hooks"] as? [[String: Any]] else { return false }
                return handlers.contains { handler in
                    handler["type"] as? String == "command"
                        && handler["command"] as? String == bridgeTargetURL.path
                }
            }
            if !alreadyInstalled, let proposedGroups = proposedHooks[event] as? [[String: Any]] {
                groups.append(contentsOf: proposedGroups)
            }
            hooks[event] = groups
        }
        root["hooks"] = hooks
        return try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private func action(existingAt url: URL, desired: Data) -> CodexHookInstallAction {
        action(existing: try? Data(contentsOf: url), desired: desired)
    }

    private func action(existing: Data?, desired: Data) -> CodexHookInstallAction {
        guard let existing else { return .create }
        return existing == desired ? .unchanged : .update
    }
}

struct ClaudeHookInstallationResult: Equatable {
    let changedPaths: [URL]
    let backupRoot: URL?
    let settingsURL: URL
    let bridgeURL: URL
}

enum ClaudeHookInstallerError: LocalizedError {
    case blocked(String)
    case missingBridge
    case rollbackFailed(String)

    var errorDescription: String? {
        switch self {
        case .blocked(let reason): reason
        case .missingBridge: "The bundled Claude Code bridge launcher is missing."
        case .rollbackFailed(let reason): "Installation failed and rollback was incomplete: \(reason)"
        }
    }
}

struct ClaudeHookInstaller {
    private struct Snapshot {
        let data: Data?
        let permissions: NSNumber?
    }

    private let fileManager: FileManager
    private let homeDirectory: URL
    private let settingsURL: URL
    private let bridgeSourceURL: URL?
    private let bridgeTargetURL: URL
    private let planner: ClaudeHookInstallationPlanner

    init(
        fileManager: FileManager = .default,
        homeDirectory: URL? = nil,
        settingsURL: URL? = nil,
        bridgeSourceURL: URL?,
        bridgeTargetURL: URL? = nil
    ) {
        let home = homeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        let settings = settingsURL ?? home.appendingPathComponent(".claude/settings.json")
        let bridge = bridgeTargetURL
            ?? home.appendingPathComponent(".agentbar/bin/agentbar-claude-bridge")
        self.fileManager = fileManager
        self.homeDirectory = home
        self.settingsURL = settings
        self.bridgeSourceURL = bridgeSourceURL
        self.bridgeTargetURL = bridge
        self.planner = ClaudeHookInstallationPlanner(
            fileManager: fileManager,
            homeDirectory: home,
            settingsURL: settings,
            bridgeSourceURL: bridgeSourceURL,
            bridgeTargetURL: bridge
        )
    }

    func install(now: Date = Date()) throws -> ClaudeHookInstallationResult {
        let preview = planner.preview()
        if let issue = preview.blockingIssue {
            throw ClaudeHookInstallerError.blocked(issue)
        }
        guard let bridgeSourceURL,
              let desiredBridge = try? Data(contentsOf: bridgeSourceURL) else {
            throw ClaudeHookInstallerError.missingBridge
        }

        let settingsSnapshot = snapshot(at: settingsURL)
        let bridgeSnapshot = snapshot(at: bridgeTargetURL)
        let desiredSettings = try planner.renderMergedSettings(existing: settingsSnapshot.data)
        let changedPaths = [
            preview.bridgeAction == .unchanged ? nil : bridgeTargetURL,
            preview.settingsAction == .unchanged ? nil : settingsURL
        ].compactMap { $0 }

        if changedPaths.isEmpty {
            try setPermissions(0o700, at: bridgeTargetURL)
            try setPermissions(0o600, at: settingsURL)
            return ClaudeHookInstallationResult(
                changedPaths: [],
                backupRoot: nil,
                settingsURL: settingsURL,
                bridgeURL: bridgeTargetURL
            )
        }

        let backupRoot = try createBackupsIfNeeded(
            preview: preview,
            settingsSnapshot: settingsSnapshot,
            bridgeSnapshot: bridgeSnapshot,
            now: now
        )

        do {
            if preview.bridgeAction != .unchanged {
                try write(desiredBridge, to: bridgeTargetURL, permissions: 0o700)
            }
            if preview.settingsAction != .unchanged {
                try write(desiredSettings, to: settingsURL, permissions: 0o600)
            }
        } catch {
            do {
                try restore(bridgeSnapshot, at: bridgeTargetURL)
                try restore(settingsSnapshot, at: settingsURL)
            } catch let rollbackError {
                throw ClaudeHookInstallerError.rollbackFailed(rollbackError.localizedDescription)
            }
            throw error
        }

        return ClaudeHookInstallationResult(
            changedPaths: changedPaths,
            backupRoot: backupRoot,
            settingsURL: settingsURL,
            bridgeURL: bridgeTargetURL
        )
    }

    private func snapshot(at url: URL) -> Snapshot {
        let data = try? Data(contentsOf: url)
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        return Snapshot(data: data, permissions: attributes?[.posixPermissions] as? NSNumber)
    }

    private func createBackupsIfNeeded(
        preview: ClaudeHookInstallationPreview,
        settingsSnapshot: Snapshot,
        bridgeSnapshot: Snapshot,
        now: Date
    ) throws -> URL? {
        guard !preview.backupPaths.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        var root = homeDirectory
            .appendingPathComponent(".agentbar/backups")
            .appendingPathComponent("claude-hooks-\(formatter.string(from: now))")
        if fileManager.fileExists(atPath: root.path) {
            root.appendPathExtension(String(UUID().uuidString.prefix(8)))
        }

        if preview.settingsAction == .update, let data = settingsSnapshot.data {
            try writeBackup(
                data,
                original: settingsURL,
                root: root,
                permissions: settingsSnapshot.permissions
            )
        }
        if preview.bridgeAction == .update, let data = bridgeSnapshot.data {
            try writeBackup(
                data,
                original: bridgeTargetURL,
                root: root,
                permissions: bridgeSnapshot.permissions
            )
        }
        return root
    }

    private func writeBackup(
        _ data: Data,
        original: URL,
        root: URL,
        permissions: NSNumber?
    ) throws {
        let prefix = homeDirectory.path.hasSuffix("/")
            ? homeDirectory.path
            : homeDirectory.path + "/"
        guard original.path.hasPrefix(prefix) else {
            throw ClaudeHookInstallerError.blocked("A backup target resolved outside the user home directory.")
        }
        let relativePath = String(original.path.dropFirst(prefix.count))
        let backupURL = root.appendingPathComponent(relativePath)
        try write(data, to: backupURL, permissions: permissions?.intValue ?? 0o600)
    }

    private func write(_ data: Data, to url: URL, permissions: Int) throws {
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
        try setPermissions(permissions, at: url)
    }

    private func setPermissions(_ permissions: Int, at url: URL) throws {
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: permissions)],
            ofItemAtPath: url.path
        )
    }

    private func restore(_ snapshot: Snapshot, at url: URL) throws {
        if let data = snapshot.data {
            try write(data, to: url, permissions: snapshot.permissions?.intValue ?? 0o600)
        } else if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }
}
