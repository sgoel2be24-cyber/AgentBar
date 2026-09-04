# AgentBar Development Log

> Iterations 1–69 archived in [DEVLOG-archive.md](DEVLOG-archive.md).

## Iteration 115: Observer toggles, refresh interval, Claude-missing false alarm
- **Session observers now follow Settings live**: Cursor, Buzz, and Antigravity toggles post `.agentIntegrationSettingsChanged`, which `AppDelegate` already uses to start/stop the 2s pollers. They previously posted `.limitsChanged` only, so disabling them did nothing until relaunch.
- **Refresh interval is honored**: the picker posts `.limitsChanged`; `UsageViewModel` reads 30/60/120/300 from UserDefaults and restarts its timer instead of staying on a hardcoded 60s.
- **Missing Claude Keychain is not an error**: the footer/status item warn only for an *expired* Claude sign-in, and only while Claude usage is enabled. A machine without Claude Code no longer shows orange idle sparkles after a healthy Codex/Cursor fetch.
- **Gemini CLI counting is content-blind**: `GeminiLogRecord` decodes `type` and `timestamp` only. User turns still count; prompt text is never loaded.
- **Cursor usage token read uses the WAL-aware `file:?mode=ro` URI**, matching the session reader.
- **Footer keeps the live timestamp** when a credential warning is shown.
- Verification: 700 tests, 699 passed, 1 intentional Keychain skip, 0 failed.

## Iteration 114: v0.1.0 release candidate
- **Baseline**: `c48e513`; 690 tests, 689 passed, 1 intentional Keychain skip; unsigned Release build succeeded.
- **Privacy**: permission requests no longer retain or display command/description text from hook `tool_input`; the command is used only to set a broad-scope confirmation flag. Notifications always use a redacted status body; the Settings “message preview” toggle is gone. Codex notify classification reads `sandbox_permissions` from JSON and does not keep command arguments or agent-message text.
- **Copy**: Antigravity Settings no longer claims there is no usage source.
- **Docs/CI/release**: README, UPSTREAM, CLAUDE.md, CHANGELOG, architecture/privacy/providers/release docs, unsigned-release script, and a macOS GitHub Actions workflow. Version metadata is `0.1.0`.
- Verification: 692 tests, 691 passed, 1 intentional Keychain skip, 0 failed; unsigned Release build succeeded (`CFBundleShortVersionString` 0.1.0).

