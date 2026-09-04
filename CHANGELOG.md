# Changelog

## 0.1.0 — 2026-09-05

First release of this repository as a derivative of MIT-licensed [scari/AgentBar](https://github.com/scari/AgentBar) (imported commit recorded in `UPSTREAM.md`).

### Product

- Menu-bar monitor for concurrent AI coding agents: working state, permission attention, usage windows, and recent sessions
- Integrations: Claude Code, OpenAI Codex, Cursor, Antigravity, Buzz, Gemini CLI usage, Z.ai usage, optional OpenCode notifications
- Content-blind local readers and fail-closed Codex Desktop Accessibility

### Fixes in this tag

- Permission cards no longer retain or display command text; broad-scope confirmation still uses the command ephemerally
- Notifications never include prompts, commands, or agent output
- Settings session toggles start/stop Cursor, Buzz, and Antigravity observers immediately
- Usage refresh interval (30/60/120/300s) is actually applied
- Missing Claude Keychain no longer paints a false error when Claude is unused
- Gemini CLI usage counting no longer decodes prompt text
- README, architecture, privacy, provider, and release documentation match HEAD
- CI builds and tests on macOS without Keychain or Accessibility prompts
