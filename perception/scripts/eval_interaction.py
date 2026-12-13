"""What the interaction engine (the Swift code the Mac app runs) does with a recorded take.

    uv run python scripts/eval_interaction.py [--save] <recording> [<recording> ...] [-- extra acrec-stats arguments]

Runs ``acrec-stats`` (swift/ACTrackingCore) on ``<recording>/track.acrec`` (see ``export_tracks.py``)
and counts the engine's pinch events per spoken segment against what the script asked for. A pinch
belongs to the segment in which it starts, counted from the start of the spoken prompt. This is "vs
script", not accuracy: nobody has marked when the fingers really touched, so inside one segment a
missed pinch and a false one cancel out (the count between the spoken cues narrows that, it does not
remove it), and "excess" and "missing" in the totals are sums of per-segment differences.

    uv run python scripts/eval_interaction.py --rescore [--save] <saved result.json> ...

scores a saved result again with the current table of what each segment asks for (the engine output
is the saved one). A result saved before a script's labels were in the table was compared with zero
for those segments; the rescored file goes beside it.

Beside that count (the scoring rule, unchanged) each row also carries the count per hand identity and,
for segments recorded with a spoken go / stop cue, the count between the cues. ``--save`` writes the
engine's full output, the rows and what produced them (commit, input and tool hashes) to
``bench/results/G0-target-geometry/<recording>/interaction/<stream>.json``. An existing file is never
overwritten: a later run goes beside it with a time stamp, so the first result of a take survives
whatever is changed afterwards.
"""

from __future__ import annotations

import hashlib
import json
import subprocess
import sys
import time
from collections import Counter
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
TOOL = REPO / "swift" / "ACTrackingCore" / ".build" / "release" / "acrec-stats"
ASKED = {"pinch_slow": 1, "pinch_fast": 1, "pinch_drag": 1, "two_pinch": 2, "pinch_curled": 1,     # x expected_count
         # script demo3d
         "pinch_hold_still": 1, "pinch_drag_slow": 1, "release_small": 1, "fist_open_pinch": 1, "flip_pinch": 1, "pinch_lift": 1,
         "throw_forward": 1, "throw_left": 1, "throw_right": 1, "throw_up": 1, "throw_down": 1, "throw_back": 1}
# Segments that ask for no click, by name (half_pinch: the fingers approach without touching). A label in
# neither table is not scored: before scoring version 3 it was silently compared with zero, which is how the
# first table of take demo3d-a came to be wrong (ledger R-4).
NO_CLICK = {"hover_still", "hover_braced", "slow_move", "fast_move", "height", "height_steps", "reach_steps", "fist", "fist_hold",
            "half_pinch", "rotate_palm", "flip", "flip_browse", "wrist_roll", "exit_reenter", "two_hands", "cross"}


# 2: quick re-pinches are found per hand over the whole take; rows say which table asked
# 3: a label in neither table is flagged and not scored; a quick re-pinch needs a pinch of the same hand that
#    ended before it began; each row says how its pinches ended (opened, hand lost, still closed at the end)
# 4: the pinch before a quick re-pinch must have ended by the fingers opening (a hand lost and another one
#    given its number 100 ms later is not a re-pinch: review 06, finding 27); "unseen" is its own way to end
SCORING_VERSION = 4


