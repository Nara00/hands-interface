#!/bin/zsh
# Live hand tracking on the phone, streamed to the Mac (the Mac app advertises _aircontrol._udp and
# listens on UDP 47470; without it, test the Mac side with `swift run acwire-send`).
#
#   apps/ACProbe/stream.sh                      stream until stopped; live JSON lines in this terminal
#   apps/ACProbe/stream.sh 60                   60 s, then the summary is saved like any probe result
#   apps/ACProbe/stream.sh 0 torch=0.3,host=<mac>.local,preview=0     extra stream keys (StreamProbe.swift)
#   apps/ACProbe/stream.sh stop                 stop an endless stream (relaunches the app idle)
#
# Defaults: rear Ultra Wide, 1920x1080, 240 fps binned, auto exposure, Neural Engine, two hands, 0.5 ms
# work interval, 15 previews/s. The app must already be installed (`probe.sh build`); the phone unlocked.
# First run: tap "Allow" on the Local Network prompt on the phone (and on the camera prompt if asked).
# An endless stream keeps Documents/results/<run>/stream-live.json up to date (every 10 s); when this
# script's console ends (Ctrl-C) that file is pulled into docs/hardware/<model>/raw/stream-<run>.jsonl.
# First run on a phone: 2026-12-08 (ledger L-1), explicit host, previews off.
set -euo pipefail
HERE=${0:A:h}
REPO=${HERE:h:h}
# ACPROBE_BUNDLE_ID: a second developer's Apple team cannot register the same identifier (see SETUP.md).
BUNDLE=${ACPROBE_BUNDLE_ID:-com.aircontrol.lab.acprobe}

device() {
  if [[ -n "${DEVICE:-}" ]]; then echo "$DEVICE"; return; fi
  local tmp=$(mktemp)
  xcrun devicectl list devices --json-output "$tmp" >/dev/null 2>&1
  python3 -I -c 'import json,sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hp=d.get("hardwareProperties",{})
    if hp.get("reality")=="physical" and hp.get("platform")=="iOS": print(hp["udid"]); break' "$tmp"
  rm -f "$tmp"
}

if [[ "${1:-}" == "stop" ]]; then
  xcrun devicectl device process launch --device "$(device)" --terminate-existing $BUNDLE stay >/dev/null
  echo "stream stopped (app relaunched idle)"
  exit 0
fi

DURATION=${1:-0}
EXTRA=${2:-}
SPEC="seconds=$DURATION"
[[ -n "$EXTRA" ]] && SPEC="$SPEC,$EXTRA"

if [[ "$DURATION" != "0" ]]; then
  # Bounded run: the usual probe flow (console, then results pulled when the app reports DONE).
  PROBE_NAME=${PROBE_NAME:-stream} exec "$HERE/probe.sh" run "stream:$SPEC"
fi

UDID=$(device)
RUN="run-$(date +%Y%m%dT%H%M%S)"
pull_live() {
  local tmp=$(mktemp -d)
  xcrun devicectl device copy from --device "$UDID" --domain-type appDataContainer --domain-identifier $BUNDLE \
    --source "Documents/results/$RUN/stream-live.json" --destination "$tmp/stream-live.json" >/dev/null 2>&1 || true
  if [[ -f "$tmp/stream-live.json" ]]; then
    local model=$(grep -o '"device_model":"[^"]*"' "$tmp/stream-live.json" | head -1 | cut -d'"' -f4 | tr ',' '-' | tr '[:upper:]' '[:lower:]')
    local out="$REPO/docs/hardware/${model:-unknown}/raw"
    mkdir -p "$out"
    { cat "$tmp/stream-live.json"; echo; } > "$out/stream-$RUN.jsonl"
    echo "saved the latest summary to $out/stream-$RUN.jsonl (the phone keeps streaming: stream.sh stop)"
  else
    echo "no summary on the phone yet (one is written every 10 s)"
  fi
  rm -rf "$tmp"
}
trap pull_live EXIT
echo "streaming ($SPEC); Ctrl-C detaches this console"
xcrun devicectl device process launch --device "$UDID" --console --terminate-existing $BUNDLE "run:$RUN" "stream:$SPEC" 2>&1 \
  | grep --line-buffered -E 'ACPROBE_(STREAM|NOTE)|rror' || true
