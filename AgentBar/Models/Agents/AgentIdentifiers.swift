import Foundation

/// Identifier of the account/quota provider behind a session.
///
/// Modelled as a `RawRepresentable` struct rather than an enum so a runtime-discovered
/// harness does not force an exhaustive switch in every consumer. Unknown providers
/// degrade to their raw identifier instead of being dropped.
struct ProviderID: RawRepresentable, Hashable, Sendable, Codable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    static let codex = ProviderID("codex")
    static let claude = ProviderID("claude")
    static let gemini = ProviderID("gemini")
    static let copilot = ProviderID("copilot")
    static let cursor = ProviderID("cursor")
    static let opencode = ProviderID("opencode")
    static let zai = ProviderID("zai")
    static let hermes = ProviderID("hermes")
    static let buzz = ProviderID("buzz")
    static let antigravity = ProviderID("antigravity")

    private static let displayNames: [ProviderID: String] = [
        .codex: "Codex",
        .claude: "Claude",
        .gemini: "Gemini",
        .copilot: "Copilot",
        .cursor: "Cursor",
        .opencode: "OpenCode",
        .zai: "Z.ai",
        .hermes: "Hermes",
        .buzz: "Buzz",
        .antigravity: "Antigravity"
    ]

    var displayName: String {
        Self.displayNames[self] ?? rawValue
    }
}

/// Identifier of the concrete harness runtime that produced a session.
///
/// Separate from ``ProviderID`` because one provider can expose several harnesses
/// (Codex CLI and the ChatGPT-bundled Codex build share `~/.codex` but are not
/// protocol-interchangeable).
struct HarnessID: RawRepresentable, Hashable, Sendable, Codable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    static let codexCLI = HarnessID("codex-cli")
    static let codexDesktop = HarnessID("codex-desktop")
    static let codexAppServer = HarnessID("codex-app-server")
    /// Lifecycle hooks do not identify whether the owning UI is CLI or Desktop.
    static let codexRuntime = HarnessID("codex-runtime")
    static let claudeCode = HarnessID("claude-code")
    static let geminiCLI = HarnessID("gemini-cli")
    static let openCodeCLI = HarnessID("opencode-cli")
    /// Cursor's in-editor agent/chat composer.
    static let cursorComposer = HarnessID("cursor-composer")
    /// One managed agent inside the Buzz desktop app.
    static let hermes = HarnessID("hermes")
    static let buzzAgent = HarnessID("buzz-agent")
    /// Google's Antigravity IDE.
    static let antigravityIDE = HarnessID("antigravity-ide")

    private static let displayNames: [HarnessID: String] = [
        .codexCLI: "Codex",
        .codexDesktop: "Codex Desktop",
        .codexAppServer: "Codex App Server",
        .codexRuntime: "Codex",
        .claudeCode: "Claude Code",
        .geminiCLI: "Gemini CLI",
        .openCodeCLI: "OpenCode",
        .cursorComposer: "Cursor",
        .hermes: "Hermes",
        .buzzAgent: "Buzz",
        .antigravityIDE: "Antigravity"
    ]

    var displayName: String {
        Self.displayNames[self] ?? rawValue
    }
}

/// Identifier of one adapter instance. Quota access and approval ownership are
/// separate control planes, so a provider can have several integrations
/// (`codex.hooks` resolves permissions, `codex.appserver` reads quota).
struct IntegrationID: RawRepresentable, Hashable, Sendable, Codable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    static let codexHooks = IntegrationID("codex.hooks")
    static let codexAppServer = IntegrationID("codex.appserver")
    static let codexLocalSession = IntegrationID("codex.local-session")
    static let claudeHooks = IntegrationID("claude.hooks")
    static let claudeStatusLine = IntegrationID("claude.statusline")
    static let claudeLocalSession = IntegrationID("claude.local-session")
    static let geminiNotifications = IntegrationID("gemini.notifications")
    /// Cursor's account endpoints (`/api/usage-summary`, `/api/auth/stripe`).
    static let cursorAccount = IntegrationID("cursor.account")
    /// Cursor's local editor state store, read content-blind for session
    /// metadata only.
    static let cursorLocalSession = IntegrationID("cursor.local-session")
    /// Buzz's local managed-agent registry and pid directory.
    static let hermesLocalSessions = IntegrationID("hermes.local-sessions")
    static let buzzLocalAgents = IntegrationID("buzz.local-agents")
    /// Antigravity's local conversation databases, read content-blind.
    static let antigravityLocalSession = IntegrationID("antigravity.local-session")
    /// Antigravity's loopback language-server RPC, which reports quota.
    static let antigravityLocalService = IntegrationID("antigravity.local-service")

    /// The pre-migration `UsageProviderProtocol` pipeline, projected into the new
    /// quota contracts by ``QuotaProjection``.
    static let legacyUsageProviders = IntegrationID("legacy.usage-providers")

    /// Deterministic in-app sample data. Never produced by a live adapter.
    static let fixtures = IntegrationID("fixtures")
}

struct SessionID: RawRepresentable, Hashable, Sendable, Codable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }
}

struct RequestID: RawRepresentable, Hashable, Sendable, Codable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }
}

struct EventID: RawRepresentable, Hashable, Sendable, Codable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }
}

/// How much AgentBar trusts a value it is displaying.
///
/// The product rule is that stale or estimated data is labelled rather than
/// silently rendered as if it were authoritative, and missing data is shown as
/// unavailable rather than as zero.
enum DataConfidence: String, Hashable, Sendable, Codable, CaseIterable {
    case exact
    case estimated
    case stale
    case unavailable

    var displayName: String {
        switch self {
        case .exact: "Exact"
        case .estimated: "Estimated"
        case .stale: "Stale"
        case .unavailable: "Unavailable"
        }
    }

    /// Whether the value may be presented without a qualifying badge.
    var isAuthoritative: Bool {
        self == .exact
    }
}

/// Where a session observation came from and how much it can be trusted.
struct SourceProvenance: Hashable, Sendable, Codable {
    let confidence: DataConfidence
    let integration: IntegrationID
    let observedAt: Date

    init(confidence: DataConfidence, integration: IntegrationID, observedAt: Date) {
        self.confidence = confidence
        self.integration = integration
        self.observedAt = observedAt
    }

    var displayName: String {
        "\(confidence.displayName) · \(integration.rawValue)"
    }
}
