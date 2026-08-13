import SwiftUI

/// Which visual language a live card uses.
///
/// Provider identity is only allowed to win while a session is progressing on its
/// own. The moment a session needs a human, fails, or is blocked, the semantic
/// attention colour takes over so provider branding can never hide urgency.
enum ProviderCardIdentity: Hashable, Sendable {
    /// Codex: restrained silver/graphite.
    case codexSilver
    /// Claude Code: Claude orange.
    case claudeOrange
    /// Cursor: cool slate-blue.
    case cursorSlate
    /// Buzz: warm amber, after its bee/hive identity.
    case buzzAmber
    /// Antigravity: Google green, taken from its gradient mark.
    case antigravityGreen
    /// A provider without a bundled identity.
    case neutral
    /// The state itself is the message; ``AgentStateStyle`` owns the colour.
    case attention(AgentState)

    var isProviderBranded: Bool {
        switch self {
        case .codexSilver, .claudeOrange, .cursorSlate, .buzzAmber, .antigravityGreen: true
        case .neutral, .attention: false
        }
    }
}

/// Logo, initials, and card tint for one provider.
///
/// Everything here is a pure function of `ProviderID` and `AgentState` so the
/// mapping can be asserted in tests without rendering a view.
enum ProviderVisualIdentity {

    // MARK: - Logos

    /// Asset-catalog name for the supplied provider mark, or `nil` when AgentBar
    /// ships no artwork for that provider and the initials fallback applies.
    static func logoAssetName(for provider: ProviderID) -> String? {
        switch provider {
        case .codex: "ProviderLogoCodex"
        case .claude: "ProviderLogoClaude"
        case .cursor: "ProviderLogoCursor"
        case .antigravity: "ProviderLogoAntigravity"
        default: nil
        }
    }

    /// Defensive fallback used only when an image set cannot be loaded.
    static func initials(for provider: ProviderID) -> String {
        switch provider {
        case .codex: "CX"
        case .claude: "CL"
        default: String(provider.rawValue.prefix(2)).uppercased()
        }
    }

    /// VoiceOver label for the avatar. It names the provider rather than reading
    /// out two opaque letters.
    static func avatarAccessibilityLabel(for provider: ProviderID) -> String {
        "\(provider.displayName) logo"
    }

    // MARK: - Card identity

    static func cardIdentity(provider: ProviderID, state: AgentState) -> ProviderCardIdentity {
        guard state.isWorking else {
            return .attention(state)
        }
        switch provider {
        case .codex: return .codexSilver
        case .claude: return .claudeOrange
        case .cursor: return .cursorSlate
        case .buzz: return .buzzAmber
        case .antigravity: return .antigravityGreen
        default: return .neutral
        }
    }

    // MARK: - Palette

    /// Codex graphite. Appearance-adaptive so it reads as polished silver on a
    /// dark popover and as legible graphite on a light one — never as a
    /// disabled control.
    static let codexSilver = adaptiveColor(
        name: "AgentBarCodexSilver",
        dark: (0.784, 0.816, 0.867),
        light: (0.337, 0.376, 0.435)
    )

    /// The orange of the supplied Claude mark (#D87756), tuned per appearance so
    /// text drawn in it stays readable.
    static let claudeOrange = adaptiveColor(
        name: "AgentBarClaudeOrange",
        dark: (0.878, 0.549, 0.427),
        light: (0.706, 0.337, 0.208)
    )

    /// Cursor light blue.
    ///
    /// Deliberately brighter and bluer than the Codex graphite it sits beside —
    /// the earlier slate was close enough to read as the same grey. It also
    /// matches ``ServiceType/darkColor`` for Cursor, so the usage-row dot and
    /// the working card finally agree; those two palettes previously disagreed
    /// outright, with the dot rendering green.
    static let cursorSlate = adaptiveColor(
        name: "AgentBarCursorBlue",
        dark: (0.443, 0.702, 0.949),
        light: (0.129, 0.451, 0.784)
    )

    /// Tint for the menu-bar item while exactly one agent is working.
    ///
    /// Reuses the popover card palette so the bar and the card that explains it
    /// speak the same colour language. `nil` means "no single provider owns
    /// this state" — several agents at once, or a provider with no identity —
    /// and the caller falls back to the neutral accent.
    static func statusItemTint(for provider: ProviderID?) -> Color? {
        guard let provider else { return nil }
        switch provider {
        case .claude: return claudeOrange
        case .codex: return codexSilver
        case .cursor: return cursorSlate
        case .buzz: return buzzAmber
        case .antigravity: return antigravityGreen
        default: return nil
        }
    }

    /// Buzz amber. Warm and clearly separated from the Claude orange beside it:
    /// yellower and less red, so two live cards never read as the same provider.
    static let buzzAmber = adaptiveColor(
        name: "AgentBarBuzzAmber",
        dark: (0.937, 0.769, 0.310),
        light: (0.604, 0.451, 0.075)
    )

