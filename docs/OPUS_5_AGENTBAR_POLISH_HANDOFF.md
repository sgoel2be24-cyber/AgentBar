# AgentBar — Claude Opus 5 implementation handoff

Prepared: 2026-08-10

## Assignment

You are the primary implementation engineer for AgentBar, a private native macOS Swift 6 / SwiftUI + AppKit menu-bar utility. You must be the exact `claude-opus-5` model. Implement this work directly in the current workspace: inspect the existing architecture, edit code and tests, and leave the app build-ready. Do not merely plan. Do not commit, push, publish, or modify unrelated user files.

Workspace:

`/Users/Shikhar/.codex/.chatgpt-projects/g-p-6a7866c372cc8191b766a5fbe0a352bd/AgentBar`

This project is private/personal. Unsigned local Release builds are expected.

## Current baseline

- Native macOS Swift 6 + SwiftUI UI with an AppKit `NSStatusItem` / `NSPopover` shell.
- Codex and Claude Code bridges are installed and live.
- Live desktop activity/model metadata is observed locally without retaining prompts, assistant content, commands, tool arguments, or tool output.
- Hook-owned Codex and Claude permission requests already support synchronous AgentBar Allow/Deny decisions.
- Codex Desktop approvals can currently be detected from the content-blind local journal, but the public App Server cannot answer another desktop client's request. Accessibility is required for safe in-app approval controls.
- Existing UI shows Working now, Usage & limits, and Recently active.
- Baseline verification before this handoff: 386 tests total, 385 passed, one intentional system Keychain skip, zero failures; unsigned Release build passed.
- The previous exact Opus 5 attempt made no source changes because its account limit was reached. Do not assume any Accessibility or Escape implementation already exists.

## Required work

### 1. Opt-in Accessibility bridge for Codex Desktop approval controls

Add an explicitly optional macOS Accessibility integration so AgentBar can safely press the native Codex/ChatGPT Desktop approval controls for a currently waiting Codex Desktop session.

- Never prompt for Accessibility permission on launch. Put a clear status and enable/setup action in Settings. Open the macOS permission flow only after the user deliberately chooses it.
- Use documented `AXIsProcessTrustedWithOptions` / `AXUIElement` APIs behind a small injectable abstraction that can be unit-tested.
- Strictly target only a verified Codex/ChatGPT Desktop application process/bundle identity and its active approval UI. Never scan or automate unrelated apps.
- Recognize controls conservatively: at minimum exact, stable variants of **Allow once** and **Deny**. Do not click when the target is absent, duplicated, ambiguous, stale, belongs to another process/window, or cannot be correlated with one currently waiting Codex Desktop session.
- Do not decode, retain, log, or expose prompt text, command text, tool arguments, tool output, or arbitrary Accessibility text. Keep only minimal identity/action metadata required for safety.
- Make the existing AgentBar permission UI actionable only when both are true: a currently waiting Codex Desktop session exists, and an unambiguous matching native approval control set exists.
- Map AgentBar Allow Once/Deny to the corresponding AX press. Reconcile truthfully: never mark an approval successful merely because a press was attempted. The provider/journal result remains authoritative and must clear stale attention promptly.
- When Accessibility is disabled or control matching is unsafe, fail closed and show a short non-actionable status. Never imply that AgentBar can approve.
- Do not add Allow Always unless an exact safe native semantic and an existing `PermissionDecision` mapping already exist.
- Preserve existing hook-owned Codex and Claude synchronous permission behavior.

### 2. Escape closes the menu popover

- Preserve status-item click to open and click-again to close.
- While the popover is visible, pressing Escape must hide it and return focus naturally.
- Escape must do nothing destructive.
- Add and remove any event monitor with the popover lifecycle; do not leak or duplicate monitors.
- Make the behavior unit-testable.

### 3. Provider-specific Working now cards

The current reference shows both live cards highlighted blue. Replace the shared blue treatment with provider identity:

- Codex working cards: restrained silver/graphite/neutral-gray tint, border, and working-state accents. The design should read as polished silver, not disabled or low-contrast.
- Claude Code working cards: Claude orange tint, border, and working-state accents.
- Preserve semantic attention colors for approval/error states so provider identity never hides urgency.
- Keep text, model, path, status, and activity readable in dark and light appearances.
- Avoid over-saturated full-card fills; use subtle native material/tinting and clear hierarchy.

Reference screenshot:

`docs/assets/opus-handoff/current-working-cards.png`

### 4. Replace CX/CL initials with supplied provider logos

- Replace the Codex `CX` avatar with the supplied Codex/OpenAI image.
- Replace the Claude `CL` avatar with the supplied Claude image.
- Import them into the Xcode asset catalog with appropriate image sets, scaling, and appearance behavior.
- Crop/pad them so they remain crisp and visually balanced at the current avatar size.
- Keep meaningful accessibility labels. Initials may remain only as a defensive fallback if an asset cannot load.

Assets:

- `docs/assets/opus-handoff/codex-logo.png`
- `docs/assets/opus-handoff/claude-logo.png`

Do not fetch or substitute other logos; use the supplied images.

