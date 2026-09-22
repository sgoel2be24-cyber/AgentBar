import Foundation

// MARK: - API Response Models

struct ClaudeOAuthCredentials: Decodable, Sendable {
    let claudeAiOauth: ClaudeOAuthToken
}

/// Whether Claude Code's stored sign-in can still authenticate a usage request.
enum ClaudeCredentialState: String, Hashable, Sendable, CaseIterable {
    case valid
    case expired
    case missing

    /// Shown in the footer. It names the fix, because the fix is not in
    /// AgentBar: the Claude Code CLI owns this credential and refreshes it.
    ///
    /// It says "the `claude` CLI" rather than "Claude Code" deliberately.
    /// Verified on 2026-08-11: the Claude desktop app bundles its own
    /// `claude-code` build, and running it does **not** refresh the
    /// `Claude Code-credentials` Keychain item — only the standalone CLI does.
    /// Telling a desktop-app user to "run Claude Code" would send them to
    /// something that cannot fix it.
    var statusMessage: String? {
        switch self {
        case .valid: nil
        case .expired: "Claude sign-in expired — run `claude` in a terminal to refresh"
        case .missing: "Claude usage unavailable — run `claude auth login` in a terminal"
        }
    }

    var canAuthenticate: Bool { self == .valid }
}

struct ClaudeOAuthToken: Decodable, Sendable {
    let accessToken: String
    /// Epoch milliseconds. Claude Code writes it alongside the token; AgentBar
    /// reads it so it can tell "signed out" from "signed in but stale".
    let expiresAt: Double?

    init(accessToken: String, expiresAt: Double? = nil) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
    }

    var expiryDate: Date? {
        guard let expiresAt, expiresAt > 0 else { return nil }
        return Date(timeIntervalSince1970: expiresAt / 1_000)
    }

    /// A token within this window of expiry is treated as already expired: the
    /// round trip would very likely land after it lapses.
    static let expiryGracePeriod: TimeInterval = 30

    func isExpired(at now: Date) -> Bool {
        guard let expiryDate else { return false }
        return now.addingTimeInterval(Self.expiryGracePeriod) >= expiryDate
    }
}

struct ClaudeUsageResponse: Decodable, Sendable {
    private let windows: [String: ClaudeUsageWindow]

    init(windows: [String: ClaudeUsageWindow] = [:]) {
        self.windows = windows
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        var parsed: [String: ClaudeUsageWindow] = [:]

        for key in container.allKeys {
            if let window = try? container.decode(ClaudeUsageWindow.self, forKey: key) {
                parsed[key.stringValue] = window
            }
        }
        self.windows = parsed
    }

    func mergedWindow(for baseKey: String) -> ClaudeUsageWindow? {
        if let exact = windows[baseKey] {
            return exact
        }

        let prefix = "\(baseKey)_"
        let candidates = windows
            .filter { $0.key.hasPrefix(prefix) }
            .map(\.value)
        guard !candidates.isEmpty else { return nil }

        let utilization = candidates.map(\.utilization).max() ?? 0
        let resetTime = candidates
            .compactMap { window -> (Date, String)? in
                guard let resetRaw = window.resets_at,
                      let resetDate = DateUtils.parseISO8601(resetRaw) else {
                    return nil
                }
                return (resetDate, resetRaw)
            }
            .sorted { $0.0 < $1.0 }
            .first?
            .1

        return ClaudeUsageWindow(utilization: utilization, resets_at: resetTime)
    }
}

struct ClaudeUsageWindow: Decodable, Sendable {
    let utilization: Double
    let resets_at: String?
}

// MARK: - Provider

final class ClaudeUsageProvider: UsageProviderProtocol, @unchecked Sendable {
    let serviceType: ServiceType = .claude

