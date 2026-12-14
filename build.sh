#!/bin/zsh
# Builds ScriptBar.app and installs it in ~/Applications.
set -e
cd "${0:A:h}"
mkdir -p build && swiftc -O -parse-as-library -target arm64-apple-macos14.0 -o build/ScriptBar Sources/ScriptBar/*.swift
APP=build/ScriptBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp build/ScriptBar "$APP/Contents/MacOS/ScriptBar"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.victor.scriptbar.app</string>
  <key>CFBundleName</key><string>ScriptBar</string>
  <key>CFBundleExecutable</key><string>ScriptBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP"
mkdir -p ~/Applications
pkill -x ScriptBar 2>/dev/null || true
rm -rf ~/Applications/ScriptBar.app
cp -R "$APP" ~/Applications/
echo "Installed ~/Applications/ScriptBar.app"
