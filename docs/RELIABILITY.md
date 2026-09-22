# Reliability pass — 2026-09-22

Based on private repository main at `9b43da9`.

## Fixed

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

Hermes leases prove an open session, not a running turn. Model, quota, and approval state are intentionally not inferred. Hermes versions without `runtime/active_sessions.json` are not covered. Custom homes must be supplied to the app through `HERMES_HOME`.

## Before a broader public release

1. Verify live Claude usage after CLI sign-in; check expiry, offline recovery, and rate limiting with a real account.
2. Exercise Hermes CLI and desktop sessions through open, close, crash, and restart on supported versions; add turn-level status only against a documented source.
3. Complete a visual/accessibility pass on light/dark appearance and smaller displays, plus a clean-account onboarding test across all advertised providers.
4. Run the full socket/integration test plan and an extended sleep/wake and CPU/memory soak. The default suite intentionally omits some system-dependent tests.
5. Produce and verify a Developer ID signed, notarized artifact before mainstream distribution.
