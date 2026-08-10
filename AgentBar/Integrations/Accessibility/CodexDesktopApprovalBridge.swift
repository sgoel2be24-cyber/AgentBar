import Foundation

// MARK: - Target application identity

/// The only application AgentBar is ever allowed to drive through Accessibility.
///
/// Verified locally on 2026-08-10: `/Applications/ChatGPT.app` ships the Codex
/// desktop harness and is signed with bundle identifier `com.openai.codex`
/// (Team `2DC432GLL2`). Nothing else is targeted, and no scan of any other
/// application is ever performed.
enum CodexDesktopApplicationIdentity {
    static let allowedBundleIdentifiers: Set<String> = ["com.openai.codex"]

    static func isTrusted(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
        return allowedBundleIdentifiers.contains(bundleIdentifier)
    }
}

// MARK: - Controls

/// A native approval control AgentBar knows how to press.
///
/// Only the two decisions AgentBar already models are represented. There is no
/// `allowAlways`: Codex exposes no verified native control with that exact
/// semantic, and `PermissionDecision` has no such case to map onto.
enum CodexApprovalControl: String, Hashable, Sendable, CaseIterable {
    case allowOnce
    case deny
}

/// Maps a native control label onto a known approval action.
///
/// The raw label never leaves this type: callers receive a
/// ``CodexApprovalControl`` or `nil`, so no arbitrary Accessibility text can be
/// retained, logged, or displayed. Only exact, stable labels are accepted;
/// anything else — including `Allow`, `Approve`, or `Always allow` — is
/// rejected so an ambiguous or broader-scope button can never be pressed.
enum CodexApprovalControlMatcher {
    private static let allowOnceTitles: Set<String> = ["allow once"]
    private static let denyTitles: Set<String> = ["deny"]

    static func control(forTitle rawTitle: String?) -> CodexApprovalControl? {
        guard let normalized = normalize(rawTitle) else { return nil }
        if allowOnceTitles.contains(normalized) { return .allowOnce }
        if denyTitles.contains(normalized) { return .deny }
        return nil
    }

    /// Lowercases, trims, collapses internal whitespace, and folds typographic
    /// apostrophes so a label only differing in punctuation still matches.
    static func normalize(_ rawTitle: String?) -> String? {
        guard let rawTitle else { return nil }
        let folded = rawTitle
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return folded.isEmpty ? nil : folded
    }
}

/// Opaque handle to one native element. The driver decides what it means; the
/// resolver only compares identities.
struct AccessibilityElementHandle: Hashable, Sendable {
    let id: String

    init(_ id: String) {
        self.id = id
    }
}

/// The minimal metadata AgentBar keeps about one candidate control.
///
/// Deliberately does not carry the element's label, value, description, or help
/// text. `control` is the already-matched action; everything else is identity
/// needed to prove the control belongs to the right process and window.
struct CodexApprovalControlCandidate: Hashable, Sendable {
    let handle: AccessibilityElementHandle
    let control: CodexApprovalControl
    let processIdentifier: pid_t
    let windowIdentity: String
    let isEnabled: Bool

    init(
        handle: AccessibilityElementHandle,
        control: CodexApprovalControl,
        processIdentifier: pid_t,
        windowIdentity: String,
        isEnabled: Bool
    ) {
        self.handle = handle
        self.control = control
        self.processIdentifier = processIdentifier
        self.windowIdentity = windowIdentity
        self.isEnabled = isEnabled
    }
}

/// One observation of the target app's approval UI.
struct CodexApprovalObservation: Hashable, Sendable {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    let candidates: [CodexApprovalControlCandidate]
    let observedAt: Date

    init(
        processIdentifier: pid_t,
        bundleIdentifier: String?,
        candidates: [CodexApprovalControlCandidate],
        observedAt: Date
    ) {
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.candidates = candidates
        self.observedAt = observedAt
    }
}

// MARK: - Resolution

enum CodexApprovalUnavailableReason: String, Hashable, Sendable, CaseIterable {
    case accessibilityNotTrusted
    case accessibilityDisabledBySetting
    case targetAppNotRunning
    case untrustedProcess
    case noWaitingSession
    case ambiguousWaitingSessions
    case noApprovalControls
    case incompleteControlSet
    case ambiguousControls
    case controlsSpanMultipleWindows
    case controlDisabled
    case staleObservation

