#!/usr/bin/env bash
set -euo pipefail

# Local unsigned Release build used when Developer ID / notarization
# credentials are not available. This is the supported v0.1.0 distribution
# path for source checkouts.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-$ROOT_DIR/build-release}"
SKIP_TESTS="${SKIP_TESTS:-0}"

if [[ "$SKIP_TESTS" != "1" ]]; then
  echo "==> Tests"
  "$ROOT_DIR/scripts/test.sh"
fi

echo "==> Unsigned Release build"
xcodebuild build \
  -project "$ROOT_DIR/AgentBar.xcodeproj" \
  -scheme AgentBar \
  -configuration Release \
  -destination "platform=macOS,arch=$(uname -m)" \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM= \
  ENABLE_HARDENED_RUNTIME=NO

APP_PATH="$DERIVED_DATA_PATH/Build/Products/Release/AgentBar.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "Release app not found at $APP_PATH" >&2
  exit 1
fi

DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
mkdir -p "$DIST_DIR"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
COPY_PATH="$DIST_DIR/AgentBar-0.1.0-unsigned-$STAMP.app"
rm -rf "$COPY_PATH"
cp -R "$APP_PATH" "$COPY_PATH"

CHECKSUM_PATH="$DIST_DIR/AgentBar-0.1.0-unsigned-$STAMP.sha256"
/usr/bin/shasum -a 256 "$COPY_PATH/Contents/MacOS/AgentBar" | tee "$CHECKSUM_PATH"

echo ""
echo "Unsigned app: $COPY_PATH"
echo "Checksum:     $CHECKSUM_PATH"
echo ""
echo "Notarized DMG distribution still requires Apple credentials:"
echo "  DEVELOPMENT_TEAM=YOUR_TEAM_ID ./scripts/release.sh"
