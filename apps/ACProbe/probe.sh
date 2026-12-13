#!/bin/zsh
# Build, install and drive the ACProbe hardware probe on a connected iPhone.
#
#   apps/ACProbe/probe.sh build                 compile models for iOS, generate the project, build + install
#   apps/ACProbe/probe.sh run <probe> [...]     launch with probe arguments and save the JSON it prints
#   apps/ACProbe/probe.sh pull <name>           copy Documents/recordings/<name> from the phone into data/captures/
#
# Probes:  formats | coreml[:name-filter | :k=v,...] | capture:<k=v,...> | stream[:<k=v,...>]
#          (see Sources/CoreMLBench.swift, CaptureProbe.swift, StreamProbe.swift)
# Results: docs/hardware/<device-model>/raw/<probe>-<run>.jsonl  (PROBE_NAME overrides the <probe> prefix)
#
# stream: live tracking on the phone, sent to the Mac over UDP (Bonjour _aircontrol._udp, or host=..,port=..).
#   probe.sh run "stream:seconds=60"                    60 s, one JSON line per second on the console
#   probe.sh run "stream:seconds=60,torch=0.3,host=<mac>.local,preview=0"
#   seconds=0 (the default) streams until the app is killed: use stream.sh for that. Keys: StreamProbe.swift.
#   The first stream run shows a Local Network prompt on the phone that someone must "Allow".
#   (Not yet run on a phone.)
#
# The phone must be unlocked. The first `capture` run needs "Allow" tapped once for camera access.
# DEVICE can be exported to pick a specific phone; otherwise the first paired physical iPhone is used.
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

case "${1:-}" in
  build)
    # No team identifier is stored in the repository: it is read from the local Xcode account.
    TEAM=${DEVELOPMENT_TEAM:-$(defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null | grep -m1 teamID | sed -E 's/.*teamID = "?([A-Z0-9]+)"?;.*/\1/')}
    MODELS=${MODELS_DIR:-$REPO/perception/.venv/lib/python3.12/site-packages/fasthands/models}
    mkdir -p "$HERE/Models"
    for m in hand_detector hand_landmarks_detector; do
      rm -rf "$HERE/Models/$m.mlmodelc"
      xcrun coremlcompiler compile "$MODELS/$m.mlpackage" "$HERE/Models" --platform ios --deployment-target 17.0 >/dev/null
    done
    # Any extra variants produced by perception/scripts (e.g. models/coreml/*.mlpackage) ride along too.
    for p in "$REPO"/models/coreml/*.mlpackage(N); do
      rm -rf "$HERE/Models/${p:t:r}.mlmodelc"
      xcrun coremlcompiler compile "$p" "$HERE/Models" --platform ios --deployment-target 17.0 >/dev/null
    done
    (cd "$HERE" && xcodegen generate >/dev/null)
    UDID=$(device)
    xcodebuild -project "$HERE/ACProbe.xcodeproj" -scheme ACProbe -configuration Release -destination "id=$UDID" \
      -derivedDataPath "$HERE/build" DEVELOPMENT_TEAM="$TEAM" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE" -allowProvisioningUpdates build 2>&1 | grep -E "error:|BUILD" | tee "$HERE/build/last-build.txt" || true
    # A failed build or install must not leave an older binary to be mistaken for the new one.
    grep -q "BUILD SUCCEEDED" "$HERE/build/last-build.txt" || { echo "build failed; not installing"; exit 1; }
    xcrun devicectl device install app --device "$UDID" "$HERE/build/Build/Products/Release-iphoneos/ACProbe.app" 2>&1 | grep -E "bundleID|rror" | head -3
    xcrun devicectl device info apps --device "$UDID" 2>/dev/null | grep -q "$BUNDLE" || { echo "install failed"; exit 1; }
    ;;
  run)
    shift
    UDID=$(device)
    RUN="run-$(date +%Y%m%dT%H%M%S)"
    LOG=$(mktemp)
    # The console stream can drop (Wi-Fi transport) while the probe keeps running, so the console is
    # only used for progress; results are always pulled from the app's Documents/results/<run>/.
    xcrun devicectl device process launch --device "$UDID" --console --terminate-existing $BUNDLE "run:$RUN" "$@" > "$LOG" 2>&1 || true
    grep -v '^ACPROBE_JSON' "$LOG" | grep -E 'ACPROBE|rror' | tail -8 || true
    TMP=$(mktemp -d)
    for i in {1..${PROBE_WAIT_POLLS:-120}}; do
      rm -rf "$TMP/$RUN"
      xcrun devicectl device copy from --device "$UDID" --domain-type appDataContainer --domain-identifier $BUNDLE \
        --source "Documents/results/$RUN" --destination "$TMP/$RUN" >/dev/null 2>&1 || true
      [[ -f "$TMP/$RUN/DONE" ]] && break
      sleep 5
    done
    [[ -f "$TMP/$RUN/DONE" ]] || echo "WARNING: probe did not report completion; saving partial results"
    MODEL=$(cat "$TMP/$RUN"/*.json 2>/dev/null | grep -o '"device_model":"[^"]*"' | head -1 | cut -d'"' -f4 | tr ',' '-' | tr '[:upper:]' '[:lower:]')
    OUT="$REPO/docs/hardware/${MODEL:-unknown}/raw"
    mkdir -p "$OUT"
    FILE="$OUT/${PROBE_NAME:-${1%%:*}}-$RUN.jsonl"
    : > "$FILE"
    for f in "$TMP/$RUN"/*.json(N); do cat "$f" >> "$FILE"; echo >> "$FILE"; done
    echo "saved $(grep -c . "$FILE" | tr -d ' ') result(s) to $FILE"
    rm -rf "$LOG" "$TMP"
    ;;
  pull)
    UDID=$(device)
    # Optional third argument: where to put it (take.sh pulls into a staging folder and only then renames).
    DEST=${3:-$REPO/data/captures/$2}
    mkdir -p "$DEST"
    xcrun devicectl device copy from --device "$UDID" --domain-type appDataContainer --domain-identifier $BUNDLE \
      --source "Documents/recordings/$2" --destination "$DEST"
    ;;
  *)
    sed -n '2,/^set -euo/p' "$0" | sed '$d'; exit 1 ;;
esac
