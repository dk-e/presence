#!/bin/bash
# Builds Presence.app from the SwiftPM executable.
#
# SwiftPM only produces a bare binary, which macOS won't treat as an app: it
# can't be launched from Finder, can't register as a login item, and dies with
# the terminal that started it. This wraps it in the minimum viable bundle.
#
#   ./scripts/bundle.sh                         # → /Applications/Presence.app
#   ./scripts/bundle.sh ~/Applications/Presence.app
#   BUNDLE_ID=com.you.presence ./scripts/bundle.sh
#   VERSION=1.2.0 ./scripts/bundle.sh dist/Presence.app
#
# For a distributable disk image, see scripts/dmg.sh.
set -euo pipefail

cd "$(dirname "$0")/.."

APP="${1:-/Applications/Presence.app}"

# Your own reverse-DNS name, so your build doesn't share an identity (and
# Keychain/login-item approvals) with anyone else's.
BUNDLE_ID="${BUNDLE_ID:-my.dann.presence}"

# From the nearest tag (v1.2.0 → 1.2.0) unless given; the build number counts
# commits so every build is distinct.
VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.0.0}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

# Universal, so a release zip runs on Intel Macs too.
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Presence"

# Quit the copy being replaced, if it's running, or it'd keep running the old
# binary. Only that copy: a build to another path leaves yours alone.
if pkill -f "$APP/Contents/MacOS/Presence" 2>/dev/null; then
    sleep 1
    RELAUNCH=1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Presence"
# Drawn by design/render.swift.
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Presence</string>
    <key>CFBundleDisplayName</key>
    <string>Presence</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key>
    <string>Presence</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD}</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <!-- Menubar-only: no dock icon, no app switcher entry. -->
    <key>LSUIElement</key>
    <true/>
    <!-- Shown if Focus reporting is switched on. Only on/off is shared. -->
    <key>NSFocusStatusUsageDescription</key>
    <string>Presence can show on your site that you're in a Focus mode. Only whether Focus is on is shared, never which one.</string>
</dict>
</plist>
PLIST

# Ad-hoc signature. Not notarised — it's a local build — but signing keeps
# macOS from re-prompting for network access on every rebuild.
codesign --force --sign - "$APP" 2>/dev/null || true

[[ "${RELAUNCH:-}" == 1 ]] && open "$APP"

echo "Built $APP ($BUNDLE_ID $VERSION ($BUILD))"
