import Foundation
import SQLite3

// MARK: - API Response Models

struct CursorUsageResponse: Decodable, Sendable {
    let startOfMonth: String?
    let modelUsages: [String: CursorModelUsage]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        let startOfMonthKey = DynamicCodingKey(stringValue: "startOfMonth")!
        startOfMonth = try container.decodeIfPresent(String.self, forKey: startOfMonthKey)

        var decodedModelUsages: [String: CursorModelUsage] = [:]
        for key in container.allKeys where key.stringValue != "startOfMonth" {
            if let usage = try? container.decode(CursorModelUsage.self, forKey: key) {
                decodedModelUsages[key.stringValue] = usage
            }
        }
        modelUsages = decodedModelUsages
    }

    var allModelUsages: [CursorModelUsage] {
        Array(modelUsages.values)
    }
}

struct CursorModelUsage: Decodable, Sendable {
    let numRequests: Int?
    let maxRequestUsage: Int?
}

// MARK: - Provider

final class CursorUsageProvider: UsageProviderProtocol, @unchecked Sendable {
    let serviceType: ServiceType = .cursor

    private let session: URLSession
    private let monthlyRequestLimit: Double
    private let dbPathProvider: @Sendable () -> String
    private let defaults: UserDefaults

    /// Apex host, not `www`: as of 2026-08-10 `www.cursor.com` answers every
    /// `/api/*` path with a 308 redirect, which drops the session cookie on the
    /// cross-host hop and makes the request look unauthenticated.
    static let apiHost = "https://cursor.com"
    /// Reports the exact `used` / `limit` pair for the current billing cycle.
    static let usageSummaryURL = "\(apiHost)/api/usage-summary"
    /// Legacy per-model endpoint. Still answers, but as of 2026-08-10 it returns
    /// only a stale `gpt-4` bucket with zeroed counters and a null
    /// `maxRequestUsage`, so it is a last-resort fallback and never a source of
    /// the allowance.
    static let apiBaseURL = "\(apiHost)/api/usage"
    static let defaultDBPath: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Application Support/Cursor/User/globalStorage/state.vscdb"
    }()

    init(
        monthlyRequestLimit: Double = CursorPlan.pro.monthlyRequestEstimate,
        session: URLSession = .shared,
        dbPathProvider: (@Sendable () -> String)? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.monthlyRequestLimit = monthlyRequestLimit
        self.session = session
        self.dbPathProvider = dbPathProvider ?? { Self.defaultDBPath }
        self.defaults = defaults
    }

    func isConfigured() async -> Bool {
        FileManager.default.fileExists(atPath: dbPathProvider())
    }

    func fetchUsage() async throws -> UsageData {
        do {
            return try await fetchUsageSummary()
        } catch {
            // The summary endpoint is authoritative. Only if it is unreachable
            // is the legacy per-model endpoint worth trying, and only then the
            // cache.
            if let legacy = try? await fetchUsageFromAPI() {
                return legacy
            }
            return try cachedOrThrow(error)
        }
    }

    /// The exact snapshot: `/api/usage-summary` reports `used` and `limit` for
    /// the billing cycle, plus the account's `membershipType`.
    private func fetchUsageSummary() async throws -> UsageData {
        let data = try await authorizedGet(url: Self.usageSummaryURL)
        let summary = try JSONDecoder().decode(CursorUsageSummaryResponse.self, from: data)

        guard let bucket = summary.effectiveUsage?.plan, let used = bucket.used else {
            throw APIError.noData
        }

        let resetTime = summary.billingCycleEnd.flatMap(DateUtils.parseISO8601)
            ?? DateUtils.firstOfNextMonthUTC()

        // An unreported or unlimited allowance leaves the total at zero, which
        // the row renders as "no total" rather than as an invented denominator.
        let metric = UsageMetric(
            used: used,
            total: bucket.usableLimit ?? 0,
            unit: .requests,
            resetTime: resetTime
        )
        saveMetricCache(metric, forKey: "cursorUsageCache.monthly")

        // The account's own membership wins over the plan configured in
        // Settings, and is persisted so the picker reflects reality.
        let planName = resolvedPlanName(reportedMembershipType: summary.membershipType)

        return UsageData(
            service: .cursor,
            fiveHourUsage: metric,
            weeklyUsage: nil,
            lastUpdated: Date(),
            isAvailable: true,
            planName: planName
        )
    }

    /// Fetches the provider-shaped snapshot used by `Usage & limits`.
    func fetchQuotaSnapshot(at now: Date = Date()) async throws -> ProviderQuotaSnapshot {
        let data = try await authorizedGet(url: Self.usageSummaryURL)
        let summary = try JSONDecoder().decode(CursorUsageSummaryResponse.self, from: data)
        if let membershipType = summary.membershipType {
            persistDetectedPlan(membershipType)
        }
        return CursorQuotaMapper.snapshot(from: summary, observedAt: now)
    }

    /// Shared transport: reads the local session token and issues one
    /// authenticated read-only GET.
    private func authorizedGet(url urlString: String, queryItems: [URLQueryItem] = []) async throws -> Data {
        let jwt = try readAccessToken(from: dbPathProvider())
        let userId = try Self.decodeUserIdFromJWT(jwt)

        var components = URLComponents(string: urlString)
        if !queryItems.isEmpty {
            components?.queryItems = queryItems
        }
        guard let url = components?.url else {
            throw APIError.invalidResponse
        }

        let encodedUserId = Self.percentEncodeCookieComponent(userId)
        let encodedJWT = Self.percentEncodeCookieComponent(jwt)
        let cookie = "\(encodedUserId)%3A%3A\(encodedJWT)"

        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "GET"
        request.setValue("WorkosCursorSessionToken=\(cookie)", forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AgentBar", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            if httpResponse.statusCode == 401 {
                throw APIError.unauthorized
            }
            throw APIError.httpError(httpResponse.statusCode)
        }
        return data
    }

    /// Prefers the membership Cursor reports, falling back to the configured
    /// plan. An unrecognised membership is shown verbatim rather than mapped to
    /// a plan the user may not be on.
    func resolvedPlanName(reportedMembershipType: String?) -> String {
        if let membershipType = reportedMembershipType,
           let mapped = CursorQuotaMapper.planDisplayName(for: membershipType) {
            persistDetectedPlan(membershipType)
            return mapped
        }
        return CursorPlan.resolveAndMigrateStoredPlan(in: defaults).rawValue
    }

    /// Keeps the Settings picker in sync with the detected account plan, so the
    /// user is never shown a plan selector that disagrees with their account.
    private func persistDetectedPlan(_ membershipType: String) {
        guard let plan = CursorPlan.fromMembershipType(membershipType) else { return }
        guard defaults.string(forKey: "cursorPlan") != plan.rawValue else { return }
        defaults.set(plan.rawValue, forKey: "cursorPlan")
    }

    private func fetchUsageFromAPI() async throws -> UsageData {
        let userId = try Self.decodeUserIdFromJWT(
            try readAccessToken(from: dbPathProvider())
        )
        let data = try await authorizedGet(
            url: Self.apiBaseURL,
            queryItems: [URLQueryItem(name: "user", value: userId)]
        )
        let usageResponse = try JSONDecoder().decode(CursorUsageResponse.self, from: data)

        let totalRequests = usageResponse.allModelUsages.compactMap(\.numRequests).reduce(0, +)
        let apiLimit = usageResponse.allModelUsages.compactMap(\.maxRequestUsage).max()

        // This endpoint no longer reports an allowance for current plans. Its
        // zeroed counters must not overwrite a good cached value.
        guard totalRequests > 0 || apiLimit != nil else {
            throw APIError.noData
        }

        let total = Double(apiLimit ?? Int(monthlyRequestLimit))

        let resetTime: Date?
        if let startStr = usageResponse.startOfMonth {
            resetTime = Self.parseStartOfMonthReset(startStr)
        } else {
            resetTime = DateUtils.firstOfNextMonthUTC()
        }

        let metric = UsageMetric(
            used: Double(totalRequests),
            total: total,
            unit: .requests,
            resetTime: resetTime
        )
        saveMetricCache(metric, forKey: "cursorUsageCache.monthly")

        return UsageData(
            service: .cursor,
            fiveHourUsage: metric,
            weeklyUsage: nil,
            lastUpdated: Date(),
            isAvailable: true,
            planName: resolvedPlanName(reportedMembershipType: nil)
        )
    }

    // MARK: - Usage Caching

    private func cachedOrThrow(_ error: Error) throws -> UsageData {
        let now = Date()
        guard let cached = validCachedMetric(forKey: "cursorUsageCache.monthly", now: now) else {
            throw error
        }
        let planName = resolvedPlanName(reportedMembershipType: nil)
        return UsageData(
            service: .cursor,
            fiveHourUsage: cached,
            weeklyUsage: nil,
            lastUpdated: now,
            isAvailable: true,
            planName: planName
        )
    }

    private func validCachedMetric(forKey key: String, now: Date) -> UsageMetric? {
        guard defaults.object(forKey: "\(key).used") != nil else { return nil }
        let used = defaults.double(forKey: "\(key).used")
        let total = defaults.object(forKey: "\(key).total") != nil
            ? defaults.double(forKey: "\(key).total") : monthlyRequestLimit
        let resetTimestamp = defaults.object(forKey: "\(key).resetTime") as? Double
        let resetTime = resetTimestamp.map { Date(timeIntervalSince1970: $0) }

        if let resetTime, resetTime <= now {
            clearMetricCache(forKey: key)
            return nil
        }
        if used <= 0, resetTime == nil {
            clearMetricCache(forKey: key)
            return nil
        }
        return UsageMetric(used: used, total: total, unit: .requests, resetTime: resetTime)
    }

    private func saveMetricCache(_ metric: UsageMetric, forKey key: String) {
        defaults.set(metric.used, forKey: "\(key).used")
        defaults.set(metric.total, forKey: "\(key).total")
        defaults.set(metric.resetTime?.timeIntervalSince1970, forKey: "\(key).resetTime")
    }

    private func clearMetricCache(forKey key: String) {
        defaults.removeObject(forKey: "\(key).used")
        defaults.removeObject(forKey: "\(key).total")
        defaults.removeObject(forKey: "\(key).resetTime")
    }

    // MARK: - SQLite Token Reading

    func readAccessToken(from dbPath: String) throws -> String {
        var db: OpaquePointer?
        // Same WAL-aware read-only URI as `CursorLocalSessionReader`. Opening the
        // path with SQLITE_OPEN_READONLY alone can miss Cursor's committed state
        // while the editor holds the database in WAL mode.
        let uri = "file:\(dbPath)?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw APIError.noData
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        var stmt: OpaquePointer?
        let query = "SELECT value FROM ItemTable WHERE key = 'cursorAuth/accessToken'"
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else {
            throw APIError.noData
        }
        defer { sqlite3_finalize(stmt) }

        guard sqlite3_step(stmt) == SQLITE_ROW else {
            throw APIError.noData
        }

        guard let cString = sqlite3_column_text(stmt, 0) else {
            throw APIError.noData
        }

        return String(cString: cString)
    }

    // MARK: - JWT Decoding

    static func decodeUserIdFromJWT(_ jwt: String) throws -> String {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else {
            throw APIError.decodingError("Invalid JWT format")
        }

        let payload = String(parts[1])
        guard let data = base64URLDecode(payload) else {
            throw APIError.decodingError("Failed to decode JWT payload")
        }

        struct JWTPayload: Decodable {
            let sub: String
        }

        let decoded = try JSONDecoder().decode(JWTPayload.self, from: data)
        return decoded.sub
    }

    // MARK: - Helpers

    static func base64URLDecode(_ string: String) -> Data? {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        // Pad to multiple of 4
        let remainder = base64.count % 4
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
    }

    static func percentEncodeCookieComponent(_ string: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    static func parseStartOfMonthReset(_ startOfMonth: String) -> Date? {
        guard let startDate = DateUtils.parseISO8601(startOfMonth) else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(byAdding: .month, value: 1, to: startDate)
    }
}
