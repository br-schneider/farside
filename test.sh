#!/bin/sh
set -eu
cd "$(dirname "$0")"
export PATH="$HOME/.blood/bin:$PATH"
export SPIKE_LOOPS="${SPIKE_LOOPS:-1}"
xcrun clang -O2 -DNATIVE -fobjc-arc shim.m -o native \
  -Wl,-U,_blood_ui_post_event -Wl,-U,_blood_mac_nswindow \
  -framework AppKit -framework AVFoundation -framework CoreMedia -framework CoreVideo \
  -framework VideoToolbox -framework QuartzCore -framework Metal -framework IOSurface
blood build spike.main -o ./spike
echo "=== native"
./native
sleep 2
echo "=== blood"
./spike
