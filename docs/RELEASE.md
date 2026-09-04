# Release and build

## Version

`v0.1.0` is the first release of this repository. `CFBundleShortVersionString` is `0.1.0`.

## Local development

```sh
./scripts/test.sh
xcodebuild build -project AgentBar.xcodeproj -scheme AgentBar -configuration Debug -derivedDataPath build
open build/Build/Products/Debug/AgentBar.app
```

The default test run skips the system Keychain integration test. To opt in locally:

```sh
AGENTBAR_RUN_SYSTEM_KEYCHAIN_TESTS=1 ./scripts/test.sh
```

## Unsigned Release (supported for v0.1.0)

Apple Developer ID signing and notarization are **not** assumed in a source checkout.

```sh
./scripts/build-unsigned-release.sh
```

This runs tests (unless `SKIP_TESTS=1`), produces an ad-hoc signed Release app, copies it under `dist/`, and writes a SHA-256 of the executable.

Gatekeeper will warn on first launch of an unsigned app. That is expected.

## Notarized DMG (manual, credentials required)

`scripts/release.sh` archives with Developer ID, notarizes, staples, and builds a styled DMG. It requires `DEVELOPMENT_TEAM`, a stored `notarytool` profile named `AgentBar`, and `create-dmg`.

Do not publish a DMG from CI without those credentials.

## GitHub Releases

Binaries for *this* repository should come from [github.com/sgoel2be24-cyber/AgentBar/releases](https://github.com/sgoel2be24-cyber/AgentBar/releases) once a maintainer publishes them. Do not treat [scari/AgentBar](https://github.com/scari/AgentBar) releases as builds of this project.
