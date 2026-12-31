#!/bin/sh
# Builds the app and checks it against published login vectors and a stand-in server on this Mac.
# Opens windows for about 40 seconds; leave the keyboard alone. Never contacts a real Mac.
set -eu
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
xcrun clang -O2 -Wall srp.c srp_test.c -o srp_test && ./srp_test
left_by_a_release() { otool -L lib/libfast.dylib | grep -q Sparkle; }
if [ ! -f lib/libfast.dylib ] || left_by_a_release; then ../fast/build.sh >/dev/null; fi
rm -rf build/Farside.app; blood build app.main -o ./app
mkdir -p ../fast/build/st; cp ../fast/share_test.swift ../fast/build/st/main.swift
swiftc -O -swift-version 5 -suppress-warnings ../fast/link.swift ../fast/share.swift ../fast/build/st/main.swift -o ../fast/build/share_test
mkdir -p ../fast/build/at; cp ../fast/attack_test.swift ../fast/build/at/main.swift
(cd ../fast && swiftc -O -swift-version 5 -suppress-warnings -import-objc-header private.h link.swift share.swift spare.swift ahead.swift player.swift build/at/main.swift ../predict/build/libpredict.a ../spare/build/libspare.a -o build/attack_test)
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
export SCREENSHARE_HOST=127.0.0.1 SCREENSHARE_USER=tester SCREENSHARE_TEST_PASSWORD="stand-in password" SCREENSHARE_TEST_SECONDS=7
bad=0
../fast/build/share_test >"$D/share.txt" 2>&1 & share=$!
../fast/build/attack_test || bad=1
wait $share || bad=1; cat "$D/share.txt"
run() { # mode port, text the client or server must print
  python3 -u fake_mac.py "$2" "$1" >"$D/$1.srv" 2>&1 & sleep 1
  SCREENSHARE_PORT=$2 ./app >"$D/$1.cli" 2>&1 || true
  sleep 0.3
}
need() { if grep -q -- "$2" "$D/$1".*; then echo "ok    $1: $2"; else echo "FAIL  $1: $2"; bad=1; fi; }
run ok 6100
for t in "password accepted" "buttons=1 at 320,400" "key down sym=61 code=0" "key down sym=71 code=12" "key down sym=77 code=13" "key down sym=68 code=4" "key down sym=6d code=46" "menu stays while controlling: yes" "an open menu gets the keyboard: yes" "another window gets the keyboard: yes" "closing it gives the keyboard back: yes" "code=160" "scroll points=0,-30" "released the keyboard: yes"; do need ok "$t"; done
if grep -q "sym=7a" "$D/ok.srv"; then echo "FAIL  a key leaked after release"; bad=1; else echo "ok    ok: nothing sent after release"; fi
run wrong 6101 & run imposter 6102 & run tamper 6103 & run weak 6104 & wait
need wrong "password wasn't accepted"; need imposter "could not prove it is your Mac"
need tamper "damaged or tampered with"; need weak "nothing was sent"
# Our own link, with the sender's test square on a display that has no monitor.
H="../fast/build/Farside Host.app/Contents/MacOS/Farside Host"
head -c 32 /dev/urandom >"$D/key"; head -c 32 /dev/urandom >"$D/other"; chmod 600 "$D/key" "$D/other"
"$H" --bind 127.0.0.1 --key "$D/key" --port 6110 --virtual 1280x800@60 --test-square --log-input --mbps 25 --seconds 22 >"$D/fast.srv" 2>&1 & sleep 3
SCREENSHARE_TEST_PASSWORD= SCREENSHARE_FAST_PORT=6110 SCREENSHARE_FAST_TEST_KEY="$D/key" ./app >"$D/fast.cli" 2>&1 && echo "ok    fast: showed pictures" || { echo "FAIL  fast: no pictures"; bad=1; }
SCREENSHARE_TEST_PASSWORD= SCREENSHARE_FAST_PORT=6110 SCREENSHARE_FAST_TEST_KEY="$D/other" ./app >"$D/stranger.cli" 2>&1 || true
wait
need fast "viewer connected"; need fast "input 1 0 x1 at 2"; need fast "input 2 0 x1"; need fast "input 3 0"; need fast "input 3 1 .*holding 20002"; need fast "input 3 2 .*holding 0"; need fast "input 3 55"; need fast "input 3 12"; need fast "input 3 13"; need fast "input 3 4 "; need fast "input 3 46"; need fast "menu stays while controlling: yes"; need fast "an open menu gets the keyboard: yes"; need fast "another window gets the keyboard: yes"; need fast "closing it gives the keyboard back: yes"; need fast "input 3 160"; need fast "input 4 160"; need fast "input 5"; need fast "released the keyboard: yes"; need fast "viewer left"
if grep -q "input 3 6 " "$D/fast.srv"; then echo "FAIL  fast: a key leaked after release"; bad=1; else echo "ok    fast: nothing sent after release"; fi
if awk '/input 4 58 /{up=1} /input 1 1 /{exit !up} END{if(!up)exit 1}' "$D/fast.srv"; then echo "ok    fast: let go of a key whose release never came"; else echo "FAIL  fast: a key stayed held during a click"; bad=1; fi
need stranger "didn't answer"
[ "$(grep -c 'viewer connected' "$D/fast.srv")" = 1 ] && echo "ok    stranger: wrong key refused" || { echo "FAIL  stranger got in"; bad=1; }
"$H" --bind 127.0.0.1 --key "$D/key" --port 6111 --virtual 1280x800@60 --test-square --mbps 25 --seconds 20 >"$D/attacked.srv" 2>&1 & sleep 3
../fast/build/attack_test --only none --host-key "$D/key" --port 6111 || bad=1
wait $! || { echo "FAIL  attack: the sender crashed"; bad=1; }
"$H" --serve --bind 127.0.0.1 --key "$D/key" --port 6112 --virtual 1280x800@60 --test-square --seconds 18 --log "$D/sleep.srv" >/dev/null 2>&1 & host=$!; sleep 3
holds() { pmset -g assertions | grep -c "pid $host(.*PreventUserIdle" || true; }
screen() { for i in 1 2 3 4 5 6 7 8 9 10; do [ "$(holds)" = "$2" ] && break; sleep 0.5; done; [ "$(holds)" = "$2" ] && echo "ok    sleep: $1" || { echo "FAIL  sleep: $1"; bad=1; }; }
screen "nobody connected, the screen may sleep" 0
../fast/build/attack_test --only stay --host-key "$D/key" --port 6112 --seconds 4 >"$D/stay.cli" &
screen "connected, the screen stays on" 2
wait $!
screen "after leaving, the screen may sleep again" 0
wait $host || { echo "FAIL  sleep: the sender crashed"; bad=1; }
need sleep "the screen may sleep"
[ $bad = 0 ] && echo "all passed" || { cat "$D"/*; exit 1; }
