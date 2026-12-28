#!/bin/sh
# Times an open screen sharing window from the outside. Leave the mouse alone for about a minute.
# usage: [HZ=120] run.sh SSH_HOST PID [TRIALS]
set -eu
cd "$(dirname "$0")"
[ -x probe ] && [ probe -nt probe.swift ] || swiftc -O -swift-version 5 probe.swift -o probe 2>/dev/null
D=/tmp/screenshare-bench
ssh "$1" "mkdir -p $D"
scp -q stimulus.swift "$1:$D/"
ssh "$1" "cd $D && { [ -x stimulus ] && [ stimulus -nt built ] || { swiftc -O stimulus.swift -o stimulus && touch built; }; }"
ssh "$1" "$D/stimulus 70 ${HZ:-60}" & trap 'ssh "$1" "pkill -f $D/stimulus" 2>/dev/null || true' EXIT
sleep 2
ssh "$1" "pgrep -f $D/stimulus >/dev/null" || { echo "the test square did not start"; exit 1; }
./probe "$2" "${3:-40}" "${HZ:-60}"
