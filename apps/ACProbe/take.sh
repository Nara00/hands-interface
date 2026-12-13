#!/bin/zsh
# One scripted take, with nothing to answer on the Mac: the phone speaks the prompts and records,
# then the clip is pulled, imported, tracked with the baseline, evaluated per segment and shown.
#
#   apps/ACProbe/take.sh <clip-name> [extra capture options]
#   apps/ACProbe/take.sh air-flash torch=0.3
#   SCRIPT=gate0 apps/ACProbe/take.sh g0-C-oblique        # the desk script, for oblique placements
#   SCRIPT=air2 apps/ACProbe/take.sh air-v1-a torch=0.3   # go / stop cues, two extra gestures (about 4 minutes)
#   SCRIPT=desk apps/ACProbe/take.sh desk-noclick torch=0.3   # ordinary desk activity, no click intended
#
# Defaults: rear Ultra Wide, 1920x1080, 240 fps binned, the spoken `air` script (about 2.5 minutes),
# device motion logged. The phone must be unlocked. Remaining trackers (reference runtimes) are run
# afterwards with:  cd perception && uv run python scripts/run_benchmark.py configs/G0-target-geometry.yaml --only-recording <clip-name>
set -euo pipefail
HERE=${0:A:h}
REPO=${HERE:h:h}
NAME=${1:?clip name, e.g. air-flash}
EXTRA=${2:-}
SPEC="type=ultrawide,w=1920,h=1080,fps=240,binned=1,script=${SCRIPT:-air},record=1,imu=1,name=$NAME"
[[ -n "$EXTRA" ]] && SPEC="$SPEC,$EXTRA"
# RESUME=1 skips the recording and picks up a take that is already on the phone (e.g. after a failed pull).
if [[ -z "${RESUME:-}" ]]; then
  [[ -e "$REPO/data/captures/$NAME" ]] && { echo "data/captures/$NAME already exists; pick another name (or RESUME=1)"; exit 1; }
  echo "== recording $NAME: follow the voice =="
  PROBE_NAME="capture-$NAME" PROBE_WAIT_POLLS=${PROBE_WAIT_POLLS:-120} "$HERE/probe.sh" run "capture:$SPEC" | tail -3
fi
# A take is about 1 GB; over Wi-Fi the transfer can break, and devicectl cannot resume, so retry whole.
# Each attempt lands in a staging folder that is checked and only then renamed into place: nothing
# under data/captures/<name> is ever deleted by this script (a local copy may be the only one left,
# and may hold labels). `.pulled` marks a copy that passed the check.
DEST="$REPO/data/captures/$NAME"
complete() {   # the files exist, the frame log parses and the movie is not a stub
  [[ -f "$1/timestamps.json" && -f "$1/video.mp4" ]] || return 1
  python3 -I -c 'import json,os,sys
d=sys.argv[1]; json.load(open(os.path.join(d,"timestamps.json"))); sys.exit(0 if os.path.getsize(os.path.join(d,"video.mp4"))>1000000 else 1)' "$1" 2>/dev/null
}
if [[ -e "$DEST" && ! -f "$DEST/.pulled" ]]; then
  if complete "$DEST"; then echo "== found a complete local copy of $NAME without its marker: keeping it =="; touch "$DEST/.pulled"
  else echo "data/captures/$NAME exists but is incomplete; it is left untouched. Move it aside and run again with RESUME=1"; exit 1; fi
fi
if [[ ! -f "$DEST/.pulled" ]]; then
  STAGE="$REPO/data/captures/.incoming-$NAME"
  for try in 1 2 3 4; do
    echo "== pulling $NAME (attempt $try) =="
    rm -rf "$STAGE"
    if "$HERE/probe.sh" pull "$NAME" "$STAGE" 2>&1 | tail -1 && complete "$STAGE"; then
      mv "$STAGE" "$DEST" && touch "$DEST/.pulled"; break
    fi
  done
  rm -rf "$STAGE"
fi
[[ -f "$DEST/.pulled" ]] || { echo "the clip did not come back complete (phone locked, link dropped, or the capture failed)"; exit 1; }
cd "$REPO/perception"
uv run python scripts/import_capture.py "$NAME"
uv run python scripts/run_benchmark.py configs/G0-target-geometry.yaml --only-recording "$NAME" --only-tracker mp-coreml-ane
uv run python scripts/eval_segments.py G0-target-geometry "$NAME" > /dev/null
# The interaction engine (the product's click rules) on this take, from two tracker streams: the Swift
# tracker the phone runs, and the Python reference. The first result of each is written once and never
# overwritten (bench/results/G0-target-geometry/<name>/interaction/), before anybody looks at the footage.
(cd "$REPO/swift/ACTrackingCore" && swift build -c release 2>&1 | tail -1)
uv run python scripts/run_benchmark.py configs/G0-target-geometry.yaml --only-recording "$NAME" --only-tracker swift-ane
uv run python scripts/export_tracks.py "$NAME"
uv run python scripts/export_tracks.py "$NAME" --tracker swift-ane --out track-swift-ane.acrec
# the text report is kept like the results: the first one is never overwritten, a later one goes beside it
REPORT="$REPO/bench/results/G0-target-geometry/$NAME/INTERACTION.txt"
# (created here, and only if it does not exist: two runs cannot both find it missing and both write it)
# (the name it goes beside under is reserved the same way: none of them is ever written by two runs)
BASE="${REPORT%.txt}"
N=0
until ( set -o noclobber; : > "$REPORT" ) 2>/dev/null; do
    N=$((N + 1))
    REPORT="$BASE.rerun-$(date -u +%Y%m%dT%H%M%SZ)-$$-$N.txt"
    if [ "$N" -gt 50 ]; then echo "cannot create a report file beside $BASE.txt" >&2; exit 1; fi
done
uv run python scripts/eval_interaction.py --save "${NAME}:track-swift-ane.acrec" "${NAME}:track.acrec" | tee "$REPORT"
uv run python scripts/luma_flicker.py "$NAME" > /dev/null
uv run python scripts/render_overlay.py G0-target-geometry "$NAME" --trackers mp-coreml-ane --every 4   # real-time playback
open "$REPO/bench/results/G0-target-geometry/$NAME/overlay.mp4"
echo "done: bench/results/G0-target-geometry/$NAME/SEGMENTS.md"
