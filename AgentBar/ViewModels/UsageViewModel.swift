import Foundation
import Combine

@MainActor
final class UsageViewModel: ObservableObject {
    @Published var usageData: [UsageData] = []
    @Published var lastError: String?
    @Published var isLoading: Bool = false

    private static let serviceOrder: [ServiceType] = [
        .claude, .codex, .gemini, .cursor, .opencode, .zai
    ]

    private var providers: [any UsageProviderProtocol]
    private let historyStore: UsageHistoryStoreProtocol
    private var refreshInterval: TimeInterval
    private let observesUserRefreshInterval: Bool
    private var refreshTask: Task<[ManualRefreshOutcome], Never>?
    private var refreshID: UUID?
    private var timerCancellable: AnyCancellable?
    private var limitsCancellable: AnyCancellable?
    init(
        providers: [any UsageProviderProtocol]? = nil,
        refreshInterval: TimeInterval? = nil,
        historyStore: UsageHistoryStoreProtocol = UsageHistoryStore()
    ) {
        self.observesUserRefreshInterval = providers == nil && refreshInterval == nil
        self.refreshInterval = refreshInterval ?? Self.resolvedRefreshInterval()
        self.providers = providers ?? Self.buildProviders()
        self.historyStore = historyStore

        if providers == nil {
            limitsCancellable = NotificationCenter.default
                .publisher(for: .limitsChanged)
                .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
                .sink { [weak self] _ in
                    self?.rebuildProviders()
                }
        }
    }

    /// Settings picker values: 30, 60, 120, 300. Anything else falls back to 60.
    static func resolvedRefreshInterval(in defaults: UserDefaults = .standard) -> TimeInterval {
        let stored = defaults.double(forKey: "refreshInterval")
        let allowed: Set<TimeInterval> = [30, 60, 120, 300]
        return allowed.contains(stored) ? stored : 60
    }

    func startMonitoring() {
        Task { await fetchAllUsage() }
        restartTimer()
    }

    func stopMonitoring() {
        cancelRefresh()
        timerCancellable?.cancel()
        timerCancellable = nil
    }

    func rebuildProviders() {
        cancelRefresh()
        if observesUserRefreshInterval {
            refreshInterval = Self.resolvedRefreshInterval()
        }
        providers = Self.buildProviders()
        restartTimer()
        Task { await fetchAllUsage() }
    }

    private func restartTimer() {
        timerCancellable?.cancel()
        timerCancellable = Timer.publish(every: refreshInterval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                Task { [weak self] in
                    await self?.fetchAllUsage()
                }
            }
    }

