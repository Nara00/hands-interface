"""The direction of each scripted throw, as the interaction engine read it (ledger T-1).

    uv run python scripts/eval_throws.py [--save] <recording>[:<stream.acrec>] ...

Runs ``acrec-stats`` (swift/ACTrackingCore, release build) on the stream, takes every pinch that began between
the go and stop cues of a ``throw_*`` segment (script ``demo3d``) and compares the release velocity the engine
reported for it with the direction the voice asked for. The engine's velocity is in the camera's frame (x to the
image's right, y down the image, z away from the camera); as the user sits, with the app's default mapping
(image mirrored left to right), that is: right = -x, up = z, towards the user = y.

The direction asked is not ground truth for the direction thrown: nobody measured the hand. The numbers say how
well six spoken directions can be told apart, and nothing finer.
"""

from __future__ import annotations

import json
import math
import subprocess
import time
import sys
import hashlib
from collections import Counter
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
TOOL = REPO / "swift" / "ACTrackingCore" / ".build" / "release" / "acrec-stats"
# (right, up, towards the user)
ASKED = {"throw_forward": (0, 0, -1), "throw_back": (0, 0, 1), "throw_left": (-1, 0, 0), "throw_right": (1, 0, 0),
         "throw_up": (0, 1, 0), "throw_down": (0, -1, 0)}


def _git(*args: str) -> str:
    return subprocess.run(["git", "-C", str(REPO), *args], check=False, capture_output=True, text=True).stdout.strip()


def _sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(spec: str, extra: list[str] | None = None) -> dict:
    take, _, name = spec.partition(":")
    root = REPO / "data" / "captures" / take
    stream = root / (name or "track.acrec")
    if not stream.exists():
        raise SystemExit(f"{stream} does not exist (scripts/export_tracks.py writes it)")
    eng = json.loads(subprocess.run([str(TOOL), str(stream), *(extra or [])], check=True, capture_output=True).stdout)
    rows = []
    asked = 0
    for s in json.loads((root / "annotations.json").read_text())["segments"]:
        want = ASKED.get(s["label"])
        if want is None:
            continue
        asked += s.get("expected_count", 1)
        for p in eng["pinches"]:
            if not (s.get("t_go_s", s["t_start_s"]) <= p["t0"] < s.get("t_stop_s", s["t_end_s"])) or p.get("cancelled") == "fist":
                continue
            # how it ended is kept whether or not a velocity came with it
            ended = p.get("cancelled") or ("open_at_end" if p.get("open_at_end") else "opened")
            v = p.get("release_velocity_camera_m_s")
            if v is None:
                rows.append({"segment": s["label"], "t0": p["t0"], "ended": ended, "velocity": None})
                continue
            user = (-v[0], v[2], v[1])
            speed = math.sqrt(sum(c * c for c in user))
            row = {"segment": s["label"], "t0": round(p["t0"], 3), "held_s": round(p["t1"] - p["t0"], 3), "ended": ended,
                   "lost_while_pinching": ended != "opened",
                   "velocity_right_up_towards_m_s": [round(c, 3) for c in user], "speed_m_s": round(speed, 3),
                   "height_at_release_m": round(p["space_at_release_m"][2], 3)}
            # a velocity of no length has no direction: it is reported apart, not as 90 degrees off
            if speed > 0:
                cos = sum(a * b for a, b in zip(user, want)) / speed
                row["angle_from_asked_deg"] = round(math.degrees(math.acos(max(-1.0, min(1.0, cos)))), 1)
            rows.append(row)
    return {"take": take, "stream": stream.name, "config": eng["config"], "acrec_stats_args": extra or [], "throws_asked": asked, "throws": rows}