## Iteration 113: Antigravity shows Gemini's real 5h and weekly limits
- **Found the RPC that actually feeds the panel**: `GetUserStatus` reports one fraction per model, which is why Iteration 110 could only produce a single window per pool. `RetrieveUserQuotaSummary` is the one Antigravity's own usage panel reads, and it carries the real split — a `weekly` and a `5h` bucket per group, each with its own `remainingFraction` and `resetTime`.
- **Gemini only**: the `Claude and GPT models` group meters third-party models inside Antigravity, which AgentBar already tracks through their own providers. Showing it here would have been a second, unrelated number under the same name, so only the Gemini pool is surfaced.
- **Real window labels**: `window: "5h"` and `"weekly"` map to 300 and 10080 minutes, so the rows render as `5h` and `7d` through the existing `durationLabel` — identical to every other multi-window provider — with `5h` sorted first. The bucket no longer needs a name, so the Iteration 111 pool-name labels are gone with it.
- **No more `tokens n/a` for a provider with no tokens**: that disclosure is correct for a provider that *is* token metered but reported no counts (Claude, Codex). Antigravity meters cost proportionally and has no token concept, so the text named a unit that was never missing. `TokenUsageAvailability.nonTokenDenominatedProviders` scopes the disclosure, and the token-metered providers are asserted to keep it.
- **Superseded path deleted rather than left beside the new one**: the per-model `windows(from:)`, the `AntigravityUserStatusResponse` snapshot overload, `AntigravityModelFamily`, and the model-config types are gone. `GetUserStatus` is still called, but now only for `userTier.description` — the plan name, which the quota RPC does not carry.
- **Tests rewritten** against the captured `RetrieveUserQuotaSummary` payload: pool filtering, 5h-before-weekly ordering, remaining→used inversion against the real fractions, per-window resets, the absent amount and absent disclosure, that token-metered providers keep theirs, the unavailable path, identity redaction, and process/port discovery.
- All 690 tests passing (2 intentional skips); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 112: Window labels fit on one line
- **Root cause**: the window-label column in `ProviderQuotaMetricRow` was a fixed `frame(width: 30)`, which is exactly what `5h` and `7d` need and all it ever held. Once Antigravity started naming its pools, `Gemini` wrapped to two lines and `Claude & GPT` to three inside that width.
- **Floor, not cap**: the label is now `lineLimit(1)` + `fixedSize(horizontal:)` inside `frame(minWidth: 30)`, so the short duration labels still align across rows while a named pool takes the room it needs. The amount slot's own 96pt minimum and the trailing percentage are unchanged, so the rest of the row grid is unaffected.
- **Test verified against the bug**: `AntigravityRowLayoutTests` renders the row through `NSHostingView` and asserts a named pool occupies the same height as `5h`. It was checked by restoring the old fixed width and confirming the test fails, so it is not passing vacuously.
- All 689 tests passing (2 intentional skips); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 111: Real Antigravity window labels, one green everywhere, Copilot removed
- **"Window 1" replaced by the pool it names**: `QuotaProjection` labelled a window `window.durationLabel ?? "Window \(index + 1)"`. Antigravity reports no window length, so both of its pools rendered as "Window 1". The label now falls back to the bucket's own `displayName` first — `Gemini` and `Claude & GPT` — and the positional form survives only for a bucket that names neither.
- **One Antigravity green everywhere**: `ProviderQuotaDetailRow` coloured its dot from `ServiceType.darkColor`, and Antigravity has no `ServiceType`, so it fell through to the accent blue — identical to Cursor — while its card and menu-bar pulse were green. The row now resolves `ProviderVisualIdentity.statusItemTint(for:)` first, falling back to the legacy palette and only then to the accent. This is the same class of bug as the Cursor green-vs-slate mismatch in Iteration 107; the provider-keyed lookup now fixes it for every future provider too.
- **GitHub Copilot removed**: dropped from the provider list, the service display order, and Settings; `CopilotUsageProvider` and its tests deleted. `firstOfNextMonthUTC` moved to `DateUtils`, since the Cursor provider depends on it. `ServiceType.copilot` is deliberately kept so previously recorded usage history still decodes — deleting the case would break `UsageHistoryStore` on existing data.
- **Tests**: two cases added pinning the pool-named window labels and that the Antigravity row, card, and pulse share one colour distinct from Cursor's. The Copilot plan-name test was removed with its provider.
- All 688 tests passing (2 intentional skips: the system Keychain case and the live-store case that skips when a provider is absent); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 110: Antigravity usage — the loopback RPC its own panel reads
- **The earlier conclusion was wrong**: Iteration 109 reported that Antigravity publishes no usage. It publishes none *on disk*, but its own usage panel is fed by a Connect RPC on a loopback HTTPS server run by the bundled `language_server`: `POST https://127.0.0.1:<port>/exa.language_server_pb.LanguageServerService/GetUserStatus` with an `x-codeium-csrf-token` header — the Codeium lineage showing through again.
- **Discovery, since neither value is written anywhere**: the process is launched with `--https_server_port 0`, so the port is assigned at runtime and is read from the live socket via `lsof`; the token is on the command line and is read via `ps`. Only Antigravity's own bundled binary is matched, and every request targets 127.0.0.1 — nothing leaves the machine. Two ports listen (HTTPS RPC and an HTTP web port), so each is tried until one answers.
- **Exact, provider-reported quota**: fourteen models come back in the same two pools the panel groups by — eleven Gemini models sharing `remainingFraction 0.9993016`, three Claude/GPT models sharing `1.0`, each with its own `resetTime`. Antigravity reports what is **left**, so the mapper inverts it into usage. The plan comes from `userTier.description` (`Google AI Pro`) rather than `planStatus.planInfo.planName`, which reports the Codeium-lineage `Pro` and would name a plan the user does not hold.
- **No invented denominator**: `quotaInfo` carries only `remainingFraction` and `resetTime` — no token or request count — so each window carries no `QuotaAmount` at all rather than a derived one. An empty or quota-less response reads as `Unavailable`, never as 0%.
- **Privacy**: the response carries the signed-in user's `name` and `email` at the top level of `userStatus`. Neither is decoded; `AntigravityUserStatus` declares only `userTier` and `cascadeModelConfigData`, and a test asserts the allowlist excludes identity and that a response containing both decodes without either surviving.
- **Loopback-scoped TLS exception**: the sidecar uses a generated certificate with no chain to validate, so the session delegate accepts server trust **only** for `127.0.0.1`/`localhost` and defers to default handling for anything else.
- **Tests added**: `AntigravityQuotaTests` (15), covering the captured response shape, the two-pool grouping, remaining→used inversion and clamping, per-pool reset times, the absent amount, worst-case-in-a-pool, the unavailable path, the identity allowlist, and process/port discovery including the negative cases.
- All 705 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 109: Antigravity sessions and mark; no usage source exists
- **Reverse-engineered from the fresh install**: Google's Antigravity (v2.8.0) keeps state in `~/.gemini/antigravity/`, with each conversation as SQLite at `conversations/<uuid>.db`. Its `steps` table carries `idx`, `step_type`, `status`, and a set of blob columns; a verified real run produced four steps, all `status = 3`.
- **Working detection reuses the Cursor rule**: `generatingBubbleIds` had no Antigravity equivalent, so activity is decided by growth in trajectory steps between polls — the same positive-evidence rule, for the same reason. `CursorActivityTracker` was generalised to `AgentActivityTracker` and moved to `Services/Agents` rather than duplicated, since it is simply counts keyed by an id.
- **Unknown statuses are not guessed**: only `3` was observed, on a completed run. Every other value, and `nil`, falls to `inactive` rather than being read as working, because no live run was sampled to establish the enum. A conversation with zero steps is not listed at all.
- **Privacy boundary**: the conversation itself lives in `step_payload`, `metadata`, `render_info`, `task_details`, `error_details`, and `permissions`, and a full transcript sits under `brain/<uuid>/.system_generated/logs/`. The reader names only `idx` and `status`, never opens `brain/`, and `allowedColumns`/`forbiddenColumns` are asserted disjoint by test. No model is claimed either — Antigravity records none, so the card reads `Model unavailable` rather than assuming a Gemini version from the account plan.
- **Mark and colour**: `ProviderLogoAntigravity` extracted from the installed app icon at 64/128pt. Its identity colour is the green from the logo's gradient rather than the Google blue that dominates it, because Cursor already owns light blue; a test asserts the theme differs from all four other branded providers.
- **No usage is shown, deliberately**: `~/.gemini` contains no quota, limit, plan, or credit data anywhere — the only "usage" string in the tree is an onboarding step name. Antigravity publishes nothing locally, and the Google AI Pro allowance for it could not be sourced, so no limits row is produced rather than an invented denominator. Settings says so explicitly.
- **Tests added**: `AntigravityTests` (15), covering step-growth detection, the observed finished status, unknown-status rejection, session identity, the absent model, UUID-derived labelling, timestamp monotonicity, the privacy allowlist, and reader degradation on a missing or corrupt store, plus a live-store test that skips when Antigravity is absent.
- All 688 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 108: Cursor gets its own mark
- **Logo sourced from the installed app**: `ProviderLogoCursor` is extracted from `/Applications/Cursor.app/Contents/Resources/Cursor.icns` at 64pt/128pt, matching the existing `ProviderLogoCodex` and `ProviderLogoClaude` image sets exactly. Taking it from the local install means the mark is the authentic one rather than a redrawn approximation, and no new file had to be supplied.
- **Wired through the existing path**: `logoAssetName(for: .cursor)` now returns the asset, so `ProviderAvatarView` picks it up with no view change; the derived `CU` initials drop back to being the defensive fallback for a failed asset load, which is what they are for the other providers. No `project.pbxproj` change was needed — the whole `Assets.xcassets` is a single resource reference.
- **Tests updated**: `testProvidersWithoutSuppliedArtworkHaveNoLogo` had asserted Cursor has no artwork and no longer lists it; the bundled-asset load test now covers all three marks, checking each is square and loadable from the app bundle.
- All 673 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 107: Cursor stuck on Working, and one colour for Cursor everywhere
- **Stuck on `working` was a regression from Iteration 106**: that fix stamped a streaming session with the observation time. When streaming ended, the timestamp fell back to Cursor's turn-boundary `lastUpdatedAt` — i.e. it went **backwards** — and `AgentStateReducer.applySessionObserved` drops any observation older than the one it already holds (`existing.updatedAt > occurredAt`). Every later update was therefore discarded and the card never left `working`.
- **Monotonic activity timestamp**: `CursorActivityTracker.lastActivityAt(for:)` exposes when a composer last produced a row, and the session's `updatedAt` is now `max(reported, lastActivityAt)`. It advances while rows arrive and then freezes, so the transition out of `working` carries a timestamp equal to — never older than — the one the reducer holds, and is accepted. A composer that never streamed keeps Cursor's own timestamp, so recency ordering of finished chats is unchanged.
- **One Cursor colour**: the popover's usage row draws its dot from `ServiceType.darkColor`, which had Cursor as **green-600**, while the working card and menu-bar pulse used `ProviderVisualIdentity.cursorSlate`. Two palettes disagreeing outright. Both are now the same light blue (`0.24, 0.60, 0.93` legacy; `0.443, 0.702, 0.949` dark / `0.129, 0.451, 0.784` light adaptive), which also separates Cursor from the Codex graphite it sits beside — the old slate was close enough to read as the same grey. The avatar tile was darkened to match.
- **Tests added**: two cases pinning the regression — that the timestamp never goes backwards when streaming stops, and that a composer which never streamed keeps Cursor's own timestamp. An Iteration 106 test had asserted the observation-time stamp and now asserts the activity stamp.
- All 673 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 106: Cursor never showed as working — the signal is row growth, not a flag
- **Root cause**: `CursorSessionMapper` keyed `working` off `composerData.generatingBubbleIds`. Sampling a live agent run on 2026-08-11 showed that field is **empty on disk even mid-stream** — all twenty composers reported zero while one was visibly streaming — because Cursor keeps it in memory. The working state therefore could never fire, and every Cursor agent went straight to `Recently active`.
- **What actually moves**: the `bubbleId:<composerId>:<bubbleId>` rows in `cursorDiskKV`, at roughly five new rows every four seconds. The captured arc: `463 → 468 → 473 → 476 … → 489`, then flat once the turn ended. `checkpointAt` also moves but only at file-edit checkpoints, and `lastUpdatedAt` only at turn boundaries — neither is continuous enough.
- **`CursorActivityTracker`**: holds per-composer row counts between polls and reports a composer working when its count grew. This keeps the "never infer working from silence" rule — silence produces no growth. The first sighting of a composer is a baseline that claims nothing, so a fresh composer needs one extra poll (two seconds) before it can count, and a shrinking count is never activity.
- **25s grace**: rows do not arrive on a metronome, so a tool call or a long think would otherwise flicker the card off mid-turn. The cost is that a card can linger up to 25s past the end of a turn, which is the right direction to err given the alternative was a card that never appeared.
- **Fresh timestamp while streaming**: Cursor only rewrites `lastUpdatedAt` at turn boundaries, so a live session was being stamped minutes in the past. The reducer would reject that as stale and it would sort below finished work, so a streaming session now carries `observedAt`.
- **Stale blob status is overruled**: the live store held `status: "completed"` (and briefly `"aborted"`) for the composer that was actively streaming, because `composerData` is rewritten well behind the event. Streaming outranks it; a blocking approval still outranks streaming.
- **Counts only, never values**: the new query groups `bubbleId:` keys and reads no bubble value, so the privacy boundary is unchanged.
- **Tests added**: `CursorActivityTrackerTests` (13), including a replay of the real capture, first-sighting and shrink rules, the grace window, independent and simultaneous composers, composer deletion, and the session wiring including the stale-status and blocking-approval cases.
- All 671 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 105: Opening a session is not working
- **Root cause**: both hook mappers sent `SessionStart` to `default: .working`. Merely opening a Claude Code or Codex session therefore put a card in **Working now**, captioned "Session started", and left it there until a `Stop`/`SessionEnd` hook arrived. A desktop session parked at its prompt looked permanently busy — the reported "it says Claude is working when it isn't".
- **The distinction**: a session opening means the harness exists and is idle at its prompt. Work starts at `UserPromptSubmit` and ends at `Stop`. `SessionStart` now maps to `.inactive` in both `ClaudeHookEventMapper` and `CodexHookEventMapper`, and its "Session started" caption is dropped — a caption describing work has no business on a card that is not working.
- **Not the gap previously suspected**: Iteration 100 assumed `claude-desktop` sessions read as working because they publish no `status` in the session registry. The registry was a red herring; the state came from the hook stream, and the fix is exact rather than heuristic. The desktop entry genuinely publishes no status, but that no longer matters for this symptom.
- **Everything else unchanged**: `PreToolUse` and the other in-turn events still map to `working`, `SubagentStart` still counts as work being done, `Stop`/`SubagentStop` still complete, `SessionEnd` still deactivates, and `PermissionRequest` still raises attention. `SessionStart` continues to register the session and its model — only the state changes, so the session is tracked from the moment it opens and simply sits in `Recently active` until it does something.
- **Tests added**: `SessionStartIsNotWorkingTests` (10), covering both providers, the dropped caption, that `UserPromptSubmit` is what turns a session working, that every other event is untouched, that the session is still registered with its model, and that an opened session leaves the status item idle. `ClaudeHookBridgeTests` had encoded the old behaviour and now asserts the corrected state.
- All 658 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 104: Menu-bar tint limited to the pulse; recent chats open expanded
- **Only the bullet is coloured**: Iteration 102 tinted the pulse, the provider name, and the model line. The text now returns to the menu bar's own colours (primary and secondary), so it keeps the system's contrast in both appearances and against every wallpaper; the provider identity is carried by the pulse dot alone. `manyWorking` likewise keeps a tinted pulse with untinted text.
- **Recently active opens on the full list**: `RecentActivitySectionView.startsExpanded` is `true`, so the popover shows every recent chat and clicking the header collapses it to the three-chat subset. That is the inverse of the usual disclosure default, so it is a named constant with a test rather than a bare `@State` initialiser.
- **Header wording already matched**: `accessibilityActionName(isExpanded:)` announces "Collapse recent chats" from the new default state, so VoiceOver describes the action the click will perform without further change.
- **Tests added**: two cases pinning the expanded-by-default rule and the collapse-to-three behaviour, plus the header's default accessibility value and action name.
- All 649 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 103: Buzz integration — which agents are actually running
- **Reverse-engineered from the local install**: Buzz (Block's `xyz.block.buzz.app`) keeps its managed-agent registry at `~/Library/Application Support/xyz.block.buzz.app/agents/managed-agents.json`, with a sibling `agent-pids/` directory and per-agent `logs/`.
- **The trap, and the whole point of the integration**: every one of the 30 configured agents was `is_active: true` while none was running. `is_active` means **enabled**, not working. `BuzzAgentMapper.isWorking` therefore requires a `runtime_pid` **and** a live process — pids are corroborated across the registry and `agent-pids/`, then filtered through `kill(pid, 0)`. A recorded pid whose process has died is a stale claim, not a working agent.
- **Never-run agents are dropped** rather than listed, so a machine with dozens of configured agents shows only the handful that have actually done something. Working agents sort above finished ones.
- **Observed states, not inferred ones**: Buzz records `last_exit_code`, so a non-zero exit maps to `failed` and a clean one to `completed`. A live process outranks a stale exit code from a previous run.
- **Harness passthrough**: Buzz runs agents on `codex`, `claude`, `cursor`, or its own `buzz-agent` runtime, mapped to the matching `HarnessID` so the card names what is really executing (`Buzz · Codex`). Fully-qualified model ids (`accounts/fireworks/models/kimi-k3`) are compacted to their trailing segment.
- **Privacy boundary**: `managed-agents.json` also holds `system_prompt`, `auth_tag`, `pubkey`, and `agent_command`/`agent_args` spawn lines that routinely carry API keys. `BuzzAgentDefinition` declares only eleven allowlisted keys and `Decodable` discards the rest; a test asserts the allowlist is disjoint from that forbidden set and that a secret-laced entry decodes clean. The `logs/` directory holds full agent transcripts and is never opened.
- **Buzz amber identity** added to the popover cards and the menu-bar tint, deliberately yellower than the Claude orange beside it. Settings gained a "Show Buzz agents" toggle that starts/stops the observer live. The usage Form's sections are now grouped, since an eleventh section exceeded SwiftUI's 10-child `ViewBuilder` limit.
- **Known gap**: no Buzz agent was running during implementation, so the `working` path is unit-tested against the real registry shape but not yet field-verified.
- **Tests added**: `BuzzAgentTests` (24), covering enabled-is-not-working, pid liveness, the 30-agents-one-running case, exit-code states, harness and model mapping, verbatim registry decoding, the privacy allowlist, and reader degradation on a missing or corrupt registry.
- All 647 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 102: Provider-coloured menu bar and no scroller line
- **The bar now says *which* agent is running**: `AgentPresentation.oneWorking` carries the `ProviderID` alongside its label, and `ProviderVisualIdentity.statusItemTint(for:)` maps it to the same palette the popover cards use — Claude orange, Codex graphite-silver, Cursor slate. The pulse, provider name, and model line all take that tint, so a glance answers the question the old single accent colour could not.
- **Several at once stays neutral**: `tintProvider` is `nil` for `manyWorking`, `needsAttention`, and `idle`, and the view falls back to `Color.accentColor`. No single provider owns that state, and the neutral colour is itself the signal that more than one agent is live.
- **Unmapped providers stay neutral** rather than being handed an arbitrary colour; Gemini, Copilot, and Z.ai have no bundled identity and are asserted to return `nil`.
- **Sizing untouched**: the item's width still derives from the text it draws, so carrying the provider identity changes no geometry.
- **Scroller line removed**: the popover scroll view is a fixed-size panel, so the indicator only ever drew a line down the edge of the content while scrolling. `.scrollIndicators(.hidden)`.
- **Tests added**: `StatusBarTintTests` (9), covering per-provider tinting, the neutral fallback for multi/attention/idle, that the three tinted providers are mutually distinct, that the bar's tint matches the popover card palette, and that the accessibility label and item width are unaffected.
- All 623 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 101: Codex 5h row was showing the week's usage
- **Root cause**: `CodexUsageProvider` bucketed `rate_limits.primary` as five-hour and `secondary` as weekly purely by slot. It decoded `window_minutes` and never read it. The live journal on 2026-08-11 carried `primary: {used_percent: 99.0, window_minutes: 10080}` with `secondary: null` — a 7-day window in the primary slot — so the week's consumption was stored as `codexUsageCache.fiveHour` (measured against the 1M five-hour allowance) and the 7d row received nothing.
- **Classify by reported length**: new `CodexWindowKind.classify(windowMinutes:fallback:)` puts anything ≥ 1440 minutes in the weekly bucket, matching `QuotaWindow.durationLabel` and the App Server path in `CodexAppServerMapper`. Only the legacy journal provider was still inferring from position. `CodexRateLimits.classifiedWindows` pairs each present window with its bucket, so two windows of the same kind are both kept rather than one overwriting the other.
- **No behaviour change for older journals**: a window with no reported length falls back to its slot, so pre-`window_minutes` journals keep the previous split exactly.
- **Poisoned cache cleared**: the stale `codexUsageCache.fiveHour.*` keys held the weekly figure with a weekly reset timestamp, and `resolveMetric` prefers a cached non-zero value over a fresh zero — so the wrong number would have survived the fix until that reset passed. Cleared on the affected machine; the five-hour bucket now correctly reports nothing while Codex publishes no five-hour window.
- **Tests added**: `CodexWindowClassificationTests` (9), including the verbatim live entry that reproduced the bug, the 1440-minute boundary, the legacy positional fallback, and that two weekly windows both survive classification.
- All 614 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 100: Idle Claude Code sessions no longer show as Working
- **Root cause**: `ClaudeSessionRegistryEntry` decoded only `pid`, `sessionId`, `cwd`, and `startedAt`. The registry file publishes `"status": "idle"` for CLI sessions and AgentBar simply never read it, inferring activity from process liveness instead. An interactive `claude` session parked at its prompt keeps its process alive, so `session(at:processIsRunning:)` never demoted it — two such sessions sat in **Working now** for 15 minutes, still captioned "Session started".
- **Trust the provider over the inference**: the entry now decodes `status`, and `ClaudeSessionStatusPolicy.resolvedState(inferred:reported:)` demotes an inferred `working`/`autoApproving` session to `inactive` when Claude Code reports `idle`. This matches the project's standing preference for source-backed state over anything AgentBar derives.
- **Bounded, fail-open**: the demotion only ever touches self-driven progress. `waitingPermission`, `waitingInput`, `failed`, `usageLimited`, `budgetLimited`, `paused`, `completed`, and `disconnected` are all passed through untouched, so an idle status can never hide an approval prompt or repaint a failure. A missing or unrecognised status is `unknown` and changes nothing — `claude-desktop` entries publish no status, and the desktop session in the same registry was genuinely working.
- **Stale caption cleared**: `resolvedActivity` drops the activity line when the state is demoted, since "Session started" describes work in progress and was a large part of why the dead row still read as live.
- **Tests added**: `ClaudeSessionStatusTests` (9), including verbatim decoding of both a 2.1.220 CLI entry and a status-less `claude-desktop` entry, the demotion rule, the protected-state list, and that a demoted session leaves Working now without badging the menu bar.
- **Known gap**: `claude-desktop` sessions publish no status, so they are still judged by process liveness alone and can read as working between turns. Fixing that needs a different signal than the registry currently offers.
- All 605 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 99: Claude usage stopped refreshing — expired OAuth token, silently swallowed
- **Root cause**: the credential blob in the `Claude Code-credentials` Keychain item carries `expiresAt` beside `accessToken`, and `ClaudeUsageProvider` only ever read the token. Once the access token lapsed (observed expiring at 22:20 while the app kept polling past 01:00), every 60s refresh sent a dead credential. Probing the live endpoint confirmed the sequence: one `401`, then sustained `429 rate_limit_error` for repeat attempts. `cachedOrThrow` treated both as ordinary failures and returned the cached windows, so the row displayed frozen-but-plausible numbers with nothing indicating staleness.
- **Fail fast on a known-dead credential**: `ClaudeOAuthToken` now decodes `expiresAt` and exposes `isExpired(at:)` with a 30s grace period, since a request that lands after expiry only burns a rate-limit slot. `fetchUsage()` short-circuits before the network call when the credential cannot authenticate, which keeps the cached values on screen and stops AgentBar provoking the rate limiter.
- **Says what is wrong and what fixes it**: `ClaudeCredentialState` (`valid`/`expired`/`missing`) drives a footer note — "Claude sign-in expired — run Claude Code to refresh". It is surfaced even when every provider "succeeded", because a frozen row is exactly the case where all providers report success.
- **Deliberately does not refresh the token**: Claude Code owns that credential and rotates the refresh token on use, so refreshing from AgentBar risks invalidating the copy Claude Code holds and signing the user out of their own CLI. AgentBar stays a reader; running Claude Code refreshes the token and AgentBar picks it up within its cache TTL.
- **Credential cache widened, not duplicated**: the `security`-CLI cache now holds the parsed `ClaudeOAuthToken` rather than a bare string, so reading the expiry costs no extra Keychain access and the existing TTL still governs.
- **Test isolation fix**: `testSuccessfulResultsClearsError` read the real Keychain through the new footer note and would pass or fail depending on whether the machine's sign-in happened to be current. Both it and the new companion case now inject `UsageViewModel.credentialStatusProvider`.
- **Tests added**: `ClaudeCredentialExpiryTests` (13) covering expiry arithmetic and the grace period, that a missing `expiresAt` is never assumed dead, parsing the real blob shape, that an expired credential sends **no** request, that an injected token is never short-circuited by the Keychain check, and the footer messaging.
- All 596 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and was reinstalled to `~/Applications`.

## Iteration 98: Permission cards no longer stick when an agent is stopped
- **Root cause**: both hook controllers waited with `while !Task.isCancelled, now() < deadline` and then called `expireRequests(at: now())`. Stopping an agent mid-prompt kills the hook that was blocking on AgentBar, which cancels that task — so the loop exited *early* and the expiry call was a no-op, because the deadline was still in the future. `expireRequests` only ever touched requests past their deadline, and nothing else in the app called it, so the card stayed outstanding forever.
- **Explicit abandonment**: `AgentStateReducer.abandonRequests(_:at:)` closes a request out regardless of remaining deadline, recording `.expired` with an `.abstain` resolution and the note "The agent stopped before a decision was made." It never overwrites an already-resolved request, so a decision that landed just before the disconnect still wins. Both controllers now check for a delivered decision *first* and only then treat cancellation as abandonment.
- **Wall-clock safety net**: expiry previously ran only inside a live hook handler, so a handler that was killed outright (or an AgentBar restart) left nothing to notice the deadline. `AgentBarStateCoordinator.performMaintenance(at:)` now runs every 3s from `AppDelegate`: it abandons outstanding requests whose session has already finished, expires anything past its deadline, and prunes resolved requests older than 5 minutes — `pruneResolvedRequests` existed but had no production caller at all.
- **Fail-safe direction**: `PermissionMaintenancePolicy.abandonableRequestIDs` only acts on a session AgentBar has explicitly observed as finished. A request whose session has not been seen yet is left to its deadline, because permission requests routinely arrive before the first session snapshot and abandoning one would race the agent. This composes with the existing staleness rules — Claude sessions go `.disconnected` as soon as the process is gone, Codex after 10 minutes of journal silence — so a stopped agent's card now clears immediately in the cancellation path and via the sweep otherwise.
- **Cursor toggle polish**: "Show Cursor sessions" now starts/stops the observer live through `agentIntegrationSettingsChanged` instead of taking effect only at next launch.
- **Tests added**: `PermissionAbandonmentTests` (14), including the exact failing condition (a pending request inside its deadline is not expired), that abandonment records abstention rather than consent, that resolved requests are never re-abandoned, that unknown sessions are left alone, and end-to-end coordinator cases proving the card leaves the outstanding queue.
- All 582 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and relaunched.

## Iteration 97: Cursor brought to provider parity — Start plan, exact limits, model + effort
- **The Start plan was being shown as Pro**: Cursor reports this account's `membershipType` as `express`, which `CursorPlan` did not have, so it fell through to the `.pro` default and displayed someone else's plan *and* someone else's 500-request limit. Added `CursorPlan.start` ("Start plan") plus `fromMembershipType(_:)`, which maps the known memberships and returns `nil` for anything unknown rather than defaulting to Pro. An unrecognised membership is displayed verbatim.
- **The shipped endpoint was dead**: `CursorUsageProvider` called `https://www.cursor.com/api/usage`. As of 2026-08-10 `www` 308-redirects to the apex host (dropping the cookie), and `/api/usage` itself returns only a stale `gpt-4` bucket with zeroed counters and `maxRequestUsage: null` — so the row read 0 requests and fell back to the hard-coded plan estimate. The provider now targets `https://cursor.com/api/usage-summary`, which reports the exact `used`/`limit` pair, the billing cycle, and the membership; the legacy endpoint is a fallback that refuses to overwrite a good cache with zeros.
- **Exact, unbadged counts**: `CursorQuotaMapper` produces a `ProviderQuotaSnapshot` with `.exact` confidence and `QuotaAmount(provenance: .providerReported)`, so Cursor renders `593 / 2500` with no `est.` badge — the first provider in AgentBar to report both sides of the pair. An unlimited or unreported allowance yields a used count with no denominator instead of an invented one; no usable bucket yields `Unavailable` rather than a confident 0%.
- **Cursor's percentage is not `used / limit`**: two live captures hours apart showed `13/2500` reported as `0.26%` and `593/2500` reported as `11.86%` — exactly half the ratio both times — while Cursor's own UI displays the reported figure ("12%"). `remaining` does equal `limit - used`, so the pair is coherent; the two figures simply measure against different denominators. AgentBar reports Cursor's percentage verbatim so the number matches what the user sees in Cursor, prints the exact pair beside it, derives neither from the other, and discloses the disagreement in the row tooltip via `percentMismatchDisclosure`.
- **Model and effort, content-blind**: `CursorLocalSessionReader` reads `composerHeaders` and `composerData:` from the same `state.vscdb` the provider already opens (read-only, WAL-aware, 200 ms busy timeout, degrading to empty on any schema drift). `CursorComposerMetadata` declares only eight allowlisted keys, so `Decodable` structurally discards `text`, `richText`, `conversationMap`, `todos`, `codeBlockData`, and `context`; `generatingBubbleIds` is reduced to a count at the boundary. Sessions surface as `Cursor · Grok 4.5 · medium`, and the row label is built from the mode plus an id fragment — never Cursor's conversation title, which is derived from the user's first message.
- **Fail-closed state machine**: `.working` requires a positive signal (`generatingBubbleCount > 0` or `isContinuationInProgress`); a blocking pending action outranks generation; the resting `none` status and any unrecognised status both fall to `.inactive`. No live generating composer was observable during implementation, so the working path is unit-tested rather than field-verified.
- **Wiring**: `CursorDesktopActivityObserver` polls the store every 2s and refreshes the account quota every 120s, registered with `ManualRefreshCoordinator`; Cursor gained a slate `ProviderCardIdentity` distinct from the Codex graphite, with urgency still overriding it; Settings gained a "Show Cursor sessions" toggle and now states that the detected account plan overrides the picker.
- **Xcode project**: no `xcodegen` on this machine, so the eleven new files were registered in `project.pbxproj` directly. The first attempt reused an object ID already held by `agentbar-claude-bridge`, which made the Resources phase try to copy the new group as a file.
- **Tests added**: `CursorPlanMappingTests` (7), `CursorQuotaMapperTests` (17), `CursorSessionMapperTests` (14), `CursorPrivacyBoundaryTests` (6), `CursorLocalSessionReaderTests` (5, exercising the real store and skipping when Cursor is absent). `ProviderVisualIdentityTests` and `CursorUsageProviderTests` updated for the new identity and endpoint order.
- All 568 tests passing (1 intentional system Keychain skip); unsigned Release build succeeded and the running app persisted `cursorPlan = Start plan`, `total = 2500`, `used = 593` from the live account.

## Iteration 96: Independent verification of Iteration 95
- **No source changes**: a fresh `claude-opus-5` session re-inspected the four Iteration 95 requirements against the working tree and found each one already implemented and coherent — `PopoverContentPlan.showsDividerAboveRecentlyActive` + `RecentActivitySectionView(showsLeadingDivider:)` for the single divider, `TokenUsageDisplay.estimated` / `UsageAmountSlotView` + `CodexTokenAllowance` for the badged token pairs, `StatusBarDisplayPlanner.Metrics` (24 pt square, 16 pt glyph, text-derived busy widths) for the menu-bar footprint, and `NSApp.activate()` + `EscapeDismissingHostingController` for Escape.
- **Focused tests**: `DetailPopoverViewTests`, `TokenUsageAvailabilityTests`, `StatusBarDisplayPlannerTests`, `PopoverControllerTests`, `CodexAppServerMapperTests` — 104 executed, 0 failures.
- **Full suite**: 519 executed, 1 intentional system-Keychain skip, 0 failures.
- **Unsigned Release build**: `xcodebuild ... -configuration Release CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO` succeeded (ad-hoc linker signature) at `build-release-verified/Build/Products/Release/AgentBar.app`; the app was relaunched from that bundle and stays resident.
- **Blocker recorded**: `screencapture` is denied Screen Recording consent for this agent process, so the menu-bar icon and popover could not be visually captured from here. Layout was verified through the planner/plan unit tests instead.
- All 519 tests passing (1 intentional system Keychain skip)

## Iteration 95: Divider placement, estimated token pairs, menu-bar footprint, real Escape fix
- **One divider, in the right place**: new `PopoverContentPlan` decides section-divider placement from what actually renders. `UsageAndLimitsSection` no longer draws a leading `Divider()` — with no active-agent content it sat at the very top of the scroll view and separated nothing. `RecentActivitySectionView` now owns the single divider via `showsLeadingDivider`, shown only when activity or usage content is above it, so the layout is correct with and without active agents. `PopoverScrollContent` composes the three sections and observes the stores the decision depends on.
- **Token pairs beside the percentage, never fabricated**: `TokenUsageDisplay` gained `.estimated(used:total:basis:)` alongside `.exact`. Codex reports `used_percent` only, so `CodexAppServerMapper` now attaches a `QuotaAmount` marked `.planEstimate`, derived from the account-reported plan (then the plan configured in Settings) through the new `CodexTokenAllowance`; `Custom`, or any window with no reported length, gets no amount at all. Every derived pair renders through `UsageAmountSlotView` beside a visible `est.` badge with a tooltip stating the basis, and `amountLabel`/`QuotaProjection.amountLabel` still refuse to print an unlabelled derived number. `TokenUsageDisplay.label` stays exact-only so a caller cannot leak an estimate.
- **Honest, non-redundant value slot**: the new `UsageAmountSlot` covers every unit. Percent windows (Claude Code) previously printed their own percentage twice per row and now carry the compact `tokens n/a` disclosure instead; request windows (Cursor) keep their exact `0 / 500`; token windows print `est. 9.2M / 10.0M`. Reset countdowns, multi-window 5h/7d semantics, and the trailing percentages are untouched.
- **Menu-bar footprint**: `StatusBarDisplayPlanner.Metrics` replaces the fixed 30/54/86/132 pt widths. Idle is a 24 pt square with a 16 pt glyph — optically level with the neighbouring system icons instead of a small mark inside an oversized invisible hit area — and busy states are computed from the text they actually draw (`length(forTextWidth:)`), capped at 128 pt and collapsing straight back to the square. `StatusBarController` seeds the item from the planner and re-renders after setup.
- **Escape actually closes the real popover**: root cause was `LSUIElement`. AgentBar is an accessory app, so it was never the active application; its popover window could not become key, macOS kept routing Escape to the frontmost regular app, and the local `NSEvent` monitor never saw the key down. It only worked in tests because the XCTest host is already a foreground app. `show()` now calls `NSApp.activate()` before showing and `makeKey()` after, the content is hosted by `EscapeDismissingHostingController` which answers `cancelOperation(_:)`/`keyDown` from the responder chain, and `hide()` hands focus back unless an ordinary window such as Settings is visible. No global monitor and no new privacy permission. Activation is recorded rather than performed under XCTest so the suite never steals focus. `PopoverController.toggleAction` plus `popoverClosedExternally()` keep click-again closing instead of re-opening when the transient popover dismisses itself on the same mouse-down.
- **Tests added**: divider placement and content detection, exact/estimated/unavailable token states and row slots, `CodexTokenAllowance` resolution, mapper plan-estimate provenance, deterministic status-item sizing, and integration-style popover tests covering activation, the responder-chain Escape path, monitor lifecycle on self-dismissal, and the status-item toggle.
- All 519 tests passing (1 intentional system Keychain skip)

## Iteration 94: Independent safety/truthfulness audit after exact Opus 5 handoff
- **Exact builder provenance confirmed**: Claude's returned JSON identifies `claude-opus-5` as the sole canonical model, with no fallback and no permission denials.
- **Approval press tightened**: `AXCodexDesktopApprovalDriver` now records the semantic control matched for each ephemeral handle and re-verifies that the same element is still the same `Allow once` or `Deny` control immediately before `AXPress`. A title mutation therefore fails closed instead of pressing a merely recognised but different action.
- **Failed first usage refresh is truthful**: a provider that has never produced a value now gets an unavailable placeholder with no fresh timestamp. The row says `Unavailable`, the footer ignores unavailable timestamps, and an all-provider failure shows `Usage could not be refreshed` instead of a fresh-looking 0% bar.
- **Verification**: the final project and all tests compile successfully; 136 focused approval/refresh/popover/provider/token/usage tests executed independently with 135 passing, one intentional system-Keychain skip, and zero failures. The exact Opus run completed the unrestricted full suite with 474 executed, 473 passing, one intentional skip, and zero failures. A final unsigned Release build succeeded at `/tmp/agentbar-opus-final-release/Build/Products/Release/AgentBar.app`.
- **Unattended safety**: no Accessibility consent prompt, approval click, login flow, commit, push, or publication was performed. Live Accessibility setup and Allow Once/Deny validation remain a one-time awake-user step.

## Iteration 93: Codex Desktop approvals, Escape, provider-identity cards, footer refresh
- **Opt-in Accessibility approval bridge**: New `Integrations/Accessibility` module. `CodexApprovalResolver` is a pure, fail-closed matcher that only becomes actionable when one waiting `codexDesktop` session lines up with exactly one enabled `Allow once` + `Deny` pair in a single window of the verified `com.openai.codex` process. `AXCodexDesktopApprovalDriver` is the only code touching `AXIsProcessTrustedWithOptions`/`AXUIElement`; it reads `AXRole`/`AXTitle`/`AXEnabled` only, folds the title into `CodexApprovalControl` at the boundary, and never retains labels, prompts, commands, or tool text. Off by default behind `codexDesktopAccessibilityApprovalEnabled`; the prompt is only reachable from the new Settings section.
- **Reconciliation stays provider-owned**: a successful `AXPress` sets `awaitingCodex`, never `applied`. The marker clears as soon as the journal moves the session out of `waitingPermission`, or after `deliveryTimeout` (20s).
- **Escape closes the popover**: `PopoverController.keyAction(keyCode:modifiers:isShown:)` is a pure decision; the local `NSEvent` monitor is installed on `show` and removed on `hide`, so it cannot leak or duplicate. Status-item click/click-again is unchanged.
- **Provider-identity working cards**: `ProviderVisualIdentity` / `ProviderCardTheme` replace the shared blue treatment with appearance-adaptive Codex graphite-silver and Claude orange. `AgentState` urgency always overrides provider identity via `.attention(state)`.
- **Supplied provider logos**: `ProviderLogoCodex` / `ProviderLogoClaude` image sets (1x/2x) replace the `CX`/`CL` initials in `ProviderAvatarView`; initials remain only as an asset-load fallback, with a `"<Provider> logo"` accessibility label.
- **Section order**: `DetailPopoverView.sectionOrder` is `activity → usageAndLimits → recentlyActive → footer`. `Recently active` moved out of `AgentSectionsView` into `RecentActivitySectionView` so it is composed exactly once.
- **Recently active header is the control**: `Show all`/`Show less` removed; the header row toggles, keeps a chevron plus the chat count, and exposes header/button traits with a descriptive label, value, and hint. Expanded now shows every recent chat instead of capping at 12.
- **Source-backed token counts only**: `QuotaAmount` gained `QuotaAmountProvenance` (unlabelled decodes fail closed to `planEstimate`). `TokenUsageAvailability` documents that Codex, Claude, Cursor, Gemini, Copilot, and Z.ai all report percentage/request windows and no token allowance, so the derived `used/total` pair is replaced by a `Token count unavailable` disclosure while the truthful percentage and multi-window (5h/7d) semantics stay intact.
- **Manual refresh in the footer**: `ManualRefreshCoordinator` fans one click out to `UsageViewModel`, `CodexAppServerObserver`, and `DesktopAgentActivityObserver`, coalescing repeat clicks onto the in-flight run. `UsageViewModel.fetchAllUsage()` now keeps a failed provider's last known values and timestamp instead of writing a fresh zero row, so `updated … ago` only advances on real results and partial failures surface as a concise non-blocking status.
- **Tests added**: `CodexDesktopApprovalBridgeTests` (32), `TokenUsageAvailabilityTests` (17), `ManualRefreshCoordinatorTests` (10), `ProviderVisualIdentityTests` (14), plus Escape lifecycle cases in `PopoverControllerTests` and section-order/recent-expansion cases in `DetailPopoverViewTests`.
- All 473 tests passing (1 intentional system Keychain skip)

## Iteration 92: Align notification delivery and custom sound playback
- **Notification ordering refactor**: `AgentNotifyNotificationService` now posts `UNNotificationRequest` first, then plays custom sound. This reduces timing skew between Notification Center card creation and audible feedback.
- **Custom sound preflight**: Added `NotifySoundManager.canPlay(for:service:)` so notification content can choose between custom path (`sound=nil`) and system default (`.default`) before posting.
- **Playback failure hardening**: `NotifySoundManager.play()` / `playTest()` now verify `AVAudioPlayer.play()` success instead of assuming playback started; failed starts no longer report success.
- **Fallback behavior**: When custom sound is selected but fails to start after notification delivery, service now plays a fallback alert tone to avoid silent notifications.
- **Tests added**:
  - `AgentNotifyNotificationServiceBehaviorTests.testPostPlaysCustomSoundAfterNotificationRequestAdded`
  - `AgentNotifyNotificationServiceBehaviorTests.testPostTriggersFallbackSoundWhenCustomPlaybackFails`
  - `NotifySoundManagerTests.testCanPlayReturnsTrueWhenCategoryHasExistingFile`
  - `NotifySoundManagerTests.testCanPlayReturnsFalseWhenCategoryFilesAreMissing`
  - `NotifySoundManagerTests.testPlayReturnsFalseWhenAudioFileCannotBeDecoded`
- `./scripts/test.sh` 통과

## Iteration 91: Archive old DEVLOG iterations
- **DEVLOG split**: Moved iterations 1–69 (plus superseded 70–76) to `DEVLOG-archive.md`. DEVLOG.md reduced from 811 to ~190 lines, keeping only iterations 70–91 which reflect the current codebase state.
- All 279 tests passing

## Iteration 90: Cache usage metrics for Cursor, Copilot, Gemini
- **Cursor/Copilot (`cachedOrThrow`)**: On API failure (network error, 401, etc.), returns last cached UsageMetric from UserDefaults if reset time hasn't passed. Previously, any API error immediately threw and ViewModel showed zero.
- **Gemini (`resolveMetric`)**: When no log events found in current daily window, prefers cached non-zero value until daily reset passes. Same pattern as Codex (Iteration 89).
- **Test isolation**: All three test suites now use per-test `UserDefaults(suiteName:)` to prevent cross-test cache pollution.
- All 279 tests passing

## Iteration 89: Cache Codex usage across idle sessions
- **Idle-session cache**: `CodexUsageProvider` now caches last non-zero usage metrics in UserDefaults (`codexUsageCache.fiveHour`, `codexUsageCache.weekly`). When rate_limits window becomes stale (no active session), cached values are preserved until reset time passes — matching Claude provider's existing pattern (Iteration 35-36)
- **resolveMetric()**: New method wraps window resolution with cache logic: save non-zero results, prefer cached over zero when cache reset time is still in the future
- **Test isolation**: `CodexUsageProviderTests` now uses per-test `UserDefaults(suiteName:)` to prevent cross-test cache pollution
- **New tests**: `testPrefersCachedUsageWhenWindowBecomesStale`, `testCacheExpiredWhenResetTimePasses`
- All 279 tests passing

## Iteration 88: Prevent multiple app instances
- **Single-instance guard**: `AppDelegate.terminateIfAlreadyRunning()` checks `NSRunningApplication` for other processes with the same bundle ID and calls `NSApp.terminate(nil)` if found
- **Test-safe**: Skips the check when `XCTestConfigurationFilePath` environment variable is present (test host shares bundle ID)
- All 277 tests passing

## Iteration 87: Add launch nudge to DMG background
- **Two-step guide**: Updated DMG background from single "Drag to Applications" to numbered steps: "1. Drag AgentBar to Applications" + "2. Open AgentBar to get started"
- **Script refactored**: Extracted `load_font()` and `draw_centered_text()` helpers; step 2 uses slightly smaller font and dimmer alpha for visual hierarchy
- All 277 tests passing

## Iteration 86: Styled DMG installer with create-dmg
- **`scripts/generate-dmg-background.py`**: Python3+Pillow script generating 1200x800 Retina background with slate gradient, chevron arrow, and "Drag to Applications" hint text
- **`docs/assets/dmg-background@2x.png`**: Pre-generated background image committed for reuse across releases
- **`scripts/create-styled-dmg.sh`**: `create-dmg` wrapper with 600x400 window, app icon at (150,200), Applications drop link at (450,200), volume icon, and hidden `.app` extension
- **`scripts/release.sh`**: Replaced bare `hdiutil create` with `create-styled-dmg.sh` call; added `create-dmg` prerequisite check
- All 277 tests passing

## Iteration 85: Post-v0.5 reliability refactor (history + keychain)
- **UsageHistoryStore**: snapshot + append-log(`usage-history.events.jsonl`) 구조로 전환
  - 기록 시 전체 snapshot rewrite 대신 log append
  - load 시 log replay
  - 이벤트 수/파일 크기 임계치 기반 compact(정렬 + snapshot 저장 + log 제거)
  - day/secondary upsert를 index map 기반으로 최적화
- **UsageHistoryDayRecord**: `secondarySampleCount` 필드 추가
  - secondary 평균 계산 분모를 `sampleCount`에서 분리해 희석 오류 방지
  - 구버전 데이터 디코딩 하위호환 유지
- **UsageHistoryViewModel**: `refreshGeneration` + 취소 가능한 단일 `refreshTask` 도입
  - 겹치는 refresh 요청에서 stale 결과 반영 차단
  - secondary 히트맵의 sample count는 `secondarySampleCount` 사용
- **KeychainManager**: load 결과를 `LoadOutcome(value, shouldCache)`로 분리
  - transient Keychain 오류(`errSecInteractionNotAllowed` 등)는 캐시하지 않음
  - 안정 상태(`errSecItemNotFound` 등)만 캐시
- **테스트 추가**
  - `UsageHistoryStoreTests`: secondary 평균 분모 분리 검증
  - `UsageHistoryViewModelTests`: refresh overlap 시 최신 generation 우선 반영 검증
  - `UsageViewModelTests`: Keychain in-process cache의 안정/일시 오류 캐시 정책 검증
- `./scripts/test.sh` 통과

## Iteration 84: Show plan name in zero-usage fallback
- **UsageViewModel.storedPlanName(for:)**: Read plan name from UserDefaults for Claude/Codex/Cursor when fetchUsage() fails, so the plan label still appears next to the service name
- All 273 tests passing

## Iteration 83: Change Codex color from emerald to gray
- **ServiceType darkColor/lightColor**: Codex changed from emerald-500/300 to gray-500/300 (`0.42, 0.45, 0.49` / `0.71, 0.73, 0.76`)
- Test updated: `testCodexDarkColorIsGray500`
- All 273 tests passing

## Iteration 82: Hide non-5h/7d services from Secondary in History tab
- **ServiceType.hasFiveHourSevenDayStructure**: Computed property checking `fiveHourLabel == "5h" && weeklyLabel == "7d"` — only Claude and Codex qualify; Z.ai (MCP) is excluded because MCP monthly is not comparable to 7d cycles
- **UsageHistoryViewModel**: Filter services by `hasFiveHourSevenDayStructure` when `selectedWindow == .secondary`
- **Test updated**: `testNon5h7dServiceIsExcludedFromSecondaryWindow` verifies Z.ai panel is absent in secondary view
- All 273 tests passing

## Iteration 81: Eliminate Keychain permission dialogs via permanent load cache
- **KeychainManager load cache**: Added in-process `[String: CachedValue]` cache to `load(account:)` — first call hits Security framework, all subsequent calls return cached result with zero SecItemCopyMatching calls. Invalidated by `save()`/`delete()` only
- **KeychainManager dataProtection skip**: When `errSecMissingEntitlement` is detected (ad-hoc signing), subsequent calls skip the dataProtection store query entirely
- All 273 tests passing

## Iteration 80: History readability update + daily trend line
- Added per-service `Daily Usage Trend` line chart to the right side of the heatmap using stored daily peak usage values
- Extended day history persistence to keep peak/average `used` values and corresponding unit metadata
- Added top guide text in History tab clarifying tile semantics:
  - Daily Heatmap: `1 tile = 1 day` (weekday ticks on the left)
  - 7d Cycle Consistency: `1 tile = 1 reset cycle`
- Updated cycle section title to explicitly include tile meaning
- Updated plan document to include guide text requirement
- Build and tests pass

## Iteration 79: History tab refinement - all services view and ordering
- Moved `History` tab to the rightmost position in Settings (`Usage` -> `Notifications` -> `History`)
- Reworked `UsageHistoryViewModel` from single-service state to all-service panels
  - added `UsageHistoryServicePanel`
  - computes panel data for every available service in one refresh
  - sorts panels by usage frequency (active days) descending
  - tie-breakers: average daily peak, then stable service order
- Updated `UsageHistoryTabView`
  - removed service dropdown
  - renders all services in one screen (service sections stacked vertically)
  - keeps global window/range controls
  - keeps per-service daily heatmap summary and conditional 7d cycle consistency block
- Updated `UsageHistoryViewModelTests` to new multi-panel API and added frequency ordering test
- Updated `docs/USAGE_HISTORY_IMPLEMENTATION_PLAN.md` to match UI behavior (all services + frequency order + rightmost History tab)
- Build and tests pass

## Iteration 78: Test execution optimization with xctestplan
- **AgentBar.xctestplan (Fast)**: Excludes 3 slow integration test classes (NotifySocketListenerLifecycleTests, HookScriptFallbackTests, AgentNotifyMonitorSocketReceiveTests). Parallel execution enabled. 249 tests, ~15s.
- **AgentBarFull.xctestplan (Full)**: All 267 tests with parallel execution. ~22s. For pre-commit validation.
- **Shared xcscheme**: Created AgentBar.xcscheme linking Fast plan as default, Full plan as alternate.
- **CLAUDE.md updated**: Added fast/full/single-class test commands to Build & Run section.
- **TEST_HOST kept**: Removing TEST_HOST/BUNDLE_LOADER caused linker errors since tests use `@testable import AgentBar`. Kept app-hosted testing; speedup comes from parallelism and slow test exclusion.
- All 267 tests passing

## Iteration 77: Usage History Step 6 - build and runtime handoff
- Rebuilt debug app with `xcodebuild build -project AgentBar.xcodeproj -scheme AgentBar -configuration Debug -derivedDataPath build -quiet`
- Attempted runtime handoff:
  - terminated existing AgentBar process (`pkill -x AgentBar`)
  - attempted to relaunch app bundle (`open build/Build/Products/Debug/AgentBar.app`)
- In this execution environment, `open` returned LaunchServices error `-600` and direct binary launch exited immediately, so persistent UI runtime verification could not be completed from the agent side
- Delivered build artifact path for local verification: `build/Build/Products/Debug/AgentBar.app`

## Iteration 76: Usage History Step 5 - test coverage
- Added `UsageHistoryStoreTests`:
  - day record peak/average aggregation
  - secondary 5-minute bucket upsert behavior
  - retention pruning (day + sample windows)
  - persistence round-trip
  - corrupt store backup and reset
- Added `UsageHistoryViewModelTests`:
  - heatmap cell count and level mapping
  - daily summary calculation
  - 7d cycle grouping and summary metrics
  - non-7d cycle panel disable behavior
- Updated `UsageViewModelTests`:
  - verifies history records only successful provider results
  - verifies no history write when all providers fail
- Updated `SettingsViewBehaviorTests` with `SettingsTab.history` coverage
- Test suite passes via `./scripts/test.sh`

## Iteration 75: Usage History Step 4 - Settings History tab and UI
- Added `UsageHistoryTabView` in `AgentBar/Views/Settings/UsageHistoryTabView.swift`
- Added `History` tab in `SettingsView` with service/window/range controls
- Implemented `Daily Heatmap` contribution-style grid with tooltip + legend + summary cards
- Implemented conditional `7d Cycle Consistency` section with cycle strip and summary metrics
- Added empty states for no history and insufficient 7d cycle data
- Build passes

## Iteration 74: Usage History Step 3 - History view model and cycle analytics
- Added `UsageHistoryViewModel` in `AgentBar/ViewModels/UsageHistoryViewModel.swift`
- Implemented daily heatmap data generation (`7 x weeks`) and daily summary metrics
- Implemented secondary sample cycle grouping by `resetAt` for 7d consistency analysis
- Added cycle metrics:
  - completion rate
  - days to 80% / 100%
  - high-band hours (`>=80%`, capped segment)
  - current completion streak
- Wired history refresh to `Notification.Name.usageHistoryChanged`
- Build passes

## Iteration 73: Usage History Step 2 - fetch pipeline integration
- `UsageViewModel` now accepts `historyStore: UsageHistoryStoreProtocol` for dependency injection
- `fetchAllUsage()` now tracks provider outcomes as success/failure separately
- Only successful fetch results are recorded to history via `historyStore.record(samples:recordedAt:)`
- Failure fallback rows (`zeroUsageData`) remain visible in UI but are excluded from history recording
- Added `Notification.Name.usageHistoryChanged` broadcast after successful history writes
- Regenerated Xcode project with `xcodegen generate` to include newly added history source files in build
- Build passes

## Iteration 72: Usage History Step 1 - Models and persistent store
- Added `UsageHistory` models in `AgentBar/Models/UsageHistory.swift`:
  - `UsageHistoryDayRecord`
  - `UsageHistorySecondarySample`
  - `UsageHistoryStoreFile` (schema v2)
  - `UsageHistoryWindow`
- Added `UsageHistoryStore` actor in `AgentBar/Infrastructure/UsageHistoryStore.swift` with `UsageHistoryStoreProtocol`
- Implemented persisted history storage at `~/Library/Application Support/AgentBar/usage-history.json`
- Implemented day-level aggregation, secondary sample collection, retention pruning, and atomic JSON writes
- Added corrupt file recovery and legacy schema v1 migration path
- Build passes

## Iteration 71: Fix Claude 7d row disappearing on API failure with valid cache
- **Root cause**: When `fetchUsage()` threw (e.g. OAuth token expired overnight), `UsageViewModel.zeroUsageData()` returned `weeklyUsage: nil`, hiding the 7d row entirely even though cached 7d data was still valid (reset time not yet passed)
- **Cache fallback on API failure**: Added `cachedOrThrow(_:)` to `ClaudeUsageProvider` — on any API error (401, network, etc.), checks UserDefaults cache before throwing. If at least one cached window (5h or 7d) has a valid reset time still in the future, returns cached values instead of throwing
- **Behavior**: 5h resets after sleep → shows 0%. 7d still valid → shows cached %. Both windows expired + API failing → throws as before
- **Tests added**: `testFallsBackToCacheOnAPIFailureWhenSevenDayCacheValid` (401 with valid 7d cache), `testFallsBackToCacheOnMissingCredentials` (nil token with valid 7d cache)
- All 227 tests passing

## Iteration 70: Add app icon to Asset Catalog + update README
- **AppIcon asset catalog**: Created `Assets.xcassets/AppIcon.appiconset` with all macOS icon sizes (16–512@2x), added PBXResourcesBuildPhase to Xcode project so the icon is included in the app bundle
- **README.md**: Simplified to match v0.4 feature set — cleaner service table, feature list, install/build sections
- All 225 tests passing
