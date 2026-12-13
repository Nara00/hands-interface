#!/bin/zsh
# Guided capture of one scripted clip: check framing, record, pull, import.
#
#   apps/ACProbe/session.sh <clip-name> [extra capture options]
#   apps/ACProbe/session.sh g0-A-flat
#   apps/ACProbe/session.sh g0-B-tilt-240 fps=240
#   apps/ACProbe/session.sh g0-B-tilt-noexp max_exposure_ms=8.3
#
# Defaults: rear Ultra Wide, 1920x1080, 120 fps, exposure capped at 4 ms, the spoken `gate0` script
# (about two minutes), device motion logged. Later options override earlier ones.
# The phone must be unlocked with ACProbe allowed to use the camera (first run asks once).
set -euo pipefail
HERE=${0:A:h}
REPO=${HERE:h:h}
NAME=${1:?clip name, e.g. g0-A-flat}
EXTRA=${2:-}
BASE="type=ultrawide,w=1920,h=1080,fps=240,binned=1"
SCRIPT=air
[[ -n "$EXTRA" ]] && BASE="$BASE,$EXTRA"
# Nothing under data/captures/<name> is ever deleted here: a local copy may be the only one, and may hold labels.
[[ -e "$REPO/data/captures/$NAME" ]] && { echo "data/captures/$NAME already exists; pick another name"; exit 1; }

while true; do
  echo "== framing check =="
  PROBE_NAME=framing "$HERE/probe.sh" run "capture:$BASE,seconds=2,snapshot=1,name=$NAME-framing" | tail -2
  rm -rf "$REPO/data/captures/$NAME-framing"
  "$HERE/probe.sh" pull "$NAME-framing" >/dev/null 2>&1 || true
  SNAP=$(find "$REPO/data/captures/$NAME-framing" -name snapshot.jpg | head -1)
  LAST=$(ls -t "$REPO"/docs/hardware/*/raw/framing-*.jsonl | head -1)
  python3 -I -c 'import json,sys
r=json.loads(open(sys.argv[1]).readline()); p=r.get("device_pose",{})
if "error" in r: print("ERROR:", r["error"]); sys.exit(0)
print("camera:", r["camera"], r["format"]["width"], "x", r["format"]["height"], "@", r["requested_fps"], "fps, delivered", round(r["delivered_fps"],1))
print("optical axis elevation: %.0f deg above horizontal (90 = straight up), roll %.0f deg" % (p.get("optical_axis_elevation_deg",float("nan")), p.get("roll_deg",float("nan"))))
print("exposure ms:", r["exposure_ms"].get("p50"), " ISO:", r["iso"].get("p50"))' "$LAST"
  if [[ -n "$SNAP" ]]; then open "$SNAP"; else echo "no snapshot came back (is the phone unlocked and camera access allowed?)"; fi
  read -r "ans?Framing OK? [y = record / n = adjust and re-check / q = quit] "
  case "$ans" in y|Y) break ;; q|Q) exit 0 ;; esac
done

echo "== recording $NAME: follow the spoken prompts from the phone =="
PROBE_NAME="capture-$NAME" "$HERE/probe.sh" run "capture:$BASE,script=$SCRIPT,record=1,imu=1,name=$NAME" | tail -2
STAGE="$REPO/data/captures/.incoming-$NAME"
rm -rf "$STAGE"
"$HERE/probe.sh" pull "$NAME" "$STAGE" | tail -1
[[ -f "$STAGE/timestamps.json" && -f "$STAGE/video.mp4" ]] || { echo "the clip did not come back complete; it is still on the phone (apps/ACProbe/take.sh with RESUME=1 retries the pull)"; exit 1; }
mv "$STAGE" "$REPO/data/captures/$NAME"
(cd "$REPO/perception" && uv run python scripts/import_capture.py "$NAME")
echo "saved data/captures/$NAME"
