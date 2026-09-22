# AgentBar

Local macOS menu-bar monitor for AI coding agents: live activity, permission attention, and provider-reported usage windows — without reading conversation content.

<p align="center">
  <img src="docs/assets/agentbar-icon.svg" alt="AgentBar icon" width="128" height="128" />
</p>

<p align="center">
  <img src="docs/assets/screenshot.png" alt="AgentBar popover showing working agents, usage limits, and recent sessions" />
</p>

## Why AgentBar

Developers often run several AI coding agents at once — Claude Code, Codex, Cursor, Antigravity, and others. Each has its own window, quota UI, and permission prompts. AgentBar is a single lightweight, local view of what is working now, what needs a decision, and what the providers themselves report for usage and reset windows.

## Features

- Compact menu-bar status (idle, one working agent, many working, or attention)
- Working-now cards with provider identity, project path, harness, exact model when known, and current activity
- Permission cards with Allow once / Deny for AgentBar-owned Codex and Claude hook sessions
- Opt-in, fail-closed Accessibility actions for Codex Desktop Allow once / Deny
- Usage & limits with source-backed percentages and windows; token totals only when the provider supplies them
- Hermes open sessions, verified against live processes without guessing turn activity
- Explicit Claude sign-in recovery and stale cached usage labels
- Recently active sessions
- Manual refresh that requests real provider/activity updates and reports partial failure honestly
- Per-integration enablement, launch-at-login, notifications (status only), and a local usage-history view in Settings

## Supported integrations

See [docs/PROVIDERS.md](docs/PROVIDERS.md) for the full table. Summary:

| Integration | Sessions / activity | Usage & limits |
| --- | --- | --- |
| Claude Code | Local hooks + content-blind desktop metadata | Anthropic OAuth usage API |
| OpenAI Codex | Local hooks + journals; optional App Server observer | Exact App Server windows when enabled |
| Cursor | Content-blind local database | Cursor account usage API |
| Antigravity | Content-blind local conversation store | Loopback status service (Gemini 5h / weekly) |
| Buzz | Process-verified local registry | — |
| Google Gemini CLI | — | Local CLI request logs |
| Z.ai Coding Plan | — | Quota API (Keychain API key) |
| OpenCode | Optional notify plugin | — |

GitHub Copilot is not a live integration in this repository.

## Privacy

AgentBar is designed to watch **metadata**, not chats. It does not store or display prompts, assistant replies, source from conversations, command text, tool arguments, or tool output. Local databases and journals are decoded through allowlists. Accessibility automation is off until you enable it and then targets only a verified Codex approval pair. Details: [docs/PRIVACY.md](docs/PRIVACY.md).

## Architecture

Swift 6 + SwiftUI popover inside an AppKit status-item shell. Sessions, permissions, and quota are separate stores fed by typed adapter events. Overview: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Build

Requires Xcode on macOS 14+.

```sh
# Tests (serial; system Keychain integration test is skipped by default)
./scripts/test.sh

# Debug build
xcodebuild build -project AgentBar.xcodeproj -scheme AgentBar -configuration Debug -derivedDataPath build
open build/Build/Products/Debug/AgentBar.app
```

Optional: `AGENTBAR_RUN_SYSTEM_KEYCHAIN_TESTS=1 ./scripts/test.sh`

## Install / release

This project’s binaries, when published, live on **this** repository’s [Releases](https://github.com/sgoel2be24-cyber/AgentBar/releases) page — not on the upstream project.

Until a notarized GitHub Release exists, build a local unsigned Release app:

```sh
chmod +x scripts/build-unsigned-release.sh
./scripts/build-unsigned-release.sh
```

Gatekeeper will warn on first launch of an unsigned build. Notarized DMG packaging remains a manual step that needs an Apple Developer ID; see [docs/RELEASE.md](docs/RELEASE.md).

## Upstream

AgentBar here is based on the MIT-licensed [scari/AgentBar](https://github.com/scari/AgentBar) menu-bar usage monitor. The imported commit is recorded in [UPSTREAM.md](UPSTREAM.md). This repository keeps that foundation (status item, popover shell, Keychain helpers, several quota providers, and tests) and adds a substantial agent/session layer: content-blind activity readers, Codex/Claude hook bridges, Cursor and Antigravity adapters, permission reconciliation, and provider-shaped quota with provenance.

## Limitations

- Provider log, SQLite, and RPC shapes are unofficial and can break when those apps update.
- Working detection for Cursor and Antigravity uses positive local evidence (row/step growth), so a card can linger briefly after a turn ends.
- Exact token allowances are often unavailable; AgentBar will not invent them from a percentage.
- Codex Desktop in-app approval requires an explicit Accessibility grant. Hook-owned sessions do not.
- Unsigned local builds are not notarized.

## License

MIT. See [LICENSE](LICENSE).
