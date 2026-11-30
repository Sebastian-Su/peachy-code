#!/bin/bash
# Build a runnable Peachy Code.app bundle from the SwiftPM release build.
# Usage: scripts/build-app.sh [output-dir]
#   output-dir defaults to ./dist
#
# SwiftPM only produces a bare executable; this script assembles the full
# .app bundle (Info.plist, resources, SPM resource bundle, Sparkle framework,
# icon) so it can be double-clicked and later packaged into a DMG.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${1:-$REPO/dist}"
APP_NAME="PeachyPet"
EXEC_NAME="PeachyPet"
APP="$OUT_DIR/$APP_NAME.app"

echo "── Release build ──────────────────────────────"
swift build -c release --package-path "$REPO" -Xswiftc -DPEACHY_APP_BUNDLE
BIN="$(swift build -c release --package-path "$REPO" -Xswiftc -DPEACHY_APP_BUNDLE --show-bin-path)"
echo "bin: $BIN"

echo "── Assemble bundle ────────────────────────────"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"
mkdir -p "$APP/Contents/Frameworks"

# Executable
cp "$BIN/$EXEC_NAME" "$APP/Contents/MacOS/$EXEC_NAME"

# Info.plist (CFBundleExecutable must match EXEC_NAME)
cp "$REPO/Info.plist" "$APP/Contents/Info.plist"

# App builds read standard Contents/Resources instead of SwiftPM's build-relative bundle.
cp "$REPO/Sources/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
for dir in Defaults Fonts Images Extensions en.lproj zh.lproj; do
  [ -d "$REPO/Sources/Resources/$dir" ] && cp -R "$REPO/Sources/Resources/$dir" "$APP/Contents/Resources/$dir"
done

# Paseo remote bridge: bundled from the official SDK at build time (about 5 MB, not committed).
BRIDGE="$REPO/tools/paseo-bridge"
(cd "$BRIDGE" && npm ci --ignore-scripts --silent && npm run build --silent)
mkdir -p "$APP/Contents/Resources/PaseoBridge"
cp "$BRIDGE/dist/paseo-bridge.mjs" "$APP/Contents/Resources/PaseoBridge/paseo-bridge.mjs"

"$REPO/scripts/verify-app-bundle-resources.sh" "$APP"

# Sparkle framework — the release executable links @rpath/Sparkle.framework
# with rpath @loader_path (the MacOS dir), so place it beside the executable.
cp -R "$BIN/Sparkle.framework" "$APP/Contents/MacOS/Sparkle.framework"
# Also add an explicit rpath to Frameworks for robustness and copy there too.
cp -R "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/$EXEC_NAME" 2>/dev/null || true

echo "── Codesign ───────────────────────────────────"
# Sign with a stable identity so macOS TCC (Accessibility) permissions survive
# rebuilds. Ad-hoc signatures change their cdhash every rebuild, which revokes
# previously-granted Accessibility permission — breaking the global hotkey and
# window-raise features. Override with SIGN_IDENTITY env var; defaults to the
# local Apple Development certificate.
SIGN_IDENTITY="${SIGN_IDENTITY:-Apple Development: alwuiyth@163.com (VUMHK7A4LC)}"
ENTITLEMENTS="$REPO/Sources/PeachyPet.entitlements"

# Sign nested framework first, then the app bundle (deep sign is unreliable for
# frameworks). Include entitlements so the app has the declared capabilities.
codesign --force --sign "$SIGN_IDENTITY" \
  "$APP/Contents/Frameworks/Sparkle.framework" 2>&1 | tail -1 || true
codesign --force --sign "$SIGN_IDENTITY" \
  "$APP/Contents/MacOS/Sparkle.framework" 2>&1 | tail -1 || true
codesign --force --sign "$SIGN_IDENTITY" \
  --entitlements "$ENTITLEMENTS" \
  --options runtime \
  "$APP" 2>&1 | tail -2 || true

echo "── Verify signature ───────────────────────────"
codesign --verify --deep --verbose=1 "$APP" 2>&1 | tail -2 || true
codesign -dv "$APP" 2>&1 | grep -iE "Identifier|Authority|TeamIdentifier" | head -3

# Hard gate: a real signing identity is REQUIRED. Ad-hoc / missing-team builds
# change their cdhash and silently revoke TCC (Accessibility) grants, breaking
# the global hotkey. Fail loudly instead of shipping a broken bundle.
SIG_INFO="$(codesign -dvv "$APP" 2>&1)"
# Here-strings, not pipes: grep -q exits on the first match, and under pipefail the
# writer's SIGPIPE would fail the check at random.
if grep -q "Signature=adhoc" <<< "$SIG_INFO"; then
  echo "ERROR: bundle is ad-hoc signed. Set SIGN_IDENTITY to a real Apple Development identity." >&2
  echo "  Available identities: security find-identity -v -p codesigning" >&2
  exit 1
fi
if ! grep -q "TeamIdentifier=[A-Z0-9]" <<< "$SIG_INFO"; then
  echo "ERROR: bundle has no TeamIdentifier. Signing did not use a valid certificate." >&2
  exit 1
fi

echo "── Done ───────────────────────────────────────"
echo "App: $APP"
echo "Executable arch: $(lipo -archs "$APP/Contents/MacOS/$EXEC_NAME" 2>/dev/null || echo unknown)"
