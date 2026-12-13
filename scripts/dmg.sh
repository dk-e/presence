#!/bin/bash
# Packages Presence.app into a drag-to-install disk image.
#
#   ./scripts/dmg.sh                 # builds the app, then dist/Presence-<version>.dmg
#   ./scripts/dmg.sh path/to/Presence.app
#
# The window layout (background, icon positions, hidden toolbars) is written
# straight into the image's .DS_Store by dmgbuild, so this needs no Finder
# scripting and runs the same on a headless CI machine.
set -euo pipefail

cd "$(dirname "$0")/.."

APP="${1:-dist/Presence.app}"
if [[ $# -eq 0 ]]; then
    ./scripts/bundle.sh "$APP"
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="dist/Presence-${VERSION}.dmg"

# dmgbuild in a private venv, pinned, so nothing leaks into the system Python.
VENV=.build/dmg-venv
if [[ ! -x "$VENV/bin/dmgbuild" ]]; then
    python3 -m venv "$VENV"
    "$VENV/bin/pip" install --quiet "dmgbuild==1.6.5"
fi

mkdir -p dist
rm -f "$DMG"

"$VENV/bin/dmgbuild" \
    -s scripts/dmg-settings.py \
    -D app="$APP" \
    -D background=Resources/dmg-background.tiff \
    "Presence" "$DMG"

# Same ad-hoc signature as the app, so the image itself isn't flagged as
# damaged. Notarisation would need a paid Developer ID.
codesign --force --sign - "$DMG" 2>/dev/null || true

echo "Built $DMG"
