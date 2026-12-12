#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/local-env.sh
swift build -c release --product TriMouse
bin="$(swift build -c release --show-bin-path)/TriMouse"
app="$PWD/build/TriMouse.app"
mkdir -p "$app/Contents/MacOS"
install -m 755 "$bin" "$app/Contents/MacOS/TriMouse"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.trimouse.TriMouse</string>
<key>CFBundleName</key><string>TriMouse</string>
<key>CFBundleExecutable</key><string>TriMouse</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict --verbose=2 "$app"
file "$app/Contents/MacOS/TriMouse"
echo "$app"
