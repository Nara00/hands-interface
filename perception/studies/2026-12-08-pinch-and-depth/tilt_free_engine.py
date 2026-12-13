"""The tilt-free hand size (ACInteraction.PalmScale) inside the engine: spread of the height it gives while the
hand is asked to stay at one height (ledger T-3).

    uv run python studies/2026-12-08-pinch-and-depth/tilt_free_engine.py

For every segment of takes demo3d-a and air-v1-a whose script keeps the hand in place, runs ``acrec-stats``
with ``--set tiltFree=0`` and ``=1`` and reads the height (``space_z`` of ``--pointer-csv``: distance from the
camera, metres) of the hand seen most in that segment, from the go cue (or the segment's start) to its end.
Prints the spread (95th minus 5th percentile, as a percentage of the median) with each size. Nobody measured
the real height. The spread is NOT a bound on the error of either size (review 06, C): a hand asked to stay in
place still moves, and its movement and the estimate's error can add or cancel. It is a spread, to compare the
two sizes on the same samples; the hand seen most in a segment is used, and segments with fewer than 120
samples of it are left out.
"""

from __future__ import annotations

import csv
import json
import statistics
import subprocess
import tempfile
from collections import defaultdict
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
TOOL = REPO / "swift" / "ACTrackingCore" / ".build" / "release" / "acrec-stats"
# segments in which the script keeps the hand where it is
IN_PLACE = ("hover_still", "hover_braced", "pinch_hold_still", "release_small", "fist_open_pinch", "fist_hold", "fist", "flip", "flip_pinch",
            "flip_browse", "wrist_roll", "rotate_palm", "half_pinch", "pinch_fast", "pinch_slow", "pinch_curled")


def heights(stream: Path, tilt_free: int) -> dict[int, list[tuple[float, float]]]:
    with tempfile.NamedTemporaryFile(suffix=".csv") as f:
        subprocess.run([str(TOOL), str(stream), "--set", f"tiltFree={tilt_free}", "--pointer-csv", f.name], check=True, capture_output=True)
        out: dict[int, list[tuple[float, float]]] = defaultdict(list)
        for row in csv.DictReader(open(f.name)):
            out[int(row["id"])].append((float(row["t"]), float(row["space_z"])))
        return out


def spread(values: list[float]) -> float:
    s = sorted(values)
    lo, hi = s[int(0.05 * (len(s) - 1))], s[int(0.95 * (len(s) - 1))]
    return 100 * (hi - lo) / statistics.median(s)


def main() -> None:
    for take in ("demo3d-a", "air-v1-a"):
        root = REPO / "data" / "captures" / take
        segs = json.loads((root / "annotations.json").read_text())["segments"]
        for name in ("track.acrec", "track-swift-ane.acrec"):
            h = [heights(root / name, 0), heights(root / name, 1)]
            print(f"{take} {name}")
            better = worse = 0
            for s in segs:
                if s["label"] not in IN_PLACE:
                    continue
                t0, t1 = s.get("t_go_s") or s["t_start_s"], s.get("t_stop_s") or s["t_end_s"]
                row = []
                for k in (0, 1):
                    per = {i: [z for t, z in v if t0 <= t <= t1] for i, v in h[k].items()}
                    most = max(per.values(), key=len, default=[])
                    row.append(spread(most) if len(most) >= 120 else None)
                if None in row:
                    continue
                better += row[1] < row[0]
                worse += row[1] > row[0]
                print(f"  {s['label']:18s} {t0:7.1f}-{t1:7.1f} s   palm size {row[0]:5.1f} %   tilt-free {row[1]:5.1f} %")
            print(f"  smaller spread with the tilt-free size in {better} segments, larger in {worse}")


if __name__ == "__main__":
    main()