    /// A short, non-actionable status. It never implies AgentBar can approve.
    var statusMessage: String {
        switch self {
        case .accessibilityNotTrusted:
            "Approve in Codex. Enable Accessibility in AgentBar Settings to approve here."
        case .accessibilityDisabledBySetting:
            "Approve in Codex. In-app approval is turned off in Settings."
        case .targetAppNotRunning:
            "Approve in Codex."
        case .untrustedProcess:
            "Approve in Codex."
        case .noWaitingSession, .ambiguousWaitingSessions:
            "Approve in Codex."
        case .noApprovalControls, .incompleteControlSet:
            "Approve in Codex. No matching approval control was found."
        case .ambiguousControls, .controlsSpanMultipleWindows:
            "Approve in Codex. The approval control could not be matched safely."
        case .controlDisabled:
            "Approve in Codex. The approval control is not available."
        case .staleObservation:
            "Approve in Codex. Checking the approval window…"
        }
    }
}

/// A verified, unambiguous control set that AgentBar may press.
struct CodexApprovalTarget: Hashable, Sendable {
    let sessionID: SessionID
    let processIdentifier: pid_t
    let windowIdentity: String
    let controls: [CodexApprovalControl: AccessibilityElementHandle]
    let observedAt: Date

    func handle(for decision: PermissionDecision) -> AccessibilityElementHandle? {
        guard let control = CodexApprovalActionMapper.control(for: decision) else { return nil }
        return controls[control]
    }
}

enum CodexApprovalAvailability: Hashable, Sendable {
    case actionable(CodexApprovalTarget)
    case unavailable(CodexApprovalUnavailableReason)

    var target: CodexApprovalTarget? {
        if case .actionable(let target) = self { return target }
        return nil
    }

    var isActionable: Bool { target != nil }

    var statusMessage: String? {
        if case .unavailable(let reason) = self { return reason.statusMessage }
        return nil
    }
}

/// Maps an AgentBar decision onto a native control.
enum CodexApprovalActionMapper {
    static func control(for decision: PermissionDecision) -> CodexApprovalControl? {
        switch decision {
        case .allowOnce: .allowOnce
        case .deny: .deny
        // "AgentBar made no decision" must never press anything.
        case .abstain: nil
        }
    }
}

/// Decides — with no I/O — whether the native approval UI can be driven.
///
/// Every rule fails closed. The resolver refuses whenever it cannot prove that
/// one waiting Codex Desktop session lines up with exactly one complete, enabled,
/// same-window control pair inside the verified target process.
enum CodexApprovalResolver {
    /// How old an observation may be before it is treated as stale. Approval UI
    /// disappears the moment the user answers in Codex itself.
    static let maximumObservationAge: TimeInterval = 4

    static func waitingCodexDesktopSessions(_ sessions: [AgentSession]) -> [AgentSession] {
        sessions.filter {
            $0.provider == .codex
                && $0.harness == .codexDesktop
                && $0.state == .waitingPermission
        }
    }