    private let session: URLSession
    private let credentialProvider: @Sendable () -> String?
    private let credentialState: @Sendable () -> ClaudeCredentialState
    private let defaults: UserDefaults

    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    private static let keychainService = "Claude Code-credentials"
    private static let tokenCacheLock = NSLock()
    private static let defaultCacheTTL: TimeInterval = 60
    private static let securityCLITimeout: TimeInterval = 2
    nonisolated(unsafe) private static var cachedCredential: ClaudeOAuthToken?
    nonisolated(unsafe) private static var tokenLastLookupAt: Date?
    typealias SecurityCLIProcessRuntime = CLIProcessRuntime
    nonisolated(unsafe) static var securityCLIRunner: @Sendable (_ timeout: TimeInterval) -> String? = { timeout in
        runSecurityCLICommand(timeout: timeout)
    }

    init(
        session: URLSession = .shared,
        credentialProvider: (@Sendable () -> String?)? = nil,
        credentialStateProvider: (@Sendable () -> ClaudeCredentialState)? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.session = session
        self.credentialProvider = credentialProvider ?? { Self.readKeychainTokenViaCLI() }
        // Only the real Keychain path can report an expiry. A caller that
        // supplies its own token is stating the credential is usable, so the
        // expiry short-circuit must not apply to it.
        if let credentialStateProvider {
            self.credentialState = credentialStateProvider
        } else if credentialProvider == nil {
            self.credentialState = { Self.credentialExpiry() }
        } else {
            self.credentialState = { ClaudeCredentialState.valid }
        }
        self.defaults = defaults
    }

    func isConfigured() async -> Bool {
        credentialProvider()?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    func fetchUsage() async throws -> UsageData {
        guard let token = credentialProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            return try cachedOrThrow(APIError.unauthorized)
        }

        // An expired token cannot succeed, and retrying it every refresh gets
        // the endpoint to rate-limit the account (observed: one 401 followed by
        // sustained 429s). Failing fast here keeps the cached values visible,
        // keeps the reason honest, and stops AgentBar hammering the API with a
        // credential it already knows is dead.
        if credentialState().canAuthenticate == false {
            return try cachedOrThrow(APIError.unauthorized)
        }

        var request = URLRequest(url: Self.usageURL, timeoutInterval: 10)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")

        let usageResponse: ClaudeUsageResponse
        do {
            let (data, response) = try await session.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                return try cachedOrThrow(APIError.invalidResponse)
            }

            guard (200...299).contains(httpResponse.statusCode) else {
                let error: APIError = httpResponse.statusCode == 401
                    ? .unauthorized : .httpError(httpResponse.statusCode)
                return try cachedOrThrow(error)
            }

            usageResponse = try JSONDecoder().decode(ClaudeUsageResponse.self, from: data)
        } catch {
            return try cachedOrThrow(error)
        }

        guard usageResponse.mergedWindow(for: "five_hour") != nil
            || usageResponse.mergedWindow(for: "seven_day") != nil else {
            return try cachedOrThrow(APIError.invalidResponse)
        }

        let fiveHour = resolveMetric(
            window: usageResponse.mergedWindow(for: "five_hour"),
            cacheKey: "claudeUsageCache.fiveHour"
        )
        let sevenDay = resolveMetric(
            window: usageResponse.mergedWindow(for: "seven_day"),
            cacheKey: "claudeUsageCache.sevenDay"
        )

        let planName = (defaults.string(forKey: "claudePlan")
            .flatMap { ClaudePlan(rawValue: $0) } ?? .pro).rawValue

