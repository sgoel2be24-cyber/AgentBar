import Foundation

/// What an adapter can actually do. Declared per integration so the UI never
/// presents an observer-only provider as if it could approve a request.
struct IntegrationCapabilities: OptionSet, Hashable, Sendable {
    let rawValue: Int

    init(rawValue: Int) {
        self.rawValue = rawValue
    }

    static let observesSessions = IntegrationCapabilities(rawValue: 1 << 0)
    static let observesSubagents = IntegrationCapabilities(rawValue: 1 << 1)
    static let observesPermissions = IntegrationCapabilities(rawValue: 1 << 2)
    static let resolvesPermissions = IntegrationCapabilities(rawValue: 1 << 3)
    static let readsExactQuota = IntegrationCapabilities(rawValue: 1 << 4)
    static let readsEstimatedUsage = IntegrationCapabilities(rawValue: 1 << 5)
    static let observesModelIdentity = IntegrationCapabilities(rawValue: 1 << 6)
    static let supportsAbstention = IntegrationCapabilities(rawValue: 1 << 7)
    static let reportsAppliedDecision = IntegrationCapabilities(rawValue: 1 << 8)
}

/// Codex binds hook trust to the exact command definition, so writing
/// configuration is not the same thing as a working integration.
enum HookTrustState: String, Hashable, Sendable, Codable, CaseIterable {
    case notRequired
    case notInstalled
    case installedUntrusted
    case trustedActive
    case trustedStale
    case disabled

    var displayName: String {
        switch self {
        case .notRequired: "Not required"
        case .notInstalled: "Not installed"
        case .installedUntrusted: "Installed — awaiting review in /hooks"
        case .trustedActive: "Trusted"
        case .trustedStale: "Trust stale — command changed"
        case .disabled: "Disabled"
        }
    }

    /// Only a trusted, active hook can be expected to deliver decisions.
    var canDeliverDecisions: Bool {
        self == .trustedActive
    }

    /// Installation is incomplete until the exact hook definition is reviewed.
    var needsUserAction: Bool {
        self == .installedUntrusted || self == .trustedStale
    }
}

/// Permission mode reported by the harness. `dontAsk` and `bypassPermissions`
/// mean AgentBar may never receive an approval hook, which must be visible
/// rather than presented as "no requests yet".
enum HarnessPermissionMode: String, Hashable, Sendable, Codable, CaseIterable {
    case ask
    case dontAsk
    case bypassPermissions
    case unknown

    var displayName: String {
        switch self {
        case .ask: "Asks for approval"
        case .dontAsk: "Does not ask"
        case .bypassPermissions: "Bypasses permissions"
        case .unknown: "Unknown"
        }
    }

    var deliversPermissionRequests: Bool {
        self == .ask
    }
}

/// The exact binary an integration is pinned to. Several Codex runtimes can share
/// one config home, so a path alone is not an identity.
struct RuntimeDescriptor: Hashable, Sendable {
    let binaryPath: URL
    let version: String
    let configHome: URL?
    let daemonVersion: String?

    init(binaryPath: URL, version: String, configHome: URL? = nil, daemonVersion: String? = nil) {
        self.binaryPath = binaryPath
        self.version = version
        self.configHome = configHome
        self.daemonVersion = daemonVersion
    }

    /// A running daemon built from a different version than the pinned CLI is a
    /// diagnostics warning, not a silent fallback.
    var hasVersionMismatch: Bool {
        guard let daemonVersion else { return false }
        return daemonVersion != version
    }

    var displayName: String {
        "\(binaryPath.lastPathComponent) \(version)"
    }
}

enum IntegrationStatus: Hashable, Sendable {
    case healthy
    case degraded(reason: String)
    case unavailable(reason: String)

    var displayName: String {
        switch self {
        case .healthy: "Healthy"
        case .degraded(let reason): "Degraded — \(reason)"
        case .unavailable(let reason): "Unavailable — \(reason)"
        }
    }

    var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }
}

/// Install/trust/runtime health of one adapter, surfaced in diagnostics so stale
/// data is explained instead of silently shown as zero.
struct IntegrationHealth: Identifiable, Hashable, Sendable {
    let integration: IntegrationID
    let provider: ProviderID
    let harness: HarnessID
    let capabilities: IntegrationCapabilities
    var runtime: RuntimeDescriptor?
    var trust: HookTrustState
    var permissionMode: HarnessPermissionMode
    var status: IntegrationStatus
    var lastEventAt: Date?
    var diagnostics: [String]

    var id: IntegrationID { integration }

    init(
        integration: IntegrationID,
        provider: ProviderID,
        harness: HarnessID,
        capabilities: IntegrationCapabilities,
        runtime: RuntimeDescriptor? = nil,
        trust: HookTrustState = .notInstalled,
        permissionMode: HarnessPermissionMode = .unknown,
        status: IntegrationStatus = .unavailable(reason: "Not configured"),
        lastEventAt: Date? = nil,
        diagnostics: [String] = []
    ) {
        self.integration = integration
        self.provider = provider
        self.harness = harness
        self.capabilities = capabilities
        self.runtime = runtime
        self.trust = trust
        self.permissionMode = permissionMode
        self.status = status
        self.lastEventAt = lastEventAt
        self.diagnostics = diagnostics
    }

    /// Whether AgentBar can honestly claim it will be asked before a tool runs.
    var canResolvePermissions: Bool {
        capabilities.contains(.resolvesPermissions)
            && trust.canDeliverDecisions
            && permissionMode.deliversPermissionRequests
    }
}