def score(eng: dict, segs: list[dict]) -> list[dict]:
    """One row per spoken segment, from the engine's output and the take's annotations."""
    # a pinch the engine itself took back as a fist closing is not a pinch; it is counted apart
    real = sorted((p for p in eng["pinches"] if p.get("cancelled") != "fist"), key=lambda p: p["t0"])
    # a hand that pinches again within 150 ms of letting go: looked for per identity over the whole take, so one
    # that straddles two segments (or follows a pinch of the other hand) is not missed
    last: dict[int, dict] = {}
    quick: list[float] = []
    for p in real:
        a = last.get(p["id"])
        # (identities are reused: an earlier pinch of this number that ends after this one begins was another
        # hand's, and so may be one that did not end by the fingers opening)
        if a is not None and not a.get("cancelled") and not a.get("open_at_end") and 0 <= p["t0"] - a["t1"] < 0.15:
            quick.append(p["t0"])
        last[p["id"]] = p
    rows = []
    for s in segs:
        if s["label"] in ("countdown", "end"):
            continue
        inside = lambda p: s["t_start_s"] <= p["t0"] < s["t_end_s"]      # noqa: E731
        fists = sum(1 for p in eng["pinches"] if inside(p) and p.get("cancelled") == "fist")
        ev = [p for p in real if inside(p)]
        again = sum(1 for t in quick if s["t_start_s"] <= t < s["t_end_s"])
        late = [1000 * (p["t1_seen"] - p["t1"]) for p in ev if "t1_seen" in p and not p.get("cancelled")]
        known = s["label"] in ASKED or s["label"] in NO_CLICK or s["label"] == "natural"
        asked = ASKED[s["label"]] * s["expected_count"] if s["label"] in ASKED else (0 if s["label"] in NO_CLICK else None)
        ends = Counter(p["cancelled"] if p.get("cancelled") else ("open_at_end" if p.get("open_at_end") else "opened") for p in ev)
        cued = None
        if "t_go_s" in s and "t_stop_s" in s:
            cued = sum(1 for p in ev if s["t_go_s"] <= p["t0"] < s["t_stop_s"])
        rows.append({"segment": s["label"], "pinches": len(ev), "asked": asked, "cancelled_as_fist": fists,
                     "repinched_within_150ms": again, "release_seen_late_ms_max": round(max(late, default=0.0), 1),
                     "per_identity": dict(sorted(Counter(str(p["id"]) for p in ev).items())), "between_cues": cued,
                     "ended": dict(sorted(ends.items())), "unknown_label": not known,
                     "prompt_finished": s.get("prompt_finished"),
                     "shortest_ms": round(min((1000 * (p["t1"] - p["t0"]) for p in ev), default=0.0), 1),
                     "longest_ms": round(max((1000 * (p["t1"] - p["t0"]) for p in ev), default=0.0), 1)})
    return rows


def summarise(take: str, stream: str, eng: dict, rows: list[dict]) -> dict:
    return {"take": take, "stream": stream, "engine": eng,
            "config": eng["config"], "segments": rows, "identities": len(eng["identities"]),
            "identities_over_1s": sum(1 for i in eng["identities"] if i["t1"] - i["t0"] >= 1.0),
            "handedness_turns": sum(i["handedness_turns"] for i in eng["identities"]),
            "two_hand_episodes": eng["two_hand"]["episodes"],
            "cursor_path_filtered_over_raw": round(eng["cursor_path_filtered_over_raw"], 3)}


def run(take: str, extra: list[str]) -> dict:
    # "<take>:<file>" picks another exported stream of the same take (e.g. the Swift tracker's)
    take, _, name = take.partition(":")
    root = REPO / "data" / "captures" / take
    stream = root / (name or "track.acrec")
    if not stream.exists():
        raise SystemExit(f"{stream} does not exist (scripts/export_tracks.py writes it)")
    out = subprocess.run([str(TOOL), str(stream), *extra], check=True, capture_output=True).stdout
    eng = json.loads(out)
    segs = json.loads((root / "annotations.json").read_text())["segments"]
    r = summarise(take, stream.name, eng, score(eng, segs))
    r["stream_path"] = stream
    return r


def rescore(saved: Path) -> dict:
    """A saved result scored again with today's table of what each segment asks for. The engine output is the
    saved one, untouched: this changes what it is compared with, not what the engine did."""
    doc = json.loads(saved.read_text())
    segs = json.loads((REPO / "data" / "captures" / doc["take"] / "annotations.json").read_text())["segments"]
    r = summarise(doc["take"], doc["stream"], doc["engine_output"], score(doc["engine_output"], segs))
    r["rescored_from"] = saved
    r["original_provenance"] = doc.get("provenance")
    return r


