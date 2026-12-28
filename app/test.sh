#!/bin/sh
# Builds the app and checks it against published login vectors and a stand-in server on this Mac.
# Opens windows for about 20 seconds; leave the keyboard alone. Never contacts a real Mac.
set -eu
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
xcrun clang -O2 -Wall srp.c srp_test.c -o srp_test && ./srp_test
blood build app.main -o ./app
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
export SCREENSHARE_HOST=127.0.0.1 SCREENSHARE_USER=tester SCREENSHARE_TEST_PASSWORD="stand-in password" SCREENSHARE_TEST_SECONDS=7
bad=0
run() { # mode port, text the client or server must print
  python3 -u fake_mac.py "$2" "$1" >"$D/$1.srv" 2>&1 & sleep 1
  SCREENSHARE_PORT=$2 ./app >"$D/$1.cli" 2>&1 || true
  sleep 0.3
}
need() { if grep -q -- "$2" "$D/$1".*; then echo "ok    $1: $2"; else echo "FAIL  $1: $2"; bad=1; fi; }
run ok 6100
for t in "password accepted" "buttons=1 at 320,400" "key down sym=61 code=0" "key down sym=71 code=12" "scroll points=0,-30" "released the keyboard: yes"; do need ok "$t"; done
if grep -q "sym=7a" "$D/ok.srv"; then echo "FAIL  a key leaked after release"; bad=1; else echo "ok    ok: nothing sent after release"; fi
run wrong 6101 & run imposter 6102 & run tamper 6103 & run weak 6104 & wait
need wrong "password wasn't accepted"; need imposter "could not prove it is your Mac"
need tamper "damaged or tampered with"; need weak "nothing was sent"
[ $bad = 0 ] && echo "all passed" || { cat "$D"/*; exit 1; }
