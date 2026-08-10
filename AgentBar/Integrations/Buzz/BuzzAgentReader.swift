import Foundation

/// Reads Buzz's local managed-agent state.
///
/// Only two things are opened: `managed-agents.json` (through the allowlisted
/// ``BuzzAgentDefinition``) and the `agent-pids/` directory. The sibling
/// `logs/` directory holds full agent transcripts and is never touched.
struct BuzzAgentReader: Sendable {
    let agentsDirectory: URL
    /// Injected so liveness can be asserted in tests without spawning anything.
    let isProcessAlive: @Sendable (Int) -> Bool

    static let defaultAgentsDirectory: URL = {
        FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Application Support/xyz.block.buzz.app/agents"
            )
    }()

    init(
        agentsDirectory: URL = BuzzAgentReader.defaultAgentsDirectory,
        isProcessAlive: @escaping @Sendable (Int) -> Bool = BuzzAgentReader.processIsAlive
    ) {
        self.agentsDirectory = agentsDirectory
        self.isProcessAlive = isProcessAlive
    }

    var registryURL: URL {
        agentsDirectory.appendingPathComponent("managed-agents.json")
    }

    var pidDirectoryURL: URL {
        agentsDirectory.appendingPathComponent("agent-pids")
    }

    var isAvailable: Bool {
        FileManager.default.fileExists(atPath: registryURL.path)
    }

    /// `kill(pid, 0)` — the standard liveness probe. It sends no signal and
    /// cannot disturb the process.
    static let processIsAlive: @Sendable (Int) -> Bool = { pid in
        guard pid > 0 else { return false }
        // ESRCH means "no such process"; EPERM means it exists but is owned by
        // someone else, which still counts as alive.
        return kill(pid_t(pid), 0) == 0 || errno == EPERM
    }

    /// Agent definitions, or an empty array when Buzz is absent or the registry
    /// has a shape this build does not understand. Buzz owns this schema, so
    /// drift must degrade to "no Buzz agents" rather than to a broken popover.
    func readDefinitions() -> [BuzzAgentDefinition] {
        guard isAvailable,
              let data = try? Data(contentsOf: registryURL) else {
            return []
        }
        return (try? JSONDecoder().decode([BuzzAgentDefinition].self, from: data)) ?? []
    }

    /// Pids Buzz has recorded in `agent-pids/`, filtered to processes that are
    /// genuinely still alive.
    ///
    /// This corroborates `runtime_pid` in the registry: either source alone is a
    /// claim, and a pid that no longer resolves to a process is a stale claim.
    func readLivePIDs(from definitions: [BuzzAgentDefinition]) -> Set<Int> {
        var candidates = Set(definitions.compactMap(\.runtimePID))
        candidates.formUnion(pidsFromDirectory())
        return candidates.filter { isProcessAlive($0) }
    }

    private func pidsFromDirectory() -> Set<Int> {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: pidDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var pids: Set<Int> = []
        for entry in entries {
            // The pid may be the file's contents or, for a `<pid>` style name,
            // the name itself. Both are cheap to try and neither is content.
            if let raw = try? String(contentsOf: entry, encoding: .utf8),
               let pid = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
                pids.insert(pid)
            } else if let pid = Int(entry.deletingPathExtension().lastPathComponent) {
                pids.insert(pid)
            }
        }
        return pids
    }

    /// One pass: definitions plus the pids that are actually running.
    func read() -> (definitions: [BuzzAgentDefinition], livePIDs: Set<Int>) {
        let definitions = readDefinitions()
        return (definitions, readLivePIDs(from: definitions))
    }
}
