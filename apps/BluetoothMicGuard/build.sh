#!/usr/bin/env bash
set -euo pipefail

# Build BluetoothMicGuard.app from source and install to ~/Applications.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="${1:-$HOME/Applications/BluetoothMicGuard.app}"

mkdir -p "$APP_DIR/Contents/MacOS"
pkill -x BluetoothMicGuard 2>/dev/null || true

swiftc -O \
  -framework Cocoa \
  -framework CoreAudio \
  -framework SwiftUI \
  "$SCRIPT_DIR/main.swift" \
  -o "$APP_DIR/Contents/MacOS/BluetoothMicGuard"

cat > "$APP_DIR/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>BluetoothMicGuard</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.BluetoothMicGuard</string>
    <key>CFBundleName</key>
    <string>BluetoothMicGuard</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.1.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "Built $APP_DIR"
open "$APP_DIR"
