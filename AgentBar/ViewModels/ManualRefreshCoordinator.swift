import Foundation
import Combine

/// The result of asking one adapter for fresh data.
///
/// `succeeded == false` means the adapter could not produce a new value; the
/// previously known value stays on screen and is treated as stale.
struct ManualRefreshOutcome: Hashable, Sendable {
    let target: String
    let succeeded: Bool

    init(target: String, succeeded: Bool) {
        self.target = target
        self.succeeded = succeeded
    }
}

/// What one completed manual refresh actually achieved.
struct ManualRefreshReport: Hashable, Sendable {
    let completedAt: Date
    let outcomes: [ManualRefreshOutcome]

    var succeededTargets: [String] {
        outcomes.filter(\.succeeded).map(\.target)
    }

    var failedTargets: [String] {
        outcomes.filter { !$0.succeeded }.map(\.target)
    }

    var isCompleteSuccess: Bool {
        !outcomes.isEmpty && outcomes.allSatisfy(\.succeeded)
    }

    var hasFailures: Bool {
        outcomes.contains { !$0.succeeded }
    }

    /// A short, non-blocking status. `nil` when everything refreshed.
    var failureSummary: String? {
        let failed = failedTargets
        guard !failed.isEmpty else { return nil }
        if failed.count == 1 {
            return "\(failed[0]) did not refresh"
        }
        return "\(failed.count) sources did not refresh"
    }

    /// The tooltip lists exactly which sources are stale, and nothing else.
    var failureDetail: String? {
        let failed = failedTargets
        guard !failed.isEmpty else { return nil }
        return "Showing last known values for: \(failed.sorted().joined(separator: ", "))"
    }
}

/// One adapter that can be asked for fresh data on demand.
@MainActor
protocol ManualRefreshSource: AnyObject {
    /// Performs a real fetch and reports one outcome per underlying provider.
    func performManualRefresh() async -> [ManualRefreshOutcome]
}

/// Drives the footer refresh control.
///
/// A click fans out to every registered source. Repeated clicks while a refresh
/// is in flight are coalesced onto the same run instead of queueing more work,
/// and the completion timestamp is only recorded when a real result arrives.
@MainActor
final class ManualRefreshCoordinator: ObservableObject {
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastReport: ManualRefreshReport?

    /// Number of clicks that were folded into an already running refresh. Used by
    /// tests to prove the control coalesces rather than re-fetching.
    private(set) var coalescedRequestCount = 0

    private var sources: [any ManualRefreshSource]
    private let now: @MainActor () -> Date
    private var inFlight: Task<ManualRefreshReport, Never>?

    init(
        sources: [any ManualRefreshSource] = [],
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.sources = sources
        self.now = now
    }

    func setSources(_ sources: [any ManualRefreshSource]) {
        self.sources = sources
    }

    func addSource(_ source: any ManualRefreshSource) {
        sources.append(source)
    }

    /// The button is only disabled while a refresh is in flight; there is always
    /// something to re-fetch otherwise.
    var isRefreshControlEnabled: Bool {
        !isRefreshing
    }

    @discardableResult
    func refresh() async -> ManualRefreshReport {
        if let inFlight {
            coalescedRequestCount += 1
            return await inFlight.value
        }

        isRefreshing = true
        let sources = sources
        let clock = now
        let task = Task { @MainActor () -> ManualRefreshReport in
            var outcomes: [ManualRefreshOutcome] = []
            for source in sources {
                outcomes.append(contentsOf: await source.performManualRefresh())
            }
            return ManualRefreshReport(completedAt: clock(), outcomes: outcomes)
        }
        inFlight = task

        let report = await task.value
        inFlight = nil
        isRefreshing = false
        // Only a completed run updates the timestamp. A click on its own never
        // relabels cached data as fresh.
        lastReport = report
        return report
    }
}
