import Foundation
import Combine

/// `@MainActor` projection of provider-shaped quota snapshots.
///
/// The store keeps the full provider shape; chips and the legacy rows are both
/// projections of it, so no window, bucket, or credit state is lost on the way
/// to the screen.
@MainActor
final class QuotaStore: ObservableObject {
    @Published private(set) var snapshots: [ProviderQuotaSnapshot] = []
    @Published private(set) var chips: [QuotaChip] = []

    init() {}

    init(state: AgentBarState) {
        apply(state)
    }

    convenience init(snapshots: [ProviderQuotaSnapshot]) {
        var state = AgentBarState()
        for snapshot in snapshots {
            state.quota[snapshot.provider] = snapshot
        }
        self.init(state: state)
    }

    func apply(_ state: AgentBarState) {
        snapshots = state.quotaSnapshots
        chips = QuotaProjection.chips(from: snapshots)
    }

    /// Adapter seam: existing `UsageData` providers feed the new store without
    /// any provider rewrite.
    func ingestLegacyUsage(_ usage: [UsageData]) {
        var state = AgentBarState()
        for snapshot in QuotaProjection.snapshots(from: usage) {
            state.quota[snapshot.provider] = snapshot
        }
        apply(state)
    }

    /// Adapter seam in the other direction: the shipped popover rows keep working
    /// while they are migrated off `UsageData`.
    var legacyUsageData: [UsageData] {
        QuotaProjection.usageData(from: snapshots)
    }

    var isEmpty: Bool {
        snapshots.isEmpty
    }
}
