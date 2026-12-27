#!/bin/bash
# Builds Overdub.app. Run: ./build-app.sh
set -euo pipefail
cd "$(dirname "$0")"

APP="$HOME/Applications/Overdub.app"
swift build -c release

# A running copy must quit before its binary is replaced. macOS kills a
# process whose code signature changes underneath it (SIGKILL, CODESIGNING).
pkill -x Overdub 2>/dev/null || true
sleep 1

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Overdub "$APP/Contents/MacOS/Overdub"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# macOS pins an Accessibility grant to the exact code signature. An ad hoc
# signature changes on every rebuild, which silently revokes the grant and
# makes the app ask for permission it already had. A real signing identity
# keeps the same fingerprint across builds, so permission is granted once.
IDENTITY="${OVERDUB_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITY=$(security find-identity -v -p codesigning \
    | awk '/Apple Development|Developer ID Application/ {print $2; exit}')
fi

# The microphone entitlement is required under hardened runtime. Without it
# macOS denies audio input silently and never shows the permission prompt.
# The script already moved into its own folder above, so the path is local.
# "$(dirname "$0")" here pointed at the wrong place when the script was run
# from another folder (for example, ./overdub/build-app.sh), and signing failed after the
# running copy was already quit and its binary replaced.
ENT="Resources/Overdub.entitlements"

if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" \
    --identifier io.github.gitandmaybehub.overdub \
    --options runtime \
    --entitlements "$ENT" \
    "$APP"
  echo "signed with identity $IDENTITY"
else
  codesign --force --sign - \
    --identifier io.github.gitandmaybehub.overdub \
    --entitlements "$ENT" \
    "$APP"
  echo "ad hoc signed: Accessibility must be re-granted after each rebuild"
fi

echo "built $APP"
