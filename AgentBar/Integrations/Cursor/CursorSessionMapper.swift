import Foundation

/// Maps content-blind Cursor composer metadata onto ``AgentSession``.
///
/// Pure so every state and identity rule is unit-testable without touching the
/// editor's database.
enum CursorSessionMapper {

    /// Composer `status` values observed in the live store on 2026-08-10.
    ///
    /// Only `completed` carries a definite meaning; `none` is Cursor's resting
    /// value and says nothing about whether work is happening. Any other string
    /// is treated as unknown rather than guessed at, which is why the state
    /// machine below leans on the positive `generating` signal instead.
    /// `resting` is spelled out rather than named `none`, which would collide
    /// with `Optional.none` and make the switch below silently ambiguous.
    enum ComposerStatus: String, Hashable, Sendable, CaseIterable {
        case resting = "none"
        case completed
    }

    /// A composer is only reported as working when Cursor gives a **positive**
    /// signal that it is producing output. Silence is never read as work.
    ///
    /// Ordering matters: a blocking pending action outranks generation, because
    /// a composer can be mid-stream and still be waiting on the user to approve
    /// something before it can continue.
    static func state(
        metadata: CursorComposerMetadata,
        header: CursorComposerHeader,
        isStreaming: Bool = false
    ) -> AgentState {
        if header.hasBlockingPendingActions {
            return .waitingPermission
        }
        // `isStreaming` comes from ``CursorActivityTracker`` and is the signal
        // that actually fires: `generatingBubbleCount` is always zero on disk
        // even mid-stream, so it is kept only for the day Cursor starts
        // flushing it.
        if isStreaming || metadata.generatingBubbleCount > 0
            || metadata.isContinuationInProgress {
            return .working
        }
        if header.hasUnreadMessages {
            return .waitingInput
        }
        switch ComposerStatus(rawValue: metadata.status ?? "") {
        case .completed:
            return .completed
        case .resting, nil:
            // `none` is the resting value and an unrecognised status is
            // unknown; neither is evidence of activity.
            return .inactive
        }
    }

    /// The model and reasoning effort Cursor reports for the composer.
    ///
    /// Returns `nil` when Cursor only names its `default` auto-router, so the
    /// card shows no model rather than inventing one — the same rule Codex and
    /// Claude sessions already follow.
    static func modelIdentity(
        metadata: CursorComposerMetadata,
        observedAt: Date
    ) -> ModelIdentity? {
        guard let config = metadata.modelConfig,
              let identifier = config.resolvedModelIdentifier else {
            return nil
        }
        return ModelIdentity(
            identifier: identifier,
            displayName: displayName(forModel: identifier),
            reasoningEffortOrVariant: variantLabel(for: config),
            provenance: .localSessionMetadata,
            observedAt: observedAt
        )
    }

    /// `medium`, or `max` when Cursor's max mode is on and no effort is
    /// reported. Both are values Cursor itself supplies; nothing is inferred
    /// from the model name.
    static func variantLabel(for config: CursorModelConfig) -> String? {
        if let effort = config.reasoningEffort {
            return config.maxMode == true ? "\(effort) · max" : effort
        }
        return config.maxMode == true ? "max" : nil
    }

    /// Cursor's own model identifiers are already display-friendly
    /// (`composer-2.5`, `grok-4.5`), so they are shown as reported and only
    /// lightly capitalised for the families that are conventionally written
    /// that way.
    static func displayName(forModel identifier: String) -> String {
        let lower = identifier.lowercased()
        if lower.hasPrefix("composer-") {
            return "Composer " + identifier.dropFirst("composer-".count)
        }
        if lower.hasPrefix("grok-") {
            return "Grok " + identifier.dropFirst("grok-".count)
        }
        return identifier
    }

    /// A stable, human-meaningful name for the session row.
    ///
    /// Cursor's own conversation titles are derived from the user's first
    /// message, so they are prompt content and must never be read. The mode plus
    /// a short composer reference is the most this integration may say.
    static func displayName(
        metadata: CursorComposerMetadata,
        header: CursorComposerHeader
    ) -> String {
        let mode = (metadata.unifiedMode ?? "").lowercased() == "chat" ? "Chat" : "Agent"
        return "Cursor \(mode) \(shortReference(header.composerId))"
    }

    /// First segment of the composer UUID — enough to tell two rows apart,
    /// short enough not to dominate the card.
    static func shortReference(_ composerId: String) -> String {
        let head = composerId.split(separator: "-").first.map(String.init) ?? composerId
        return String(head.prefix(8))
    }

    /// Builds the session, or `nil` for rows that should never appear at all.
    static func session(
        metadata: CursorComposerMetadata,
        header: CursorComposerHeader,
        isStreaming: Bool = false,
        lastActivityAt: Date? = nil,
        observedAt: Date
    ) -> AgentSession? {
        // Drafts have never run, archived composers are dismissed, and
        // subagents belong to their parent row rather than the top level.
        guard !header.isDraft, !header.isArchived, !header.isSubagent else {
            return nil
        }
        // Cursor only rewrites `lastUpdatedAt` at turn boundaries, so a live
        // session would otherwise carry a timestamp minutes in the past — the
        // reducer would reject it as stale and it would sort below finished
        // work. `lastActivityAt` is the moment the composer last produced a
        // row, which advances while streaming and then freezes.
        //
        // It must never go backwards: the reducer drops any observation older
        // than the one it already holds, so a timestamp that fell back to the
        // header value when streaming stopped would freeze the card on
        // `working` forever.
        let reported = header.lastUpdatedAt ?? header.createdAt ?? observedAt
        let updatedAt = [reported, lastActivityAt]
            .compactMap { $0 }
            .max() ?? observedAt
        return AgentSession(
            id: SessionID(header.composerId),
            provider: .cursor,
            harness: .cursorComposer,
            displayName: displayName(metadata: metadata, header: header),
            projectName: nil,
            workingDirectory: nil,
            parentID: nil,
            model: modelIdentity(metadata: metadata, observedAt: observedAt),
            state: state(metadata: metadata, header: header, isStreaming: isStreaming),
            currentActivity: nil,
            startedAt: header.createdAt,
            updatedAt: updatedAt,
            source: SourceProvenance(
                confidence: .exact,
                integration: .cursorLocalSession,
                observedAt: observedAt
            )
        )
    }
}