def main() -> None:
    argv = sys.argv[1:]
    keep = "--save" in argv
    argv = [a for a in argv if a != "--save"]
    extra = argv[argv.index("--") + 1:] if "--" in argv else []      # passed on to acrec-stats, e.g. -- --set releaseLead=0.02
    specs = argv[: argv.index("--")] if "--" in argv else argv
    if not TOOL.exists():
        raise SystemExit("build first: (cd swift/ACTrackingCore && swift build -c release)")
    for spec in specs:
        r = run(spec, extra)
        print(f'\n{spec}: {len(r["throws"])} throws')
        angles = []
        for t in r["throws"]:
            if t["velocity"] is None if "velocity" in t else False:
                print(f'  {t["segment"]:14s} no velocity (too little seen before the release)')
                continue
            v = t["velocity_right_up_towards_m_s"]
            if "angle_from_asked_deg" not in t:
                print(f'  {t["segment"]:14s} a velocity of zero: no direction')
                continue
            angles.append(t["angle_from_asked_deg"])
            print(f'  {t["segment"]:14s} right {v[0]:+.2f}  up {v[1]:+.2f}  towards {v[2]:+.2f}  speed {t["speed_m_s"]:.2f} m/s  '
                  f'{t["angle_from_asked_deg"]:5.1f} deg from asked  height {t["height_at_release_m"]:.2f} m'
                  + ("  (hand lost while pinching)" if t["lost_while_pinching"] else ""))
        if angles:
            r["mean_angle_deg"] = round(sum(angles) / len(angles), 1)
            r["worst_angle_deg"] = max(angles)
            r["on_the_asked_side"] = sum(1 for a in angles if a < 90)
            print(f'  mean {r["mean_angle_deg"]} deg, worst {r["worst_angle_deg"]} deg, on the asked side of the axis {r["on_the_asked_side"]} of {len(angles)}')
        # the same over the throws that ended by the fingers opening: a hand lost while pinching gives the
        # velocity it had when last seen, which is not a release
        seen = [t for t in r["throws"] if t.get("angle_from_asked_deg") is not None and not t.get("lost_while_pinching")]
        r["counts"] = {"asked": r["throws_asked"], "pinches_between_cues": len(r["throws"]), "with_a_direction": len(angles),
                       "ended_by_opening": sum(1 for t in r["throws"] if t.get("ended") == "opened"),
                       "ended_by_opening_with_a_direction": len(seen),
                       "ended": dict(sorted(Counter(t.get("ended") for t in r["throws"]).items()))}
        if seen:
            a = [t["angle_from_asked_deg"] for t in seen]
            r["mean_angle_opened_deg"] = round(sum(a) / len(a), 1)
            r["worst_angle_opened_deg"] = max(a)
            print(f'  asked {r["throws_asked"]}, pinches between the cues {len(r["throws"])}, with a velocity {len(angles)}, ended by the fingers opening '
                  f'{r["counts"]["ended_by_opening"]}, of which with a direction {len(seen)}: mean {r["mean_angle_opened_deg"]} deg, '
                  f'worst {r["worst_angle_opened_deg"]} deg')
        if keep:
            # what this was made with (a result without it cannot be told from one made by other code)
            r["provenance"] = {"commit": _git("rev-parse", "HEAD"),
                               "uncommitted_changes": bool(_git("status", "--porcelain", "--untracked-files=no")),
                               "uncommitted_changes_in_engine_or_scorer": bool(_git("status", "--porcelain", "--untracked-files=no", "--",
                                                                                      "swift/ACTrackingCore", "perception/scripts")),
                               "acrec_stats_sha256": _sha(TOOL), "script_sha256": _sha(Path(__file__)),
                               # what it was made from (review 07): the stream and the spoken segments
                               "stream_sha256": _sha(REPO / "data" / "captures" / r["take"] / r["stream"]),
                               "annotations_sha256": _sha(REPO / "data" / "captures" / r["take"] / "annotations.json"),
                               "written_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
            out = REPO / "bench" / "results" / "G0-target-geometry" / r["take"] / "interaction" / f'throws-{Path(r["stream"]).stem}.json'
            out.parent.mkdir(parents=True, exist_ok=True)
            # never over an existing file: the first result of a take survives whatever is changed afterwards
            n = 0
            while True:
                target = out if n == 0 else out.with_name(f"{out.stem}.rerun-{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}{'' if n == 1 else f'-{n}'}.json")
                try:
                    with target.open("x") as f:
                        f.write(json.dumps(r, indent=1))
                    break
                except FileExistsError:
                    n += 1
            print(f"  saved {target.relative_to(REPO)}")


if __name__ == "__main__":
    main()