        let isStale = fiveHour.isStale || sevenDay.isStale
        let observedAt: Date
        if isStale {
            observedAt = (defaults.object(forKey: "claudeUsageCache.observedAt") as? Double)
                .map(Date.init(timeIntervalSince1970:)) ?? .distantPast
        } else {
            observedAt = Date()
            defaults.set(observedAt.timeIntervalSince1970, forKey: "claudeUsageCache.observedAt")
        }
        return UsageData(
            service: .claude,
            fiveHourUsage: fiveHour.metric,
            weeklyUsage: sevenDay.metric.total > 0 ? sevenDay.metric : nil,
            lastUpdated: observedAt,
            isAvailable: true,
            planName: planName,
            isStale: isStale
        )
    }

    /// Returns cached usage data when available, otherwise re-throws the original error.
    /// This preserves valid 7d values when the API fails (e.g. token expiry overnight)
    /// but the 7d reset window hasn't passed yet.
    private func cachedOrThrow(_ error: Error) throws -> UsageData {
        let now = Date()
        let fiveHour = validCachedMetric(forKey: "claudeUsageCache.fiveHour", now: now)
        let sevenDay = validCachedMetric(forKey: "claudeUsageCache.sevenDay", now: now)

        guard fiveHour != nil || sevenDay != nil else { throw error }

        let zeroPercent = UsageMetric(used: 0, total: 0, unit: .percent, resetTime: nil)
        let planName = (defaults.string(forKey: "claudePlan")
            .flatMap { ClaudePlan(rawValue: $0) } ?? .pro).rawValue

        return UsageData(
            service: .claude,
            fiveHourUsage: fiveHour ?? zeroPercent,
            weeklyUsage: sevenDay,
            lastUpdated: (defaults.object(forKey: "claudeUsageCache.observedAt") as? Double)
                .map(Date.init(timeIntervalSince1970:)) ?? .distantPast,
            isAvailable: true,
            planName: planName,
            isStale: true
        )
    }

    private func resolveMetric(window: ClaudeUsageWindow?, cacheKey: String) -> (metric: UsageMetric, isStale: Bool) {
        let now = Date()
        let cached = validCachedMetric(forKey: cacheKey, now: now)

        guard let window else {
            return (cached ?? UsageMetric(used: 0, total: 0, unit: .percent, resetTime: nil), cached != nil)
        }

        let incoming = UsageMetric(
            used: window.utilization,
            total: 100,
            unit: .percent,
            resetTime: window.resets_at.flatMap { DateUtils.parseISO8601($0) }
        )

        if shouldPreferCachedMetric(cached, over: incoming, now: now) {
            return (cached!, true)
        }

        saveMetricCache(incoming, forKey: cacheKey)
        return (incoming, false)
    }

    private func validCachedMetric(forKey key: String, now: Date) -> UsageMetric? {
        guard let cached = loadMetricCache(forKey: key) else { return nil }

        if let reset = cached.resetTime, reset <= now {
            clearMetricCache(forKey: key)
            return nil
        }

        // Legacy or meaningless cache entry from older builds.
        if cached.used <= 0, cached.resetTime == nil {
            clearMetricCache(forKey: key)
            return nil
        }

        return cached
    }

    private func shouldPreferCachedMetric(
        _ cached: UsageMetric?,
        over incoming: UsageMetric,
        now: Date
    ) -> Bool {
        guard let cached else { return false }
        guard cached.used > 0 else { return false }
        guard let cachedReset = cached.resetTime, cachedReset > now else { return false }
        guard incoming.used <= 0 else { return false }

        // Idle sessions can return empty windows; keep cached usage until known reset.
        if incoming.resetTime == nil {
            return true
        }

        // If reset boundary didn't actually advance, sudden zero is likely a transient API gap.
        if let incomingReset = incoming.resetTime,
           abs(incomingReset.timeIntervalSince(cachedReset)) < 1 {
            return true
        }

        return false
    }

    private func saveMetricCache(_ metric: UsageMetric, forKey key: String) {
        defaults.set(metric.used, forKey: "\(key).used")
        defaults.set(metric.total, forKey: "\(key).total")
        defaults.set(metric.resetTime?.timeIntervalSince1970, forKey: "\(key).resetTime")
    }

    private func loadMetricCache(forKey key: String) -> UsageMetric? {
        guard defaults.object(forKey: "\(key).used") != nil else { return nil }
        let used = defaults.double(forKey: "\(key).used")
        let total = defaults.object(forKey: "\(key).total") != nil ? defaults.double(forKey: "\(key).total") : 100
        let resetTimestamp = defaults.object(forKey: "\(key).resetTime") as? Double
        let resetTime = resetTimestamp.map { Date(timeIntervalSince1970: $0) }
        return UsageMetric(used: used, total: total, unit: .percent, resetTime: resetTime)
    }

    private func clearMetricCache(forKey key: String) {
        defaults.removeObject(forKey: "\(key).used")
        defaults.removeObject(forKey: "\(key).total")
        defaults.removeObject(forKey: "\(key).resetTime")
    }

    // MARK: - Keychain Access via security CLI

    /// Reads the Claude Code OAuth token using the `security` CLI to avoid
    /// per-app Keychain ACL prompts. The result is cached with a TTL matching
    /// the app's refresh interval.
    static func readKeychainTokenViaCLI(now: Date = Date(), cacheTTL: TimeInterval? = nil) -> String? {
        readKeychainCredentialViaCLI(now: now, cacheTTL: cacheTTL)?.accessToken
    }

    /// The whole credential, cached under the same TTL as the token so reading
    /// the expiry costs no extra Keychain access.
    static func readKeychainCredentialViaCLI(
        now: Date = Date(),
        cacheTTL: TimeInterval? = nil
    ) -> ClaudeOAuthToken? {
        let effectiveTTL = max(0, cacheTTL ?? cacheTTLFromRefreshInterval())
        tokenCacheLock.lock()
        defer { tokenCacheLock.unlock() }

        if let lastLookup = tokenLastLookupAt,
           now.timeIntervalSince(lastLookup) < effectiveTTL {
            return cachedCredential
        }

        let rawJSON = securityCLIRunner(securityCLITimeout)
        let credential = rawJSON.flatMap { parseCredentials(from: $0) }
        cachedCredential = credential
        tokenLastLookupAt = now
        return credential
    }

    static func resetTokenCache() {
        tokenCacheLock.lock()
        cachedCredential = nil
        tokenLastLookupAt = nil
        tokenCacheLock.unlock()
    }

    /// Parses the OAuth access token from the raw JSON credential blob.
    static func parseAccessToken(from jsonString: String) -> String? {
        parseCredentials(from: jsonString)?.accessToken
    }

    /// Full credential, so the caller can see the expiry as well as the token.
    static func parseCredentials(from jsonString: String) -> ClaudeOAuthToken? {
        guard let data = jsonString.data(using: .utf8),
              let creds = try? JSONDecoder().decode(ClaudeOAuthCredentials.self, from: data) else {
            return nil
        }
        guard !creds.claudeAiOauth.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return creds.claudeAiOauth
    }

    /// Whether the stored credential can still authenticate a request.
    ///
    /// AgentBar only ever *reads* Claude Code's credential; it never refreshes
    /// or rewrites it. Claude Code owns that token — it rotates the refresh
    /// token on use, so refreshing from here would risk invalidating the copy
    /// Claude Code holds and signing the user out of their own CLI. Running
    /// Claude Code refreshes the token, and AgentBar picks the new one up
    /// within its token-cache TTL.
    static func credentialExpiry(at now: Date = Date()) -> ClaudeCredentialState {
        guard let credential = readKeychainCredentialViaCLI(now: now) else { return .missing }
        return credential.isExpired(at: now) ? .expired : .valid
    }

    private static func cacheTTLFromRefreshInterval() -> TimeInterval {
        let refreshInterval = UserDefaults.standard.double(forKey: "refreshInterval")
        return refreshInterval > 0 ? refreshInterval : defaultCacheTTL
    }

    /// Runs `security find-generic-password -s "Claude Code-credentials" -w`
    /// which outputs the password data to stdout. The `security` binary is a
    /// system-trusted application so it bypasses per-app ACL prompts.
    private static func runSecurityCLICommand(timeout: TimeInterval) -> String? {
        CLIProcessExecutor.executeCommand(
            executableURL: URL(fileURLWithPath: "/usr/bin/security"),
            arguments: ["find-generic-password", "-s", keychainService, "-w"],
            timeout: timeout
        )
    }

    static func executeSecurityCLICommand(timeout: TimeInterval, runtime: SecurityCLIProcessRuntime) -> String? {
        CLIProcessExecutor.executeCommand(timeout: timeout, runtime: runtime)
    }
}
