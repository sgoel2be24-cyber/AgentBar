# Provider integrations

Data sources as implemented at `v0.1.0`. Private wire details that would help impersonate a provider are omitted.

| Integration | Activity / sessions | Usage & limits | Notes |
| --- | --- | --- | --- |
| Claude Code | Local hooks (lifecycle, model, permissions) plus content-blind desktop journal metadata | Anthropic OAuth usage API via Claude Code credentials in Keychain | Hook transcripts and prompt fields are not decoded into models |
| OpenAI Codex | Local hooks, content-blind session journals, optional App Server observer | Exact account windows from the local Codex App Server when enabled; otherwise no invented totals | Optional Accessibility bridge for Desktop Allow once / Deny; off by default |
| Cursor | Content-blind local SQLite composer metadata; working state from row growth | Cursor account usage API plus local account metadata | Chat titles and message bodies are not decoded |
| Antigravity | Content-blind local conversation SQLite (step index/status only) | Provider-reported Gemini 5h and weekly remaining fractions from Antigravity’s loopback status service when it is running | Identity fields on that status payload are not decoded |
| Buzz | Process-verified local agent registry | None | Logs, system prompts, and relay credentials are not read |
| Google Gemini CLI | None in the session list | Local Gemini CLI request logs | Daily window only |
| Z.ai Coding Plan | None in the session list | Z.ai quota API; API key in Keychain | Plan/limits auto-detected from the API |
| OpenCode | Optional notify plugin → local event socket | None | Notifications only; not a usage provider |

GitHub Copilot was removed from the live provider list. The `ServiceType.copilot` case remains so historical usage-history files still decode.

## Truthfulness

- Working is never inferred from silence. Cursor and Antigravity require positive evidence (row/step growth).
- `SessionStart` is idle until a later event shows work.
- Model, effort, and quota values are shown when source-backed and omitted or marked unavailable otherwise.
