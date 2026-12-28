#!/bin/sh
# Drops a share of the packets arriving from one Mac, to test any screen sharing app on a bad network.
# Touches nothing else, and undoes itself after MINUTES, or on Ctrl-C or closing the terminal.
# usage: sudo ./badnet.sh HOST [PERCENT] [MINUTES]
set -eu
[ "$(id -u)" = 0 ] || { echo "run it with sudo"; exit 1; }
PCT=${2:-5}; MIN=${3:-10}
case "$PCT$MIN" in *[!0-9]*) echo "PERCENT and MINUTES are whole numbers"; exit 1;; esac
[ "$PCT" -ge 1 ] && [ "$PCT" -le 30 ] && [ "$MIN" -ge 1 ] && [ "$MIN" -le 30 ] || { echo "PERCENT 1 to 30, MINUTES 1 to 30"; exit 1; }
IP=$(/sbin/ping -c 1 -t 2 "$1" 2>/dev/null | /usr/bin/sed -n '1s/.*(\([0-9.]*\)).*/\1/p')
[ -n "$IP" ] || { echo "can't find $1"; exit 1; }
IF=$(/sbin/route -n get "$IP" | /usr/bin/awk '/interface:/{print $2}')
A=com.apple/screenshare-badnet; PIPE=4242; TOKEN=""
undo() {
  trap - EXIT INT TERM HUP
  /sbin/pfctl -q -a "$A" -F all 2>/dev/null || true
  /usr/sbin/dnctl -q pipe delete $PIPE 2>/dev/null || true
  [ -z "$TOKEN" ] || /sbin/pfctl -q -X "$TOKEN" 2>/dev/null || true
  echo "undone: the connection is back to normal"
}
trap undo EXIT; trap 'exit 1' INT TERM HUP
/usr/sbin/dnctl -q pipe $PIPE config plr "$(/usr/bin/awk "BEGIN{print $PCT/100}")"
echo "dummynet in quick on $IF from $IP to any pipe $PIPE" | /sbin/pfctl -q -a "$A" -f - 2>/dev/null
TOKEN=$(/sbin/pfctl -E 2>&1 | /usr/bin/awk '/Token/{print $3}')
echo "dropping $PCT% of what arrives from $1 for $MIN minutes. Ctrl-C to stop early."
sleep $((MIN * 60)) & wait $!
