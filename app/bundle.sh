#!/bin/sh
# Makes "app/build/Farside.app", signed with the key made by ../fast/build.sh so that its
# Accessibility permission (used to pass on shortcuts like Cmd-Tab) survives rebuilds.
set -eu
cd "$(dirname "$0")"; export PATH="$HOME/.blood/bin:$PATH"
A="build/Farside.app"
[ -f lib/libfast.dylib ] || ../fast/build.sh >/dev/null
rm -rf "$A"; blood build app.main -o ./app >/dev/null
mkdir -p "$A/Contents/MacOS/lib" "$A/Contents/Resources"; cp ../icon/Farside.icns "$A/Contents/Resources/"; cp app "$A/Contents/MacOS/Farside"; cp lib/libfast.dylib "$A/Contents/MacOS/lib/"
cat > "$A/Contents/Info.plist" <<X
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.br-schneider.farside</string>
<key>CFBundleName</key><string>Farside</string>
<key>CFBundleIconFile</key><string>Farside</string>
<key>CFBundleExecutable</key><string>Farside</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>To reach the Mac you want to control.</string>
</dict></plist>
X
../release/finish.sh "$PWD/$A" farside
