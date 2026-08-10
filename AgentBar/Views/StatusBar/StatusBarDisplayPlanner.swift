import Foundation
import CoreGraphics

enum StatusBarDisplayPlanner {

    /// Menu-bar geometry.
    ///
    /// The idle item is a single glyph in a square slot the same size the system
    /// gives its own menu-bar icons, so AgentBar sits optically level with Wi-Fi,
    /// battery, and Control Center instead of being a small mark inside an
    /// oversized invisible hit area. The busy states grow by exactly what their
    /// text needs and collapse straight back to the square when work ends.
    enum Metrics {
        /// A square slot matching the system's own single-glyph items.
        static let idleLength: CGFloat = 24
        /// Optical size of the idle glyph, matched to system menu-bar symbols.
        static let idleSymbolPointSize: CGFloat = 16
        /// Leading indicator (pulse or shield) in the busy states.
        static let leadingGlyphWidth: CGFloat = 13
        static let leadingGlyphPointSize: CGFloat = 12
        static let glyphTextSpacing: CGFloat = 4
        static let horizontalPadding: CGFloat = 4
        /// A hard ceiling so an unusually long model name cannot annex the bar.
        static let maximumLength: CGFloat = 128
    }

    /// Deterministic advance-width estimate for the rounded face used in the
    /// bar. Estimated rather than measured so the planner stays pure, testable,
    /// and independent of the running system's font stack.
    static func textWidth(_ text: String, pointSize: CGFloat) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return (CGFloat(text.count) * pointSize * 0.62).rounded(.up)
    }

    /// Wraps a measured text width in the leading glyph, spacing, and padding.
    static func length(forTextWidth width: CGFloat) -> CGFloat {
        guard width > 0 else { return Metrics.idleLength }
        let raw = Metrics.leadingGlyphWidth
            + Metrics.glyphTextSpacing
            + width
            + Metrics.horizontalPadding * 2
        return min(max(raw.rounded(.up), Metrics.idleLength), Metrics.maximumLength)
    }

    enum AgentPresentation: Equatable {
        case needsAttention(Int)
        /// Carries the provider identity as well as its label, so the menu-bar
        /// item can be tinted with that provider's colour.
        case oneWorking(provider: ProviderID, displayName: String, model: String?)
        case manyWorking(Int)
        case idle

        var accessibilityLabel: String {
            switch self {
            case .needsAttention(let count):
                "\(count) agent sessions need attention"
            case .oneWorking(_, let displayName, let model):
                [displayName, model, "working"].compactMap { $0 }.joined(separator: ", ")
            case .manyWorking(let count):
                "\(count) agent sessions working"
            case .idle:
                "AgentBar, no active agents"
            }
        }

        /// The provider whose colour the item should take, or `nil` when no
        /// single provider owns the state.
        ///
        /// Exactly one working agent is tinted with that provider's identity so
        /// a glance answers "which agent is running". Several at once has no
        /// single owner, so it falls back to the neutral accent.
        var tintProvider: ProviderID? {
            guard case .oneWorking(let provider, _, _) = self else { return nil }
            return provider
        }

        /// Width of the status item for this state. Idle is the tight square;
        /// every other state is glyph + only the text it actually draws.
        var statusItemLength: CGFloat {
            switch self {
            case .idle:
                return Metrics.idleLength
            case .needsAttention(let count):
                return length(
                    forTextWidth: textWidth("\(count)", pointSize: 11)
                )
            case .manyWorking(let count):
                return length(
                    forTextWidth: textWidth("\(count) agents", pointSize: 10)
                )
            case .oneWorking(_, let displayName, let model):
                // Provider and model are stacked, so the wider of the two wins.
                let providerWidth = textWidth(displayName, pointSize: 9)
                let modelWidth = model.map { textWidth($0, pointSize: 8) } ?? 0
                return length(forTextWidth: max(providerWidth, modelWidth))
            }
        }
    }

    static func agentPresentation(
        workingSessions: [AgentSession],
        attentionSessions: [AgentSession],
        pendingRequestCount: Int = 0
    ) -> AgentPresentation {
        let attentionIDs = Set(attentionSessions.map(\.id))
        let attentionCount = attentionIDs.count + pendingRequestCount
        if attentionCount > 0 {
            return .needsAttention(attentionCount)
        }
        guard workingSessions.count == 1, let session = workingSessions.first else {
            return workingSessions.isEmpty ? .idle : .manyWorking(workingSessions.count)
        }
        return .oneWorking(
            provider: session.provider,
            displayName: shortProviderName(session.provider),
            model: session.model.map { compactModelName($0.displayName) }
        )
    }

    static func compactModelName(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.hasPrefix("gpt-") {
            return raw.dropFirst(4)
                .split(separator: "-")
                .map { $0.capitalized }
                .joined(separator: " ")
        }
        if lower.hasPrefix("claude-") {
            return raw.dropFirst(7)
                .split(separator: "-")
                .map { $0.capitalized }
                .joined(separator: " ")
        }
        return raw.count > 18 ? String(raw.prefix(17)) + "…" : raw
    }

    private static func shortProviderName(_ provider: ProviderID) -> String {
        provider == .claude ? "Claude" : provider.displayName
    }
}
