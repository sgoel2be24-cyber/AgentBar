# Architecture

AgentBar is a menu-bar macOS app (Swift 6, macOS 14+) with an AppKit `NSStatusItem` / `NSPopover` shell and a SwiftUI popover.

## Surfaces

| Surface | Responsibility |
| --- | --- |
| Status item | Idle glyph, or a compact pulse for one/many working agents or outstanding approvals |
| Popover | Working now, permission cards, Usage & limits, Recently active, footer |
| Settings | Per-integration enablement, hook/Accessibility setup, notifications, usage history |

## Normalized core

Live agent state is not modeled as a single `UsageData` blob. Separate stores hold:

- **Sessions** — identity, harness, model, activity, working/idle/completed
- **Permissions** — outstanding allow/deny requests and reconciliation
- **Quota** — provider-shaped windows with provenance (exact, estimated, unavailable)

`AgentBarStateCoordinator` ingests typed `AgentEvent` values from adapters. Reducers reject observations that would move a session timestamp backwards.

## Adapter pattern

Each integration is an explicit adapter. Typical transports:

- local metadata (journals, SQLite, process tables)
- provider APIs or a provider-owned local RPC
- owner-only Unix-socket hooks for Codex and Claude Code

Adapters publish only allowlisted fields. Conversation content is out of scope for the core model.

## Refresh

Background timers keep quota and activity current. The footer refresh control fans out to every adapter that supports on-demand refresh, coalesces repeated clicks, and updates the “updated … ago” timestamp only after real results. Partial failure keeps last-known values and reports staleness.

## Related

- [Privacy model](PRIVACY.md)
- [Provider integrations](PROVIDERS.md)
- [Release](RELEASE.md)
