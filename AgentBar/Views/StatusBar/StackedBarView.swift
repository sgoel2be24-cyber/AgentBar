import SwiftUI

/// Compact live-agent presence for the macOS menu bar. Usage bars belong in the
/// popover; this scarce surface answers the higher-value question: is an agent
/// working, which provider/model is it, or does it need the user?
struct StackedBarView: View {
    let presentation: StatusBarDisplayPlanner.AgentPresentation
    var hasError: Bool = false

    private typealias Metrics = StatusBarDisplayPlanner.Metrics

    var body: some View {
        HStack(spacing: Metrics.glyphTextSpacing) {
            switch presentation {
            case .needsAttention(let count):
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: Metrics.leadingGlyphPointSize, weight: .semibold))
                    .frame(width: Metrics.leadingGlyphWidth)
                    .foregroundStyle(.orange)
                    .symbolEffect(.pulse, options: .repeating)
                Text("\(count)")
                    .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.orange)

            case .oneWorking(let provider, let model):
                WorkingPulse()
                VStack(alignment: .leading, spacing: -1) {
                    Text(provider)
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                    if let model {
                        Text(model)
                            .font(.system(size: 8, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

            case .manyWorking(let count):
                WorkingPulse()
                Text("\(count) agents")
                    .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())

            case .idle:
                // Sized to sit optically level with the system's own menu-bar
                // glyphs; the square status item gives it no wasted width.
                Image(systemName: "sparkles")
                    .font(.system(size: Metrics.idleSymbolPointSize, weight: .regular))
                    .foregroundStyle(hasError ? .orange : .primary)
            }

            if hasError, presentation != .idle {
                Circle()
                    .fill(.orange)
                    .frame(width: 4, height: 4)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, presentation == .idle ? 0 : Metrics.horizontalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The whole item stays clickable; it is simply no wider than it draws.
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
    }
}

private struct WorkingPulse: View {
    @State private var isExpanded = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.accentColor.opacity(0.30), lineWidth: 1)
                .frame(width: 13, height: 13)
                .scaleEffect(isExpanded ? 1.0 : 0.55)
                .opacity(isExpanded ? 0 : 0.8)
            Circle()
                .fill(Color.accentColor)
                .frame(width: 6, height: 6)
        }
        .frame(width: StatusBarDisplayPlanner.Metrics.leadingGlyphWidth)
        .onAppear {
            withAnimation(.easeOut(duration: 1.15).repeatForever(autoreverses: false)) {
                isExpanded = true
            }
        }
        .accessibilityHidden(true)
    }
}
