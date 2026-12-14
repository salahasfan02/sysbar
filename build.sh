#!/bin/sh
# Builds SysBar.app next to this script. Usage: ./build.sh && open SysBar.app
set -e
cd "$(dirname "$0")"
APP=SysBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14 main.swift -o "$APP/Contents/MacOS/SysBar"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>SysBar</string>
  <key>CFBundleIdentifier</key><string>com.salahasfan.sysbar</string>
  <key>CFBundleExecutable</key><string>SysBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
codesign -s - --force "$APP"
echo "Built $APP"