### 5. Reorder the popover sections

The normal content order must be:

1. Active/permission content when present
2. **Usage & limits**
3. **Recently active**
4. Footer

Usage & limits should remain open by default. Refactor the existing section composition so Recently active is not rendered twice and layout remains compact at different content heights.

### 6. Simplify Recently active interaction

- Remove the trailing `Show all` / `Show less` text completely.
- Make the Recently active header row itself the expand/collapse target.
- Keep a clear chevron and the chat count.
- Collapsed state may show the existing short recent subset; expanded state shows all available recent chats; clicking the header again collapses it.
- Preserve keyboard and VoiceOver operability with a descriptive accessibility action/state.

### 7. Token counts in Usage & limits — source-backed only

The user wants `tokens used / total tokens` alongside usage/limit information.

- First inspect the existing provider responses/models and determine whether an exact used-token count and exact total allowance are actually supplied for each provider/window.
- Display `used / total` only when both values are authoritative and source-backed for that exact limit window.
- Never derive fake token numbers from a percentage, reset window, credit count, message count, or plan name.
- If a provider exposes percentage/rate-limit windows but no exact token allowance, keep the truthful existing metric and omit the token pair or show a concise `Token count unavailable` disclosure without clutter.
- Preserve multi-window provider semantics (for example 5h and 7d) rather than combining unlike limits.
- Add provenance-aware tests so unavailable/estimated values cannot be mislabeled as exact token totals.

### 8. Manual refresh beside the live-update timestamp

Add a compact icon-only refresh control directly beside the footer text such as `Monitoring live · updated 54s ago`.

- Use a familiar native refresh symbol such as `arrow.clockwise`, with a tooltip and accessibility label like `Refresh agent status and usage limits`.
- One click must immediately request a fresh agent/activity scan and fresh Usage & limits data from every configured provider adapter that supports on-demand refresh (Codex, Claude Code, and Cursor). Do not merely redraw cached values.
- Keep the existing background/live monitoring behavior; manual refresh is an additional explicit action, not a replacement.
- While a refresh is in flight, disable or coalesce repeated clicks and show a subtle progress/spinning state without shifting the footer layout.
- Update the `updated ... ago` timestamp only after a real refresh result is received. Never mark old cached data as freshly updated just because the button was clicked.
- Handle partial provider failure truthfully: keep usable last-known values clearly stale, show a concise non-blocking failure state, and still display providers that refreshed successfully.
- Do not open provider login flows, permission prompts, or blocking dialogs from this footer action.
- Preserve the icon-only Settings control and Quit layout; the refresh icon belongs visually with the monitoring/timestamp status on the left.
- Add focused tests for refresh fan-out, request coalescing, disabled/loading state, success timestamp semantics, partial failure, and accessibility labeling.

## Privacy and safety invariants

- No prompt text, assistant text, transcript content, command text, command arguments, tool inputs, or tool outputs may enter AgentBar's stored models, UI, logs, tests, or Accessibility metadata.
- Existing local journals remain metadata transports only.
- Provider/model/effort/limit information must be shown exactly when known and `unavailable` when not known; never guess.
- Permission state must clear when the authoritative provider/journal outcome arrives. Avoid stale `awaiting provider` cards.
- All Accessibility matching and action code must fail closed.
- Preserve owner-only sockets, bridge installers, existing user settings, and current hook behavior.

## Likely areas to inspect

- `AgentBar/Services/DesktopAgentActivityObserver.swift`
- `AgentBar/Views/Popover/PopoverController.swift`
- `AgentBar/Views/Popover/DetailPopoverView.swift` and its section/card components
- Settings views and `AppDelegate`
- Permission models, reducer, stores, and coordinator
- Provider quota/usage models and projections
- Matching tests in `AgentBarTests`

Follow actual project conventions and current names rather than forcing these hints if the structure has moved.

## Verification and delivery

- Add focused unit tests for Accessibility trust/setup states, strict process/window/control matching, ambiguity rejection, stale correlation rejection, decision-to-AX mapping, reconciliation, privacy boundaries, and Escape lifecycle behavior.
- Add UI/model tests for provider card theming, logo mapping/fallback, section order, recent expand/collapse behavior, source-backed token-count formatting, and the manual refresh lifecycle.
- Ensure Swift 6 concurrency correctness and macOS 14+ compatibility.
- Run focused tests, then the full test suite and an unsigned Release build.
- If environment permission issues block a test, do not weaken safety or repeatedly probe the toolchain; record the exact blocker and continue with all feasible verification.
- Relaunch the verified Release app only after the tests/build succeed, without deleting user data or reinstalling bridges unless the code change truly requires it.

At the end, report concisely:

1. Files changed
2. Design/security decisions
3. Exact test and Release-build results
4. Any remaining one-time user setup (especially Accessibility permission)

## Execution rules for the delegated run

The required read, search, edit, asset, and `xcodebuild` actions are authorized for this workspace. Proceed to implementation promptly. Do not spend the run probing for `xcodegen` or whether Xcode exists. Do not use a lower Claude model if `claude-opus-5` is still unavailable; stop and report the model-limit blocker instead of falling back.
