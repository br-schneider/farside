#!/bin/sh
set -eu
D="$(cd "$(dirname "$0")" && pwd)/sparkle"; V=2.11.1
SUM=a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628
if [ ! -d "$D/Sparkle.framework" ]; then
  T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
  curl -fsSL -o "$T/s.zip" "https://github.com/sparkle-project/Sparkle/releases/download/$V/Sparkle-for-Swift-Package-Manager.zip"
  echo "$SUM  $T/s.zip" | shasum -a 256 -c - >/dev/null
  mkdir "$T/x"; ditto -x -k "$T/s.zip" "$T/x"; mkdir -p "$D"
  ditto "$T/x/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$D/Sparkle.framework"
  ditto "$T/x/bin" "$D/bin"; cp "$T/x/LICENSE" "$D/"
fi
echo "$D"
