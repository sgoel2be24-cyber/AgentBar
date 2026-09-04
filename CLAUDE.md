# AgentBar - Project Instructions

This repository is a MIT-licensed derivative of [scari/AgentBar](https://github.com/scari/AgentBar). Preserve `LICENSE` and `UPSTREAM.md`. Do not imply the entire application was written from scratch, and do not point users at upstream binaries.

Communicate in English. Code, comments, tests, and documentation are English.

macOS menu-bar app (Swift 6.0, macOS 14.0+) for AI coding-agent activity, permission attention, and provider-reported usage. Current integrations: Claude Code, OpenAI Codex, Cursor, Antigravity, Buzz, Gemini CLI usage, Z.ai usage, optional OpenCode notifications.

## Product rules

- Sessions, permissions, and quota are separate models. Do not extend `UsageData` as the universal type.
- Never display guessed models, usage values, statuses, or quota windows.
- Never store or render prompts, assistant text, command text, tool arguments, tool output, or transcripts.
- Accessibility and other automation must fail closed.
- Do not occupy Codex `notify` unless a later assignment explicitly says so.

## Build & test

```sh
./scripts/test.sh
xcodebuild build -project AgentBar.xcodeproj -scheme AgentBar -configuration Debug -derivedDataPath build
./scripts/build-unsigned-release.sh
```

System Keychain and Accessibility tests that prompt the user stay opt-in.

## Architecture

See `docs/ARCHITECTURE.md`, `docs/PRIVACY.md`, `docs/PROVIDERS.md`, and `docs/RELEASE.md`.

```
AgentBar/
  Models/Agents/     Session, permission, quota, identifiers
  Services/Agents/   Reducers, projection, activity tracker
  Integrations/      Provider adapters (Codex, Claude, Cursor, Antigravity, Buzz, Accessibility)
  ViewModels/        Coordinator, stores, usage, refresh
  Views/             Status bar, popover, settings
AgentBarTests/
```

## Verification

After a change: focused tests, then `./scripts/test.sh`, then an unsigned Release build. Update `DEVLOG.md` with a new iteration when the change is product-relevant.
