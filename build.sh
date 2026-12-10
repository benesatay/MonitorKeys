#!/bin/bash
set -e
cd "$(dirname "$0")"
pkill -x MonitorKeys 2>/dev/null || true
rm -rf build/MonitorKeys.app; mkdir -p build/MonitorKeys.app/Contents/MacOS
swiftc -O -target arm64-apple-macos14.0 main.swift -o build/MonitorKeys.app/Contents/MacOS/MonitorKeys
cat > build/MonitorKeys.app/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MonitorKeys</string><key>CFBundleIdentifier</key><string>local.monitorkeys</string>
<key>CFBundleName</key><string>MonitorKeys</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1</string><key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>14.0</string><key>LSUIElement</key><true/><key>CFBundleInfoDictionaryVersion</key><string>6.0</string><key>NSPrincipalClass</key><string>NSApplication</string><key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
</dict></plist>
P
codesign --force --sign - build/MonitorKeys.app
echo "Derlendi: $PWD/build/MonitorKeys.app"