def _sha(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def _git(*args: str) -> str:
    return subprocess.run(["git", "-C", str(REPO), *args], check=False, capture_output=True, text=True).stdout.strip()


def save(r: dict, extra: list[str]) -> Path:
    folder = REPO / "bench" / "results" / "G0-target-geometry" / r["take"] / "interaction"
    folder.mkdir(parents=True, exist_ok=True)
    stem = Path(r["stream"]).stem
    rule = r["config"].get("rule", "v1")
    scoring = {"rule": "a pinch belongs to the segment in which it starts, from the start of the spoken prompt",
               "version": SCORING_VERSION, "asked_per_expected_count": ASKED,
               "script_sha256": _sha(Path(__file__)),
               "annotations_sha256": _sha(REPO / "data" / "captures" / r["take"] / "annotations.json")}
    if "rescored_from" in r:
        # the engine's saved output, scored again: beside the original, which stays as it was written
        path = r["rescored_from"].with_name(f'{r["rescored_from"].stem}.rescored-v{SCORING_VERSION}.json')
        provenance = {"rescored_from": r["rescored_from"].name, "original": r["original_provenance"],
                      "written_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    else:
        path = folder / (f"{stem}.json" if rule == "v1" and not extra else f"{stem}.rule-{rule}.json")
        # what a result depends on is the engine, its exporter and this script: uncommitted changes there are
        # said apart from uncommitted changes anywhere else in the repository (the lab app, documents)
        provenance = {"commit": _git("rev-parse", "HEAD"), "uncommitted_changes": bool(_git("status", "--porcelain", "--untracked-files=no")),
                      "uncommitted_changes_in_engine_or_scorer": bool(_git("status", "--porcelain", "--untracked-files=no", "--",
                                                                             "swift/ACTrackingCore", "perception/scripts")),
                      "stream_sha256": _sha(r["stream_path"]), "acrec_stats_sha256": _sha(TOOL), "acrec_stats_args": extra,
                      "written_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    doc = {"take": r["take"], "stream": r["stream"], "scoring": scoring, "provenance": provenance,
           "config": r["config"], "segments": r["segments"], "engine_output": r["engine"]}
    # never over an existing file: a later run goes beside it, and two runs in the same second cannot collide
    n = 0
    while True:
        target = path if n == 0 else path.with_name(f"{path.stem}.rerun-{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}{'' if n == 1 else f'-{n}'}.json")
        try:
            with target.open("x") as f:
                f.write(json.dumps(doc, indent=1))
            return target
        except FileExistsError:
            n += 1


def main() -> None:
    argv = sys.argv[1:]
    keep = "--save" in argv
    argv = [a for a in argv if a != "--save"]
    extra = argv[argv.index("--") + 1:] if "--" in argv else []
    takes = argv[: argv.index("--")] if "--" in argv else argv
    again = "--rescore" in argv
    takes = [a for a in takes if a != "--rescore"]
    if not again and not TOOL.exists():
        raise SystemExit("build first: (cd swift/ACTrackingCore && swift build -c release)")
    for take in takes:
        r = rescore(Path(take).resolve()) if again else run(take, extra)
        if again:
            take = f'{r["take"]}:{r["stream"]} (saved result {Path(take).name}, scored again)'
        print(f'\n{take}: identities {r["identities"]} ({r["identities_over_1s"]} lasting 1 s or more), left/right turns '
              f'{r["handedness_turns"]}, two-hand episodes {r["two_hand_episodes"]}, filtered/raw cursor path '
              f'{r["cursor_path_filtered_over_raw"]}  {r["config"]}')
        for row in r["segments"]:
            asked = "?" if row["asked"] is None else row["asked"]
            flag = "" if row["asked"] is None or row["pinches"] == row["asked"] else "   <--"
            if row.get("unknown_label"):
                flag = "   NOT SCORED: label in neither table of this script"
            hands = "  per hand " + "+".join(str(v) for v in row["per_identity"].values()) if len(row["per_identity"]) > 1 else ""
            cues = "" if row["between_cues"] is None else f'  between cues {row["between_cues"]}'
            other = {k: v for k, v in row.get("ended", {}).items() if k != "opened"}
            more = (f'  fists taken back {row["cancelled_as_fist"]}' if row["cancelled_as_fist"] else "") + \
                   ("".join(f'  {k.replace("_", " ")} {v}' for k, v in other.items())) + \
                   (f'  re-pinched within 150 ms {row["repinched_within_150ms"]}' if row["repinched_within_150ms"] else "") + \
                   (f'  release seen {row["release_seen_late_ms_max"]:.0f} ms late' if row["release_seen_late_ms_max"] > 60 else "")
            print(f'  {row["segment"]:16s} {row["pinches"]:3d} / {asked!s:>2}   shortest {row["shortest_ms"]:6.1f} ms  longest {row["longest_ms"]:7.1f} ms{hands}{cues}{more}{flag}')
        rows = [x for x in r["segments"] if x["asked"] is not None]
        print(f'  total: segments that differ {sum(1 for x in rows if x["pinches"] != x["asked"])} of {len(rows)}, '
              f'excess {sum(max(x["pinches"] - x["asked"], 0) for x in rows)}, missing {sum(max(x["asked"] - x["pinches"], 0) for x in rows)}, '
              f're-pinched within 150 ms {sum(x["repinched_within_150ms"] for x in r["segments"])}, '
              f'fists taken back {sum(x["cancelled_as_fist"] for x in r["segments"])}'
              + (f', NOT SCORED {sum(1 for x in r["segments"] if x.get("unknown_label"))}' if any(x.get("unknown_label") for x in r["segments"]) else ""))
        if keep:
            print(f"  saved {save(r, extra).relative_to(REPO)}")


if __name__ == "__main__":
    main()