    private func cancelRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        refreshID = nil
        isLoading = false
    }

    @discardableResult
    func fetchAllUsage() async -> [ManualRefreshOutcome] {
        // Timer and manual refresh share a single request batch.
        if let refreshTask { return await refreshTask.value }
        let id = UUID()
        refreshID = id
        isLoading = true
        let task = Task { await self.performFetch(id: id) }
        refreshTask = task
        let outcomes = await task.value
        if refreshID == id {
            refreshTask = nil
            refreshID = nil
            isLoading = false
        }
        return outcomes
    }

    private func performFetch(id: UUID) async -> [ManualRefreshOutcome] {

        let lastKnown = Dictionary(
            usageData.map { ($0.service, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var results: [UsageData] = []
        var successfulResults: [UsageData] = []
        var outcomes: [ManualRefreshOutcome] = []

        await withTaskGroup(of: ProviderFetchOutcome?.self) { group in
            for provider in providers {
                let service = provider.serviceType
                let previous = lastKnown[service]
                group.addTask {
                    guard await provider.isConfigured() else {
                        guard service == .claude else { return nil }
                        return ProviderFetchOutcome(
                            service: service,
                            data: Self.unavailableUsageData(for: service),
                            succeeded: false
                        )
                    }
                    do {
                        let usage = try await provider.fetchUsage()
                        return ProviderFetchOutcome(
                            service: service,
                            data: usage,
                            succeeded: !usage.isStale
                        )
                    } catch {
                        // Keep the last known values visible and clearly stale
                        // rather than rewriting them with a fresh zero row. A
                        // provider that has never reported is explicitly marked
                        // unavailable so a failed first fetch cannot look like a
                        // fresh, source-backed 0% reading.
                        return ProviderFetchOutcome(
                            service: service,
                            data: previous?.markedStale() ?? Self.unavailableUsageData(for: service),
                            succeeded: false
                        )
                    }
                }
            }

            for await result in group {
                if let result {
                    results.append(result.data)
                    outcomes.append(
                        ManualRefreshOutcome(
                            target: result.service.rawValue,
                            succeeded: result.succeeded
                        )
                    )
                    if result.succeeded {
                        successfulResults.append(result.data)
                    }
                }
            }
        }

        results.sort { a, b in
            Self.sortIndex(for: a.service) < Self.sortIndex(for: b.service)
        }

        // A settings change or stop invalidates this batch even if a provider
        // ignores cancellation and returns a late response.
        guard !Task.isCancelled, refreshID == id else { return [] }

        usageData = results
        if let credentialMessage = Self.credentialStatusMessage(
            claudeEnabled: providers.contains { $0.serviceType == .claude }
        ) {
            lastError = credentialMessage
        } else if results.isEmpty {
            lastError = "No data available"
        } else if successfulResults.isEmpty {
            lastError = "Usage could not be refreshed"
        } else {
            // A provider can be individually stuck while the others refresh
            // fine. An expired Claude sign-in is the common case, and it is
            // worth naming: the fix is to run Claude Code, not to wait.
            lastError = Self.credentialStatusMessage(
                claudeEnabled: providers.contains { $0.serviceType == .claude }
            )
        }

        guard !successfulResults.isEmpty else { return outcomes }
        await historyStore.record(samples: successfulResults, recordedAt: Date())
        NotificationCenter.default.post(name: .usageHistoryChanged, object: nil)
        return outcomes
    }

    /// A non-blocking note about a credential that has gone stale, or `nil`
    /// when nothing needs saying. Injectable so tests never touch the Keychain.
    ///
    /// Enabled Claude usage keeps a visible recovery message for missing or expired sign-in.
    nonisolated(unsafe) static var credentialStatusProvider: @Sendable () -> String? = {
        ClaudeUsageProvider.credentialExpiry().statusMessage
    }

    static func credentialStatusMessage(
        claudeEnabled: Bool = UserDefaults.standard.bool(forKey: "claudeEnabled", defaultValue: true)
    ) -> String? {
        guard claudeEnabled else { return nil }
        let message = credentialStatusProvider()
        return message
    }

    private static func sortIndex(for service: ServiceType) -> Int {
        serviceOrder.firstIndex(of: service) ?? Int.max
    }

    nonisolated private static func unavailableUsageData(for service: ServiceType) -> UsageData {
        UsageData(
            service: service,
            fiveHourUsage: UsageMetric(used: 0, total: 100, unit: .percent, resetTime: nil),
            weeklyUsage: nil,
            lastUpdated: .distantPast,
            isAvailable: false,
            planName: storedPlanName(for: service)
        )
    }

    nonisolated private static func storedPlanName(for service: ServiceType) -> String? {
        let defaults = UserDefaults.standard
        switch service {
        case .claude:
            return defaults.string(forKey: "claudePlan")
        case .codex:
            return defaults.string(forKey: "codexPlan")
        case .cursor:
            return defaults.string(forKey: "cursorPlan")
        default:
            return nil
        }
    }

    // MARK: - Provider Factory

    private static func buildProviders() -> [any UsageProviderProtocol] {
        let defaults = UserDefaults.standard
        var providers: [any UsageProviderProtocol] = []

        if isEnabled("claudeEnabled", in: defaults) {
            providers.append(ClaudeUsageProvider())
        }

        if isEnabled("codexEnabled", in: defaults) {
            let codexLimits = codexTokenLimits(in: defaults)
            providers.append(CodexUsageProvider(
                fiveHourTokenLimit: codexLimits.fiveHour,
                weeklyTokenLimit: codexLimits.weekly
            ))
        }

        if isEnabled("geminiEnabled", in: defaults) {
            providers.append(GeminiUsageProvider(
                dailyRequestLimit: geminiDailyLimit(in: defaults)
            ))
        }


        if isEnabled("cursorEnabled", in: defaults) {
            providers.append(CursorUsageProvider(
                monthlyRequestLimit: cursorMonthlyLimit(in: defaults)
            ))
        }

        if isEnabled("zaiEnabled", in: defaults) {
            providers.append(ZaiUsageProvider())
        }

        return providers
    }

    private static func isEnabled(_ key: String, in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: key, defaultValue: true)
    }

    private static func codexTokenLimits(in defaults: UserDefaults) -> (fiveHour: Double, weekly: Double) {
        let planRaw = defaults.string(forKey: "codexPlan") ?? CodexPlan.pro.rawValue
        let plan = CodexPlan(rawValue: planRaw) ?? .pro

        if plan == .custom {
            return (
                defaults.double(forKey: "codexFiveHourLimit").nonZero ?? CodexPlan.pro.fiveHourTokenLimit,
                defaults.double(forKey: "codexWeeklyLimit").nonZero ?? CodexPlan.pro.weeklyTokenLimit
            )
        }

        return (plan.fiveHourTokenLimit, plan.weeklyTokenLimit)
    }

    private static func geminiDailyLimit(in defaults: UserDefaults) -> Double {
        defaults.double(forKey: "geminiDailyLimit").nonZero ?? 1_000
    }

    private static func cursorMonthlyLimit(in defaults: UserDefaults) -> Double {
        let plan = CursorPlan.resolveAndMigrateStoredPlan(in: defaults)
        if plan == .custom {
            return defaults.double(forKey: "cursorMonthlyLimit").nonZero ?? CursorPlan.pro.monthlyRequestEstimate
        }
        return plan.monthlyRequestEstimate
    }
}

private struct ProviderFetchOutcome: Sendable {
    let service: ServiceType
    let data: UsageData
    let succeeded: Bool
}

// MARK: - Manual refresh

extension UsageViewModel: ManualRefreshSource {
    /// Re-fetches every configured provider adapter. Providers that fail keep
    /// their last known values and are reported as failures, so the footer can
    /// say so instead of quietly presenting stale numbers as fresh.
    func performManualRefresh() async -> [ManualRefreshOutcome] {
        ClaudeUsageProvider.resetTokenCache()
        return await fetchAllUsage()
    }
}

private extension Double {
    var nonZero: Double? {
        self > 0 ? self : nil
    }
}
