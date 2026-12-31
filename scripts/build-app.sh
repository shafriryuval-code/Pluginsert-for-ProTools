#!/bin/bash
# Builds Pluginsert.app into ./build. Requires Xcode or the Command Line Tools (Swift 5.9+).
set -euo pipefail
cd "$(dirname "$0")/.."

# Build cache lives on this Mac, not in the project folder: the project is synced through Google
# Drive, and a cache made on the other Mac (different path) breaks the build.
SCRATCH="$HOME/Library/Caches/Pluginsert-build"
swift build -c release --scratch-path "$SCRATCH"
BIN="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)/Pluginsert"

APP="build/Pluginsert.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Pluginsert"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # made by scripts/make-icon.sh

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Pluginsert</string>
    <key>CFBundleDisplayName</key><string>Pluginsert</string>
    <key>CFBundleIdentifier</key><string>local.pluginsert.Pluginsert</string>
    <key>CFBundleExecutable</key><string>Pluginsert</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.2.2</string>
    <key>CFBundleVersion</key><string>5</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSLocalNetworkUsageDescription</key><string>Pluginsert serves its iPad page on your local network.</string>
    <key>NSBonjourServices</key><array><string>_http._tcp</string></array>
</dict>
</plist>
PLIST

# Ad-hoc signature (as before); set CODESIGN_IDENTITY="Developer ID Application: …" to use yours.
codesign --force --sign "${CODESIGN_IDENTITY:--}" "$APP"
echo "Built $APP"

# Install: the user launches Pluginsert from the Dock (next to Pro Tools), which points at
# /Applications/Pluginsert.app — so every build replaces that copy and relaunches it.
# Set NO_INSTALL=1 to only build.
if [ "${NO_INSTALL:-0}" != "1" ]; then
    INSTALLED="/Applications/Pluginsert.app"
    pkill -x Pluginsert 2>/dev/null && sleep 1 || true
    rm -rf "$INSTALLED"
    ditto "$APP" "$INSTALLED"
    # Ad-hoc signing: macOS forgets the Accessibility permission on every build.
    tccutil reset Accessibility local.pluginsert.Pluginsert >/dev/null 2>&1 || true
    open "$INSTALLED"
    # The user flips the switch themselves; open the right page for them.
    open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    echo "Installed and opened $INSTALLED — re-enable Pluginsert in System Settings › Privacy & Security › Accessibility."
fi
