#!/bin/bash
# Builds a release binary and wraps it in BestDisplay.app (menu bar only, no Dock icon).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/BestDisplay"

APP="BestDisplay.app"
ICON_INFO="$(mktemp)"
trap 'rm -f "$ICON_INFO"' EXIT
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BestDisplay"
# actool runs in a shared background process with its own working directory, so use full paths.
xcrun actool --compile "$PWD/$APP/Contents/Resources" \
    --platform macosx --minimum-deployment-target 26.0 --app-icon AppIcon \
    --output-partial-info-plist "$ICON_INFO" --output-format human-readable-text \
    --errors --warnings --notices "$PWD/Resources/AppIcon.icon"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Best Display</string>
  <key>CFBundleDisplayName</key><string>Best Display</string>
  <key>CFBundleIdentifier</key><string>com.bestdisplay.app</string>
  <key>CFBundleExecutable</key><string>BestDisplay</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.3.2</string>
  <key>CFBundleVersion</key><string>10</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

/usr/libexec/PlistBuddy -c "Merge $ICON_INFO" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null
echo "Built $(pwd)/$APP"
