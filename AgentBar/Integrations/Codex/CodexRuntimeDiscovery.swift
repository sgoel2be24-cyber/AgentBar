import Foundation

enum CodexObserverSettings {
    static let enabledKey = "codexAppServerObserverEnabled"
    static let binaryPathKey = "codexAppServerBinaryPath"
    static let recentThreadLimit = 12
    static let refreshSeconds: TimeInterval = 60
}

enum CodexRuntimeDiscovery {
    static func selectedBinary(
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> URL? {
        var candidates: [URL] = []
        if let configured = normalized(defaults.string(forKey: CodexObserverSettings.binaryPathKey)) {
            candidates.append(URL(fileURLWithPath: configured))
        }

        let home = fileManager.homeDirectoryForCurrentUser
        candidates.append(home.appendingPathComponent(".local/bin/codex"))
        candidates.append(URL(fileURLWithPath: "/opt/homebrew/bin/codex"))
        candidates.append(URL(fileURLWithPath: "/usr/local/bin/codex"))

        return candidates.first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    static func version(from userAgent: String) -> String? {
        guard let range = userAgent.range(
            of: #"Codex Desktop/([^ ]+)"#,
            options: .regularExpression
        ) else { return nil }
        let match = String(userAgent[range])
        return match.split(separator: "/", maxSplits: 1).last.map(String.init)
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}

