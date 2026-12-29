#!/bin/sh
# Builds build/viewer, ../app/lib/libfast.dylib and "build/Farside Host.app", signed with a key made on this Mac. A steady
# signature is what lets the other Mac remember its permissions between builds.
set -eu
cd "$(dirname "$0")"
C="$HOME/.config/mac-screen-sharing"; K="$C/signing.keychain-db"
mkdir -p "$C" build; chmod 700 "$C"
if [ -z "${FARSIDE_SIGN:-}" ] && [ ! -f "$K" ]; then
  umask 077; T=$(mktemp -d); openssl rand -hex 24 > "$C/signing-password"; P=$(cat "$C/signing-password")
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=Fast Screen Host (local)" -keyout "$T/k" -out "$T/c" \
    -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$T/k" -in "$T/c" -out "$T/p" -passout "pass:$P"
  security create-keychain -p "$P" "$K"; security unlock-keychain -p "$P" "$K"
  security import "$T/p" -k "$K" -f pkcs12 -P "$P" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$P" "$K" >/dev/null 2>&1
  rm -rf "$T"; umask 022
fi
export PATH="$HOME/.blood/bin:$PATH"; mkdir -p ../predict/build
(cd ../predict && blood build predict --opt 3 --emit staticlib --rt-prefix predict_rt --emit-header build/predict.h -o build/libpredict.a >/dev/null)
P=../predict/build/libpredict.a
mkdir -p ../pace/build; (cd ../pace && blood build pace --opt 3 --emit staticlib --rt-prefix pace_rt --emit-header build/pace.h -o build/libpace.a >/dev/null)
mkdir -p ../spare/build; (cd ../spare && blood build spare --opt 3 --emit staticlib --rt-prefix spare_rt --emit-header build/spare.h -o build/libspare.a >/dev/null)
R=../spare/build/libspare.a
T="-target arm64-apple-macos15.0"; U=""; [ -z "${FARSIDE_SPARKLE:-}" ] || U="-F $FARSIDE_SPARKLE -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks"
A="build/Farside Host.app"; rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" build/h build/v; cp ../icon/Farside.icns "$A/Contents/Resources/"
cp Info.plist "$A/Contents/"; cp host.swift build/h/main.swift; cp viewer.swift build/v/main.swift
swiftc -O -swift-version 5 -suppress-warnings $T $U -import-objc-header private.h link.swift share.swift spare.swift scene.swift update.swift build/h/main.swift ../pace/build/libpace.a $R -o "$A/Contents/MacOS/Farside Host" -Xlinker -undefined -Xlinker dynamic_lookup & a=$!
swiftc -O -swift-version 5 -suppress-warnings -import-objc-header private.h link.swift share.swift spare.swift ahead.swift player.swift build/v/main.swift $P $R -o build/viewer & b=$!
mkdir -p ../app/lib; swiftc -O -swift-version 5 -suppress-warnings $T $U -import-objc-header private.h -emit-library -module-name fast link.swift share.swift spare.swift ahead.swift player.swift update.swift embed.swift $P $R -o ../app/lib/libfast.dylib -Xlinker -install_name -Xlinker @rpath/libfast.dylib & c=$!
wait $a; wait $b; wait $c
../release/finish.sh "$PWD/$A" farside-host
