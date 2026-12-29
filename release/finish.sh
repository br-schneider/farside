#!/bin/sh
set -eu
cd "$(dirname "$0")"
A=$1 NAME=$2 V=$(cat ../VERSION) P="$1/Contents/Info.plist"; B=/usr/libexec/PlistBuddy
C="$HOME/.config/mac-screen-sharing"; K="$C/signing.keychain-db"
$B -c "Add :CFBundleShortVersionString string $V" -c "Add :CFBundleVersion string $V" "$P"
L="$A/Contents/Resources/Licenses"; mkdir -p "$L"; cp ../LICENSE ../NOTICE "$L/"
for f in LICENSE THIRD-PARTY-NOTICES.md UNICODE-LICENSE.txt; do cp "$HOME/.blood/default/$f" "$L/Blood-$f"; done
if [ -n "${FARSIDE_SPARKLE:-}" ]; then
  mkdir -p "$A/Contents/Frameworks"; ditto "$FARSIDE_SPARKLE/Sparkle.framework" "$A/Contents/Frameworks/Sparkle.framework"
  rm -rf "$A/Contents/Frameworks/Sparkle.framework/XPCServices" "$A/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"
  cp "$FARSIDE_SPARKLE/LICENSE" "$L/Sparkle-LICENSE"
  $B -c "Add :SUFeedURL string ${FARSIDE_FEED:-https://github.com/br-schneider/farside/releases/latest/download}/$NAME.xml" -c "Add :SUPublicEDKey string $(cat public-key)" \
    -c "Add :SUEnableAutomaticChecks bool true" -c "Add :SUAutomaticallyUpdate bool true" -c "Add :SUVerifyUpdateBeforeExtraction bool true" -c "Add :SURequireSignedFeed bool true" "$P"
fi
if [ -n "${FARSIDE_SIGN:-}" ]; then
  sign() { codesign --force --timestamp --options runtime -s "$FARSIDE_SIGN" "$@"; }; E=""
else
  security unlock-keychain -p "$(cat "$C/signing-password")" "$K"
  sign() { codesign --force --options runtime --keychain "$K" -s "Fast Screen Host (local)" "$@"; }; E="--entitlements local.entitlements"
fi
F="$A/Contents/Frameworks/Sparkle.framework"
if [ -d "$F" ]; then sign "$F/Versions/B/Autoupdate"; sign "$F/Versions/B/Updater.app"; sign "$F"; fi
[ ! -f "$A/Contents/MacOS/lib/libfast.dylib" ] || sign "$A/Contents/MacOS/lib/libfast.dylib"
sign $E "$A"
codesign --verify --deep --strict "$A"; echo "built $A $V"
