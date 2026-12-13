"""Render ACProbe `coreml` results (or scripts/paced_coreml.py output) as a Markdown table.

    python scripts/summarize_probe.py docs/hardware/iphone18-2/raw/coreml-E0004-run1.jsonl [--hz 120]
    python scripts/summarize_probe.py bench/results/E0005-paced-mac/paced.json
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path


def load(path: Path) -> list[dict]:
    text = path.read_text()
    if path.suffix == ".jsonl":
        return [json.loads(line) for line in text.splitlines() if line.strip()]
    return json.loads(text)["results"]


def f3(s: dict) -> str:
    return f"{s['p50']:.2f} / {s['p95']:.2f} / {s['p99']:.2f}" if s.get("n") else "-"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("path", type=Path)
    ap.add_argument("--hz", type=float, nargs="*", default=None, help="only these cadences")
    args = ap.parse_args()
    rows = load(args.path)
    print("| Model | Units | Thread | Saturated | Cadence | Gap | 1 call per tick | 2 calls per tick | Late ticks (1 / 2) | Thermal after |")
    print("|---|---|---|---|---|---|---|---|---|---|")
    for r in rows:
        if "error" in r:
            print(f"| {r.get('model')} | {r.get('units')} | | ERROR: {r['error'][:80]} | | | | | | |")
            continue
        name = r.get("label") or r["model"].replace(".mlmodelc", "").replace(".mlpackage", "")
        if r.get("hint", "default") != "default":
            name += f" [hint {r['hint']}{'' if r.get('hint_applied', True) else ' NOT APPLIED'}]"
        thread = r.get("qos", "ui*" if "thread" not in r else "") + (f" +{r['load_threads']} load" if r.get("load_threads") else "")
        if isinstance(r.get("thread"), dict) and r["thread"].get("requested") == "rt":
            thread += " (set)" if r["thread"].get("rt_policy_set") else " (FAILED)"
        cells: dict[tuple, dict] = {}
        for p in r["paced"]:
            gap = p.get("wait", "sleep") + (f" + {p['prework_ms']:g} ms pre-work" if p.get("prework_ms") else "") \
                + (f" + work interval {p['work_interval_ms']:g} ms" if p.get("work_interval_ms") else "")
            cells.setdefault((gap, p["hz"]), {})[p["calls_per_tick"]] = p
        first = True
        for (wait, hz), by in sorted(cells.items()):
            if args.hz and hz not in args.hz:
                continue
            one, two = by.get(1), by.get(2)
            lead = (f"| {name} | {r['units']} | {thread} | {f3(r['saturated_ms'])} " if first else "| | | | ")
            print(f"{lead}| {hz:.0f} Hz | {wait} | {f3(one['tick_ms']) if one else '-'} | {f3(two['tick_ms']) if two else '-'} | "
                  f"{one['late_ticks'] if one else '-'} / {two['late_ticks'] if two else '-'} | "
                  f"{r.get('thermal_after', '') if first else ''} |")
            first = False
    print("\nAll times in ms, P50 / P95 / P99. *Saturated* = predictions back to back. *N calls per tick* = wall time for "
          "N consecutive predictions issued at the start of each tick of the cadence, with the rest of the period spent "
          "as in *Gap*.")


if __name__ == "__main__":
    main()
