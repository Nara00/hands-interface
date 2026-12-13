#!/bin/zsh
# Surface Mode's sensor: the phone on a stand, looking at the desk, streamed to the Mac (the Mac app must be
# running with its iPhone source on: it listens on UDP 47470 and advertises _aircontrol._udp).
#
#   apps/ACProbe/surface.sh                              until stopped; one JSON line a second in this terminal
#   apps/ACProbe/surface.sh host=<mac>.local,preview_w=960,preview_q=0.6,preview=4   preview defaults (0 fps disables)
#   apps/ACProbe/surface.sh watch <run-id>               resume status without launching anything
#   apps/ACProbe/surface.sh stop                         stop it (relaunches the app idle)
#
# The app must already be installed (`probe.sh build`) and the phone unlocked. It uses ARKit: the first run
# asks for the camera (and Local Network, if it has not been allowed yet) on the phone.
set -euo pipefail
HERE=${0:A:h}
# ACPROBE_BUNDLE_ID: a second developer's Apple team cannot register the same identifier (see SETUP.md).
BUNDLE=${ACPROBE_BUNDLE_ID:-com.aircontrol.lab.acprobe}

device() {
  if [[ -n "${DEVICE:-}" ]]; then echo "$DEVICE"; return; fi
  local tmp=$(mktemp)
  xcrun devicectl list devices --json-output "$tmp" >/dev/null || { rm -f "$tmp"; return 1; }
  python3 -I -c 'import json,sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hp=d.get("hardwareProperties",{})
    if hp.get("reality")=="physical" and hp.get("platform")=="iOS": print(hp["udid"]); break' "$tmp"
  rm -f "$tmp"
}

UDID=$(device)
[[ -n "$UDID" ]] || { echo "No paired iPhone found. Check the cable or set DEVICE." >&2; exit 1; }

if [[ "${1:-}" == "stop" ]]; then
  xcrun devicectl device process launch --device "$UDID" --terminate-existing "$BUNDLE" stay surface-stop >/dev/null
  echo "surface stopped (app relaunched idle)"
  exit 0
fi

if [[ "${1:-}" == "watch" ]]; then
  RUN=${2:?usage: surface.sh watch <run-id>}
else
  SPEC="seconds=0"
  [[ -n "${1:-}" ]] && SPEC="$SPEC,$1"
  RUN="run-$(date +%Y%m%dT%H%M%S)-$$"
  echo "surface ($SPEC) $RUN — launching without a console"
  # A lost CoreDevice connection can leave the app running. Never repeat --terminate-existing
  # to recover status, even when the launch acknowledgement itself was lost.
  if ! result=$(xcrun devicectl device process launch --device "$UDID" --terminate-existing "$BUNDLE" "run:$RUN" "surface:$SPEC" 2>&1); then
    print -ru2 -- "$result"
    [[ "$result" == *"connection was invalidated"* || "$result" == *"CoreDeviceError 3"* ]] || exit 1
    echo "Launch connection lost. Checking for $RUN on the phone without relaunching." >&2
  fi
fi

echo "Ctrl-C detaches. Resume with surface.sh watch $RUN or end with surface.sh stop"
exec python3 -I "$HERE/surface_status.py" "$UDID" "$BUNDLE" "$RUN"
