# Privacy and security model

AgentBar is a local metadata monitor. It is not a transcript viewer, logger, or remote control plane for other apps.

## What AgentBar is allowed to keep

- Session identifiers, project/folder names, harness and model IDs when the provider supplies them
- Lifecycle state (idle, working, waiting for permission, completed, disconnected)
- Coarse activity captions that do not include user or model text
- Provider-reported quota windows and percentages
- Permission *kind* (command, file, network, tool) and a generic summary
- Notification *status* (task completed, input required)

## What must not enter stored models, UI, logs, or notifications

- User prompts and assistant responses
- Source code from conversations
- Command text and command arguments
- Tool inputs and tool outputs
- Conversation transcripts
- Secrets, API keys, and account identity fields that are not required for display
- Arbitrary Accessibility text

Where a local database or journal stores sensitive sibling fields, AgentBar decodes only an explicit allowlist. Tests assert those allowlists stay disjoint from known content columns.

## Fail closed

- Codex Desktop Accessibility is off until the user enables it in Settings. Matching is limited to the verified Codex app and an unambiguous Allow once / Deny pair. Presses are not treated as success; the provider/journal remains authoritative.
- Hook sockets are owner-only. If AgentBar is absent or times out, hooks return no decision.
- Quota UI shows `Unavailable` or omits a value rather than inventing counts from percentages.
- Notifications always use a redacted status body. A legacy “message preview” preference is ignored.

## Credentials

API keys and OAuth material that AgentBar itself stores go through the macOS Keychain. Reading another app’s Keychain item is opt-in via tests (`AGENTBAR_RUN_SYSTEM_KEYCHAIN_TESTS`) and is not part of default CI.