    static func resolve(
        sessions: [AgentSession],
        observation: CodexApprovalObservation?,
        isAccessibilityTrusted: Bool,
        isFeatureEnabled: Bool,
        now: Date
    ) -> CodexApprovalAvailability {
        guard isFeatureEnabled else {
            return .unavailable(.accessibilityDisabledBySetting)
        }
        guard isAccessibilityTrusted else {
            return .unavailable(.accessibilityNotTrusted)
        }

        let waiting = waitingCodexDesktopSessions(sessions)
        guard !waiting.isEmpty else {
            return .unavailable(.noWaitingSession)
        }
        // Two desktop sessions waiting at once cannot be correlated to a single
        // native prompt, so AgentBar refuses to guess which one it would answer.
        guard waiting.count == 1, let session = waiting.first else {
            return .unavailable(.ambiguousWaitingSessions)
        }

        guard let observation else {
            return .unavailable(.targetAppNotRunning)
        }
        guard CodexDesktopApplicationIdentity.isTrusted(
            bundleIdentifier: observation.bundleIdentifier
        ) else {
            return .unavailable(.untrustedProcess)
        }
        guard now.timeIntervalSince(observation.observedAt) <= maximumObservationAge,
              observation.observedAt <= now.addingTimeInterval(maximumObservationAge) else {
            return .unavailable(.staleObservation)
        }

        // Anything reported from another process is discarded outright.
        let candidates = observation.candidates.filter {
            $0.processIdentifier == observation.processIdentifier
        }
        guard !candidates.isEmpty else {
            return .unavailable(.noApprovalControls)
        }

        let windows = Set(candidates.map(\.windowIdentity))
        guard windows.count == 1, let windowIdentity = windows.first else {
            return .unavailable(.controlsSpanMultipleWindows)
        }

        var byControl: [CodexApprovalControl: AccessibilityElementHandle] = [:]
        for control in CodexApprovalControl.allCases {
            let matches = candidates.filter { $0.control == control }
            guard matches.count == 1, let match = matches.first else {
                return .unavailable(matches.isEmpty ? .incompleteControlSet : .ambiguousControls)
            }
            guard match.isEnabled else {
                return .unavailable(.controlDisabled)
            }
            byControl[control] = match.handle
        }

        return .actionable(
            CodexApprovalTarget(
                sessionID: session.id,
                processIdentifier: observation.processIdentifier,
                windowIdentity: windowIdentity,
                controls: byControl,
                observedAt: observation.observedAt
            )
        )
    }
}

// MARK: - Driver contract

/// What AgentBar needs from the Accessibility APIs, kept tiny so the real
/// implementation can be swapped for a fake in tests.
@MainActor
protocol CodexDesktopAccessibilityDriving: AnyObject {
    /// `AXIsProcessTrusted`-equivalent. Never prompts.
    func isProcessTrusted() -> Bool
    /// Opens the documented system prompt. Only ever called from an explicit
    /// user action in Settings.
    func requestTrustPrompt()
    /// Opens System Settings › Privacy & Security › Accessibility.
    func openAccessibilitySettings()
    /// Reads the current approval UI of the verified target app, or `nil` when
    /// the app is not running.
    func observeApprovalControls(at now: Date) -> CodexApprovalObservation?
    /// Presses one previously matched control. Returns whether the press itself
    /// succeeded — never whether the approval was granted.
    func press(_ handle: AccessibilityElementHandle, processIdentifier: pid_t) -> Bool
}

/// The result of pressing a native control.
///
/// `pressed` means exactly one thing: the AX action returned success. It is not
/// an approval outcome. Only the provider journal can say what Codex did.
enum CodexApprovalPressResult: Hashable, Sendable {
    case pressed
    case rejected(CodexApprovalUnavailableReason)
    case pressFailed
}

// MARK: - Coordinator

/// The state the popover renders for a waiting Codex Desktop session.
enum CodexApprovalUIState: Hashable, Sendable {
    /// Buttons are live for this session.
    case actionable(SessionID)
    /// A press was delivered; AgentBar is waiting for Codex to confirm.
    case awaitingCodex(SessionID)
    /// Non-actionable short status.
    case status(String)

    var isActionable: Bool {
        if case .actionable = self { return true }
        return false
    }
}

/// Owns availability polling and decision delivery for Codex Desktop approvals.
///
/// It never approves anything by itself, never marks a request resolved because
/// a press was attempted, and drops its in-flight marker as soon as the session
/// leaves `waitingPermission` — the journal remains authoritative.
@MainActor
final class CodexDesktopApprovalCoordinator: ObservableObject {
    /// Feature flag key. Off until the user deliberately turns it on.
    static let enabledDefaultsKey = "codexDesktopAccessibilityApprovalEnabled"

    /// How long a delivered press waits for the journal before the card returns
    /// to its ordinary state.
    static let deliveryTimeout: TimeInterval = 20

    @Published private(set) var availability: CodexApprovalAvailability =
        .unavailable(.noWaitingSession)
    @Published private(set) var isAccessibilityTrusted = false

    private let driver: any CodexDesktopAccessibilityDriving
    private let defaults: UserDefaults
    private let now: @MainActor () -> Date
    private var deliveredAttempt: (sessionID: SessionID, at: Date)?

