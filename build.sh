#!/bin/bash
set -eu
cd "$(dirname "$0")"
app=dist/TaskPanel.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -target "$(uname -m)-apple-macos14.0" -swift-version 5 -O main.swift -o "$app/Contents/MacOS/TaskPanel"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>TaskPanel</string><key>CFBundleIdentifier</key><string>org.taskpanel.mac</string><key>CFBundleName</key><string>TaskPanel</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>0.1</string><key>LSUIElement</key><true/></dict></plist>
PLIST
rm -f "$app/Contents/Resources/google-client.json"
if [[ -n "${GOOGLE_DESKTOP_CLIENT_FILE:-}" ]]; then cp "$GOOGLE_DESKTOP_CLIENT_FILE" "$app/Contents/Resources/google-client.json"; fi
codesign --force --sign "${SIGN_IDENTITY:--}" --options runtime "$app"
