#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
version="${1:?usage: release/release.sh VERSION \"what changed\"}"
notes="${2:?usage: release/release.sh VERSION \"what changed\"}"
repo=br-schneider/farside profile=farside
export FARSIDE_SIGN="${FARSIDE_SIGN:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)}"
[[ -n "$FARSIDE_SIGN" ]] || { echo "no Developer ID Application certificate on this Mac"; exit 1 }
[[ -z "$(git status --porcelain)" && "$(git branch --show-current)" == main ]] || { echo "commit everything on main first"; exit 1 }
[[ -z "$(git ls-remote --tags origin "v$version")" ]] || { echo "$version was already released"; exit 1 }
[[ -n "${SKIP_TESTS:-}" ]] || app/test.sh

print -r -- "$version" > VERSION
export FARSIDE_SPARKLE="$(release/sparkle.sh)"
fast/build.sh; app/bundle.sh
out="release/out/$version"; rm -rf "$out"; mkdir -p "$out"/{farside,farside-host}
viewer="app/build/Farside.app" host="fast/build/Farside Host.app"

notarize() {
  xcrun notarytool submit "$1" --keychain-profile $profile --wait --output-format json > "$out/notary.json"
  [[ "$(plutil -extract status raw "$out/notary.json")" == Accepted ]] || { cat "$out/notary.json"; exit 1 }
}
pack() { ditto -c -k --keepParent "$1" "$2" }
pack "$viewer" "$out/a.zip"; notarize "$out/a.zip"; xcrun stapler staple -q "$viewer"
pack "$host" "$out/b.zip"; notarize "$out/b.zip"; xcrun stapler staple -q "$host"
rm "$out"/{a,b}.zip
pack "$viewer" "$out/farside/Farside-$version.zip"
pack "$host" "$out/farside-host/Farside-Host-$version.zip"
uvx --from dmgbuild==2.0.0 dmgbuild -s release/dmg.py -D farside="$viewer" -D host="$host" Farside "$out/Farside.dmg"
codesign --timestamp -s "$FARSIDE_SIGN" "$out/Farside.dmg"; notarize "$out/Farside.dmg"; xcrun stapler staple -q "$out/Farside.dmg"
spctl -a -t exec "$viewer"; spctl -a -t exec "$host"; spctl -a -t open --context context:primary-signature "$out/Farside.dmg"

feed() {
  print -r -- "$notes" > "$out/$1/$2.txt"
  "$FARSIDE_SPARKLE/bin/generate_appcast" --account farside --maximum-deltas 0 --embed-release-notes \
    --download-url-prefix "https://github.com/$repo/releases/download/v$version/" -o "$out/$1.xml" "$out/$1"
}
feed farside "Farside-$version"; feed farside-host "Farside-Host-$version"

git diff --quiet VERSION || git commit -qm "Release $version" VERSION
git tag "v$version"; git push -q origin main "v$version"
gh release create "v$version" --repo $repo --draft --title "Farside $version" --notes "$notes" \
  "$out/Farside.dmg" "$out"/farside/*.zip "$out"/farside-host/*.zip "$out"/farside.xml "$out"/farside-host.xml
echo "Draft ready. To publish it, and send it to everyone: gh release edit v$version --repo $repo --draft=false --latest"
