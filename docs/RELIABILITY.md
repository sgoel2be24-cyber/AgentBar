# Reliability pass — 2026-09-22

Based on private repository main at `9b43da9`.

## Fixed

- Google Gemini is removed from the active usage providers and settings, including installations with its old enabled preference.
- Hermes now has a persistent desktop panel independent of terminal commands. A read-only SQLite query selects model identity, token/message/tool counts, and turn leases; it never selects conversation content or credentials. Latest desktop-session counts are explicitly labeled and are not presented as subscription quota.
- Hermes was absent from the adapter list. Its local active-session registry now feeds an Open sessions section, with process start-time checks to reject stale leases and reused PIDs. Closing a session emits a disconnect; repeated scans do not duplicate cards. Settings can disable observation.
- Empty Claude access tokens were accepted as configured. Blank credentials are rejected and an enabled Claude integration remains visible with a sign-in recovery message.
- Claude cached fallbacks used a new timestamp and could be recorded as successful usage samples. Cached values now retain their observation time, show Stale, and are excluded from successful refresh/history samples.
- Malformed or empty quota responses could become fresh 0% readings. They now fail or use explicitly stale cache; absent windows remain unavailable.
- Manual refresh clears the credential lookup cache, allowing a newly completed CLI sign-in to take effect immediately.

- Overlapping refreshes now share one request batch. Stopping or rebuilding providers cancels and invalidates the old batch, so late results cannot restore disabled providers.
- A Hermes/Claude recovery fixture is rendered at the real popover size; duplicate labels and provider-count wording are corrected.

## Validation and limits

The default macOS test suite covers the changes, including Hermes registry formats, closure, deduplication, corruption, process reuse, credential validation, and quota fallback. A local ad-hoc signed Release app is built using the existing packaging script. This is not an Apple-notarized release.

The desktop automation tool timed out, so live visual inspection remains unverified. The rendered fixture in `docs/assets/reliability-preview.png` verifies the new recovery layout independently. The locally stored Claude CLI access token was empty during diagnosis; live quota retrieval requires a completed `claude auth login`. No credentials were changed by AgentBar.

Hermes process leases prove an open session. An unexpired matching database turn lease supplies working status; compression-inherited turn leases are not yet followed. Models and counts come from `state.db`; no subscription quota or approval state is inferred. The desktop overview remains available without a process registry and is labeled stale on database errors. It shows the latest desktop session, not necessarily the currently selected tab. Custom homes must be supplied through `HERMES_HOME`.

At `0eb5b8a`, 714 tests passed and two were skipped. The Release build succeeded and was launched locally. The current desktop lease matches a database session; its model and counts agree with the persistent panel fixture. Live desktop visual inspection and Claude sign-in verification remain outstanding.

## Before a broader public release

1. Verify live Claude usage after CLI sign-in; check expiry, offline recovery, and rate limiting with a real account.
2. Exercise Hermes CLI and desktop sessions through open, close, crash, and restart on supported versions; verify turn-lease expiry and compressed-session handoff.
3. Complete a visual/accessibility pass on light/dark appearance and smaller displays, plus a clean-account onboarding test across all advertised providers.
4. Run the full socket/integration test plan and an extended sleep/wake and CPU/memory soak. The default suite intentionally omits some system-dependent tests.
5. Produce and verify a Developer ID signed, notarized artifact before mainstream distribution.