    /// Antigravity green, taken from its gradient mark.
    ///
    /// Green rather than the Google blue that dominates the logo: Cursor
    /// already owns light blue, and two blues in the same list would be worse
    /// than picking a different hue that is genuinely present in the mark.
    static let antigravityGreen = adaptiveColor(
        name: "AgentBarAntigravityGreen",
        dark: (0.353, 0.784, 0.478),
        light: (0.078, 0.522, 0.259)
    )

    /// Solid tile colour behind the initials fallback.
    static func badgeBackground(for provider: ProviderID) -> Color {
        switch provider {
        case .codex: Color(red: 0.106, green: 0.114, blue: 0.129)
        case .claude: Color(red: 0.847, green: 0.467, blue: 0.337)
        case .cursor: Color(red: 0.145, green: 0.353, blue: 0.573)
        case .buzz: Color(red: 0.451, green: 0.341, blue: 0.055)
        case .antigravity: Color(red: 0.055, green: 0.353, blue: 0.192)
        default: .gray
        }
    }

    private static func adaptiveColor(
        name: String,
        dark: (Double, Double, Double),
        light: (Double, Double, Double)
    ) -> Color {
        Color(nsColor: NSColor(name: name) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let components = isDark ? dark : light
            return NSColor(
                srgbRed: components.0,
                green: components.1,
                blue: components.2,
                alpha: 1
            )
        })
    }
}

/// Fill, border, and accent colours for one live card.
struct ProviderCardTheme: Equatable {
    let identity: ProviderCardIdentity
    let base: Color
    let fillOpacity: Double
    let borderOpacity: Double

    var fill: Color { base.opacity(fillOpacity) }
    var border: Color { base.opacity(borderOpacity) }

    /// Tint for the working spinner, state badge, and other in-card accents.
    var accent: Color { base }

    /// Dynamic colours cannot be compared by value, so identity plus the two
    /// opacities is what defines a theme for equality and for tests.
    static func == (lhs: ProviderCardTheme, rhs: ProviderCardTheme) -> Bool {
        lhs.identity == rhs.identity
            && lhs.fillOpacity == rhs.fillOpacity
            && lhs.borderOpacity == rhs.borderOpacity
    }

    static func resolve(provider: ProviderID, state: AgentState) -> ProviderCardTheme {
        let identity = ProviderVisualIdentity.cardIdentity(provider: provider, state: state)
        switch identity {
        case .codexSilver:
            // Silver needs slightly more presence than a saturated hue to avoid
            // reading as a greyed-out row.
            return ProviderCardTheme(
                identity: identity,
                base: ProviderVisualIdentity.codexSilver,
                fillOpacity: 0.12,
                borderOpacity: 0.34
            )
        case .claudeOrange:
            return ProviderCardTheme(
                identity: identity,
                base: ProviderVisualIdentity.claudeOrange,
                fillOpacity: 0.10,
                borderOpacity: 0.30
            )
        case .cursorSlate:
            return ProviderCardTheme(
                identity: identity,
                base: ProviderVisualIdentity.cursorSlate,
                fillOpacity: 0.11,
                borderOpacity: 0.32
            )
        case .buzzAmber:
            return ProviderCardTheme(
                identity: identity,
                base: ProviderVisualIdentity.buzzAmber,
                fillOpacity: 0.11,
                borderOpacity: 0.32
            )
        case .antigravityGreen:
            return ProviderCardTheme(
                identity: identity,
                base: ProviderVisualIdentity.antigravityGreen,
                fillOpacity: 0.11,
                borderOpacity: 0.32
            )
        case .neutral:
            return ProviderCardTheme(
                identity: identity,
                base: .secondary,
                fillOpacity: 0.08,
                borderOpacity: 0.22
            )
        case .attention(let attentionState):
            return ProviderCardTheme(
                identity: identity,
                base: AgentStateStyle.color(for: attentionState),
                fillOpacity: 0.09,
                borderOpacity: 0.26
            )
        }
    }
}

/// Provider avatar shown on live and attention cards.
///
/// The supplied artwork is the primary representation; the two-letter initials
/// remain only so a missing asset degrades to something readable instead of a
/// blank tile.
struct ProviderAvatarView: View {
    let provider: ProviderID
    var size: CGFloat = 27

    private var logoImage: NSImage? {
        guard let name = ProviderVisualIdentity.logoAssetName(for: provider) else { return nil }
        return NSImage(named: name)
    }

    var body: some View {
        Group {
            if let logoImage {
                Image(nsImage: logoImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                Text(ProviderVisualIdentity.initials(for: provider))
                    .font(.system(size: size * 0.33, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(ProviderVisualIdentity.badgeBackground(for: provider))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.30, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .accessibilityElement()
        .accessibilityLabel(ProviderVisualIdentity.avatarAccessibilityLabel(for: provider))
    }
}

#if DEBUG
#Preview("Provider avatars") {
    HStack(spacing: 12) {
        ProviderAvatarView(provider: .codex)
        ProviderAvatarView(provider: .claude)
        ProviderAvatarView(provider: .cursor)
    }
    .padding()
}
#endif
