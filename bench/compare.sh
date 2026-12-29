#!/bin/bash
set -uo pipefail
usage() {
  cat <<'TEXT'
Measures an open screen sharing window with 0, 2 and 5% of packets dropped, the same way for any app.
Run it on the Mac you view from. The app must be open there and connected to the other Mac.

usage: bench/compare.sh APP SSH_HOST [TRIALS] [ROUNDS]
  APP       the app's name, such as Farside
  SSH_HOST  the other Mac, reachable with ssh and no password prompt
  TRIALS    pointer moves timed per round (20)
  ROUNDS    rounds at each loss (3)

LOSS="0" bench/compare.sh ...   only a clean connection; needs no admin password
HZ=120 bench/compare.sh ...     draw the test square 120 times a second instead of 60

Dropping packets needs an admin password on this Mac. It is undone at the end or on Ctrl-C.
macOS must allow your terminal Screen Recording and Accessibility.
Results are also saved as compare-APP-DATE.txt in the current folder.
TEXT
  exit 1
}
[ $# -ge 2 ] || usage
APP=$1; HOST=$2; TRIALS=${3:-20}; ROUNDS=${4:-3}; LOSS=${LOSS:-0 2 5}; HZ=${HZ:-60}
BENCH=$(cd "$(dirname "$0")" && pwd)
TMP=$(mktemp -d)
DROPS=no
for l in $LOSS; do
  case $l in *[!0-9]*) echo "LOSS is whole numbers, such as \"0 2 5\""; exit 1;; esac
  [ "$l" -le 30 ] || { echo "LOSS goes up to 30"; exit 1; }
  [ "$l" = 0 ] || DROPS=yes
done
ANCHOR=com.apple/screenshare-badnet; PIPE=4242; TOKEN=""
OUT="$PWD/compare-$APP-$(date +%Y%m%d-%H%M%S).txt"

app_pid() { lsappinfo info -only pid "$APP" | grep -oE '"?pid"? *= *[0-9]+' | grep -oE '[0-9]+' | head -1; }
PID=$(app_pid)
[ -n "$PID" ] || { echo "$APP isn't open on this Mac"; exit 1; }
clear_loss() {
  [ "$DROPS" = yes ] || return 0
  sudo -n pfctl -q -a "$ANCHOR" -F all 2>/dev/null
  sudo -n dnctl -q pipe delete $PIPE 2>/dev/null
  [ -z "$TOKEN" ] || sudo -n pfctl -q -X "$TOKEN" 2>/dev/null
  TOKEN=""
}
finish() { trap - EXIT INT TERM HUP; clear_loss; { kill $(jobs -p); wait; } 2>/dev/null; if [ -s "$OUT" ]; then echo "done, connection back to normal, results in $OUT"; else echo "stopped before any test ran"; fi; rm -rf "$TMP"; }
trap finish EXIT; trap 'exit 1' INT TERM HUP

if [ "$DROPS" = yes ]; then
  sudo -v || exit 1
  ( while sleep 50; do sudo -n -v || exit; done ) >/dev/null 2>&1 &
fi
NAME=$(ssh -G "$HOST" | awk '/^hostname /{print $2}')
V4=$(ssh "$HOST" ifconfig | awk '/inet /{print $2}' | grep -v -e '^127\.' -e '^100\.' -e '^169\.254\.')
V6=$(ssh "$HOST" ifconfig | awk '/inet6 /{print $2}' | grep -v -e '^fe80' -e '^::1' -e '^fd7a:115c')
PUB=$(ssh "$HOST" 'PATH="/opt/homebrew/bin:/usr/local/bin:/Applications/Tailscale.app/Contents/MacOS:$PATH"; command -v tailscale >/dev/null && tailscale netcheck 2>/dev/null' | sed -n 's/.*IPv4: yes, \([0-9.]*\):.*/\1/p')
[ -n "$V4" ] || { echo "couldn't read the other Mac's addresses over ssh"; exit 1; }
IF=$(route -n get "$(echo "$V4" | head -1)" | awk '/interface:/{print $2}')

set_loss() {
  clear_loss
  [ "$1" -gt 0 ] || return 0
  sudo -n dnctl -q pipe $PIPE config plr "$(awk "BEGIN{print $1/100}")" || return 1
  {
    for a in $V4 $PUB; do echo "dummynet in quick on $IF inet from $a to any pipe $PIPE"; done
    for a in $V6; do echo "dummynet in quick on $IF inet6 from $a to any pipe $PIPE"; done
  } | sudo -n pfctl -q -a "$ANCHOR" -f - 2>"$TMP/pf.txt" || { cat "$TMP/pf.txt"; return 1; }
  TOKEN=$(sudo -n pfctl -E 2>&1 | awk '/Token/{print $3}')
}

MINE=$(ifconfig "$IF" | awk '/inet6? /{sub(/%.*/,"",$2); print $2}' | tr '\n' ' ')
route_check() {
  [ "$DROPS" = yes ] || return 0
  sleep 14
  sudo -n perl -e 'alarm 12; exec @ARGV' tcpdump -lni "$IF" -c 1500 udp 2>/dev/null |
    awk -v mine="$MINE" -v far_list="$(echo $V4 $PUB $V6)" 'BEGIN{k=split(mine,m," "); for(i=1;i<=k;i++) own[m[i]]=1; k=split(far_list,m," "); for(i=1;i<=k;i++) far[m[i]]=1}
      {s=$3; sub(/\.[0-9]+$/,"",s); if(s in own) next; if(s in far) a++; else b[s]++}
      END{top=0; for(s in b){t+=b[s]; if(b[s]>top){top=b[s]; w=s}}
        kind=(w ~ /^(10|192\.168)\./)?"another address on this network":(w ~ /^2/ && w ~ /:/)?"an IPv6 address":"an internet address"
        printf "route: %d packets from the other Mac, %d from elsewhere", a, t; if(t) printf " (most from %s)", kind; print (a>=200)?"":"  CHECK THIS"}'
}

swiftc -O "$BENCH/onscreen.swift" -o "$TMP/onscreen" || exit 1
visible() { [ "$("$TMP/onscreen" "$(app_pid)")" = yes ]; }

exec > >(tee "$OUT") 2>&1
echo "$APP, $(date), $TRIALS trials, square at $HZ a second"
ssh "$HOST" "sw_vers -productVersion"
echo "switch to $APP now, then leave the mouse alone until you hear \"finished\""
for _ in $(seq 60); do visible && break; sleep 1; done
visible || { echo "$APP's window never came to the front, stopping"; say "Stopped. No window."; exit 1; }
say "Starting"
for loss in $LOSS; do
  for round in $(seq "$ROUNDS"); do
    echo; echo "== $APP, $loss% loss, round $round of $ROUNDS"
    set_loss "$loss" || { echo "could not set the loss, stopping"; exit 1; }
    sleep 2
    ping -q -i 0.1 -c 250 "$NAME" > "$TMP/ping.txt" 2>&1 & P=$!
    route_check & R=$!
    HZ=$HZ "$BENCH/run.sh" "$HOST" "$(app_pid)" "$TRIALS" > "$TMP/run.txt" 2>&1
    cat "$TMP/run.txt"
    if ! grep -q '^motion: [0-9]' "$TMP/run.txt"; then
      echo "that round failed, stopping"; say "Stopped"; exit 1
    fi
    wait $R $P
    grep -E 'packet loss|round-trip' "$TMP/ping.txt"
  done
done
say "Finished"
