#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="${APP_PATH:-dist/TaskPanel.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -target "$(uname -m)-apple-macos14.0" -swift-version 5 -O main.swift -o "$app/Contents/MacOS/TaskPanel"
icon_work="$(mktemp -d)"
trap 'rm -rf "$icon_work"' EXIT
mkdir "$icon_work/TaskPanel.iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Branding/TaskPanel.png --out "$icon_work/TaskPanel.iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" Branding/TaskPanel.png --out "$icon_work/TaskPanel.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icon_work/TaskPanel.iconset" -o "$app/Contents/Resources/TaskPanel.icns"
cp Branding/TaskPanel.png Branding/MenuBar.png "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>TaskPanel</string><key>CFBundleIdentifier</key><string>org.taskpanel.mac</string><key>CFBundleName</key><string>TaskPanel</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>6</string><key>CFBundleShortVersionString</key><string>0.1.5</string><key>CFBundleIconFile</key><string>TaskPanel.icns</string><key>LSUIElement</key><true/><key>UTExportedTypeDeclarations</key><array><dict><key>UTTypeIdentifier</key><string>org.taskpanel.mac.task-row</string><key>UTTypeDescription</key><string>TaskPanel task row</string><key>UTTypeConformsTo</key><array><string>public.data</string></array></dict></array></dict></plist>
PLIST
rm -f "$app/Contents/Resources/google-client.json"
if [[ -n "${GOOGLE_DESKTOP_CLIENT_FILE:-}" ]]; then cp "$GOOGLE_DESKTOP_CLIENT_FILE" "$app/Contents/Resources/google-client.json"; fi
codesign --force --sign "${SIGN_IDENTITY:--}" --options runtime "$app"