    init(
        driver: any CodexDesktopAccessibilityDriving,
        defaults: UserDefaults = .standard,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.driver = driver
        self.defaults = defaults
        self.now = now
    }

    var isFeatureEnabled: Bool {
        defaults.bool(forKey: Self.enabledDefaultsKey)
    }

    func setFeatureEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.enabledDefaultsKey)
    }

    /// Refreshes the AX trust flag without ever prompting.
    func refreshTrust() {
        isAccessibilityTrusted = driver.isProcessTrusted()
    }

    /// Explicit, user-initiated setup. This is the only path that may prompt.
    func requestAccessibilityPermission() {
        driver.requestTrustPrompt()
        refreshTrust()
    }

    func openAccessibilitySettings() {
        driver.openAccessibilitySettings()
    }

    /// Recomputes availability against the current sessions.
    ///
    /// The target app is only inspected once a waiting Codex Desktop session
    /// exists and the feature is switched on, so AgentBar reads no Accessibility
    /// data at all in the ordinary case.
    func refreshAvailability(sessions: [AgentSession]) {
        let referenceDate = now()
        expireDeliveredAttemptIfNeeded(sessions: sessions, at: referenceDate)

        let enabled = isFeatureEnabled
        guard enabled else {
            availability = .unavailable(.accessibilityDisabledBySetting)
            return
        }
        let trusted = driver.isProcessTrusted()
        isAccessibilityTrusted = trusted
        guard trusted else {
            availability = .unavailable(.accessibilityNotTrusted)
            return
        }
        guard !CodexApprovalResolver.waitingCodexDesktopSessions(sessions).isEmpty else {
            availability = .unavailable(.noWaitingSession)
            return
        }

        availability = CodexApprovalResolver.resolve(
            sessions: sessions,
            observation: driver.observeApprovalControls(at: referenceDate),
            isAccessibilityTrusted: trusted,
            isFeatureEnabled: enabled,
            now: referenceDate
        )
    }

    /// What the card should render for `session`.
    func uiState(for session: AgentSession) -> CodexApprovalUIState {
        if let deliveredAttempt, deliveredAttempt.sessionID == session.id {
            return .awaitingCodex(session.id)
        }
        switch availability {
        case .actionable(let target) where target.sessionID == session.id:
            return .actionable(session.id)
        case .actionable:
            return .status(CodexApprovalUnavailableReason.ambiguousWaitingSessions.statusMessage)
        case .unavailable(let reason):
            return .status(reason.statusMessage)
        }
    }

    /// Delivers one decision by pressing the matched native control.
    ///
    /// Re-resolves immediately before pressing so a control matched moments ago
    /// cannot be pressed after the window changed.
    @discardableResult
    func send(
        _ decision: PermissionDecision,
        for session: AgentSession,
        sessions: [AgentSession]
    ) -> CodexApprovalPressResult {
        refreshAvailability(sessions: sessions)

        guard case .actionable(let target) = availability else {
            if case .unavailable(let reason) = availability {
                return .rejected(reason)
            }
            return .rejected(.noApprovalControls)
        }
        guard target.sessionID == session.id else {
            return .rejected(.ambiguousWaitingSessions)
        }
        guard let handle = target.handle(for: decision) else {
            return .rejected(.incompleteControlSet)
        }

        let pressed = driver.press(handle, processIdentifier: target.processIdentifier)
        guard pressed else { return .pressFailed }

        // A successful press is only evidence that the click happened. The card
        // now waits for Codex; it does not claim the approval was applied.
        deliveredAttempt = (session.id, now())
        return .pressed
    }

    /// Drops the delivered marker once the journal shows the session moved on,
    /// or once the delivery window elapses without any provider confirmation.
    private func expireDeliveredAttemptIfNeeded(sessions: [AgentSession], at referenceDate: Date) {
        guard let attempt = deliveredAttempt else { return }
        let stillWaiting = sessions.contains {
            $0.id == attempt.sessionID && $0.state == .waitingPermission
        }
        if !stillWaiting || referenceDate.timeIntervalSince(attempt.at) > Self.deliveryTimeout {
            deliveredAttempt = nil
        }
    }
}
