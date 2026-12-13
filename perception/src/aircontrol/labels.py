"""Human ground-truth labels for a recording: schema, load/save, deterministic frame sampling.

A person labels a few hundred sampled frames (see ``scripts/label_tool.py``). Per frame:

* ``hands_visible``  — 0, 1, 2 or null (not yet labelled)
* ``pinch``          — "touching" | "apart" | "unclear" | null: are thumb tip and index tip in contact?
* ``thumb_tip_px`` / ``index_tip_px`` — ``[x, y]`` or null, continuous pixel coordinates in the
  full-resolution frame *as the trackers see it* (after the recording's ``rotate_cw_deg``), origin at
  the top-left corner of the top-left pixel (so the centre of pixel (0, 0) is (0.5, 0.5)).
* ``skipped``        — the labeller chose not to label this frame.

When two hands are visible, pinch and fingertips refer to the hand performing the scripted gesture
(the right hand unless the prompt says otherwise). When ``hands_visible == 0``, pinch and tips are null.

Sampling is stratified by annotation segment, restricted to each segment's usable window
(``t_action_s..t_end_s`` when present, else ``t_start_s + reaction_s..t_end_s``), skipping the
``countdown`` and ``end`` segments. Each segment draws from its own seeded permutation of candidate
frames, so asking for more samples later extends the earlier sample instead of replacing it.
The labels file is ``<recording>/labels.json``; it is written atomically and existing labels are never
overwritten by re-sampling.
"""

from __future__ import annotations

import json
import os
import tempfile
import zlib
from collections.abc import Iterable
from dataclasses import asdict, dataclass
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import numpy as np

SCHEMA_VERSION = 1
LABELS_FILENAME = "labels.json"
SKIP_SEGMENTS = ("countdown", "end")
PINCH_STATES = ("touching", "apart", "unclear")
HAND_COUNTS = (0, 1, 2)
LABEL_FIELDS = ("hands_visible", "pinch", "thumb_tip_px", "index_tip_px", "skipped")


@dataclass(frozen=True, slots=True)
class SamplingParams:
    per_segment: int = 8
    pinch_per_segment: int = 24
    uniform_n: int = 64          # used only when the recording has no segments
    seed: int = 0
    reaction_s: float = 2.0      # skipped at the start of a segment that has no t_action_s

    def to_dict(self) -> dict:
        return {"method": "stratified_by_segment", **asdict(self), "skip_segments": list(SKIP_SEGMENTS)}


def is_pinch_segment(label: str) -> bool:
    return label.startswith("pinch") or label == "two_pinch"


def usable_window(seg: dict, reaction_s: float = 2.0) -> tuple[float, float] | None:
    """(lo, hi) in recording seconds, or None when the segment has no usable time."""
    hi = float(seg["t_end_s"])
    if seg.get("t_action_s") is not None:
        lo = float(seg["t_action_s"])
    else:
        lo = float(seg["t_start_s"]) + reaction_s
    return (lo, hi) if hi > lo else None


def _rng(seed: int, *parts: int | str) -> np.random.Generator:
    key = [int(seed) & 0xFFFFFFFF]
    for p in parts:
        key.append(zlib.crc32(p.encode()) if isinstance(p, str) else int(p) & 0xFFFFFFFF)
    return np.random.default_rng(key)


def sample_frames(timestamps_s: np.ndarray, annotations: dict | None,
                  params: SamplingParams = SamplingParams()) -> list[dict]:
    """Deterministic sample: list of ``{"frame", "t_capture_s", "segment", "segment_index"}``
    sorted by frame index. ``timestamps_s`` are per-frame recording times (same clock as the
    annotation segments, i.e. ``Recording.timestamps_s``)."""
    ts = np.asarray(timestamps_s, dtype=np.float64)
    segments = list((annotations or {}).get("segments") or [])
    picked: dict[int, tuple[str | None, int | None]] = {}
    if not segments:
        n = min(params.uniform_n, len(ts))
        for f in _rng(params.seed, "uniform").permutation(len(ts))[:n]:
            picked[int(f)] = (None, None)
    for si, seg in enumerate(segments):
        label = str(seg.get("label", ""))
        if label in SKIP_SEGMENTS:
            continue
        win = usable_window(seg, params.reaction_s)
        if win is None:
            continue
        cand = np.flatnonzero((ts >= win[0]) & (ts <= win[1]))
        n = params.pinch_per_segment if is_pinch_segment(label) else params.per_segment
        # Prefix-stable: a larger n keeps every frame a smaller n picked.
        for f in cand[_rng(params.seed, si, label).permutation(len(cand))][:n]:
            picked.setdefault(int(f), (label, si))
    return [{"frame": f, "t_capture_s": float(ts[f]), "segment": picked[f][0], "segment_index": picked[f][1]}
            for f in sorted(picked)]


def _now() -> str:
    return datetime.now(UTC).isoformat(timespec="seconds")


def new_entry(sample: dict) -> dict:
    return {"frame": int(sample["frame"]), "t_capture_s": float(sample["t_capture_s"]),
            "segment": sample.get("segment"), "segment_index": sample.get("segment_index"),
            "hands_visible": None, "pinch": None, "thumb_tip_px": None, "index_tip_px": None,
            "skipped": False, "labelled_at": None}


def empty_labels(recording: str, image_size: tuple[int, int], rotate_cw_deg: int,
                 params: SamplingParams) -> dict:
    return {
        "schema_version": SCHEMA_VERSION,
        "labeller": "human",
        "recording": recording,
        "image_size": [int(image_size[0]), int(image_size[1])],  # (width, height) after rotation
        "rotate_cw_deg": int(rotate_cw_deg),
        "coords": "full-resolution pixels after rotation; origin at top-left corner of top-left pixel",
        "sampling": params.to_dict(),
        "sampling_history": [],
        "created_at": _now(),
        "frames": [],
    }


def labels_path(root: str | Path) -> Path:
    return Path(root) / LABELS_FILENAME


def load_labels(path: str | Path) -> dict | None:
    path = Path(path)
    if not path.exists():
        return None
    doc = json.loads(path.read_text())
    if doc.get("schema_version") != SCHEMA_VERSION:
        raise ValueError(f"{path}: unsupported schema_version {doc.get('schema_version')!r}")
    return doc


def save_labels(path: str | Path, doc: dict) -> None:
    """Atomic: write a temp file in the same directory, fsync, then rename over the target."""
    path = Path(path)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w") as fh:
            json.dump(doc, fh, indent=1, ensure_ascii=False)
            fh.write("\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


def merge_samples(doc: dict, samples: Iterable[dict], params: SamplingParams) -> int:
    """Add sampled frames not already present. Existing entries are never touched. Returns #added."""
    have = {int(e["frame"]) for e in doc["frames"]}
    added = [new_entry(s) for s in samples if int(s["frame"]) not in have]
    if added:
        doc["frames"] = sorted(doc["frames"] + added, key=lambda e: e["frame"])
    new_params = params.to_dict()
    if doc.get("sampling") != new_params:
        doc.setdefault("sampling_history", []).append(doc.get("sampling"))
        doc["sampling"] = new_params
    return len(added)


def prepare(root: str | Path, timestamps_s: np.ndarray, annotations: dict | None,
            image_size: tuple[int, int], rotate_cw_deg: int, params: SamplingParams,
            recording: str | None = None) -> tuple[dict, int]:
    """Load ``<root>/labels.json`` (or start one), add any newly sampled frames, save.
    Returns ``(doc, n_added)``."""
    root = Path(root)
    path = labels_path(root)
    doc = load_labels(path)
    if doc is None:
        doc = empty_labels(recording or root.name, image_size, rotate_cw_deg, params)
    elif list(doc["image_size"]) != [int(image_size[0]), int(image_size[1])] or \
            int(doc["rotate_cw_deg"]) != int(rotate_cw_deg):
        raise ValueError(f"{path}: image size/rotation changed since labelling started "
                         f"({doc['image_size']}, {doc['rotate_cw_deg']}) -> ({list(image_size)}, {rotate_cw_deg})")
    n_added = merge_samples(doc, sample_frames(timestamps_s, annotations, params), params)
    if n_added or not path.exists():
        save_labels(path, doc)
    return doc, n_added


def _point(v: Any, image_size: tuple[int, int] | None) -> list[float] | None:
    if v is None:
        return None
    if not (isinstance(v, (list, tuple)) and len(v) == 2):
        raise ValueError(f"point must be [x, y] or null, got {v!r}")
    x, y = float(v[0]), float(v[1])
    if not (np.isfinite(x) and np.isfinite(y)):
        raise ValueError("point must be finite")
    if image_size is not None and not (0 <= x <= image_size[0] and 0 <= y <= image_size[1]):
        raise ValueError(f"point {v!r} outside image {image_size}")
    return [round(x, 2), round(y, 2)]


def validate_update(update: dict, image_size: tuple[int, int] | None = None) -> dict:
    """Clean a partial label update (only keys in LABEL_FIELDS). Raises ValueError when invalid."""
    out: dict = {}
    for k, v in update.items():
        if k not in LABEL_FIELDS:
            raise ValueError(f"unknown field {k!r}")
        if k == "hands_visible":
            if v is not None and (isinstance(v, bool) or v not in HAND_COUNTS):
                raise ValueError(f"hands_visible must be one of {HAND_COUNTS} or null")
            out[k] = v
        elif k == "pinch":
            if v is not None and v not in PINCH_STATES:
                raise ValueError(f"pinch must be one of {PINCH_STATES} or null")
            out[k] = v
        elif k == "skipped":
            if not isinstance(v, bool):
                raise ValueError("skipped must be a boolean")
            out[k] = v
        else:
            out[k] = _point(v, image_size)
    if out.get("hands_visible") == 0:  # nothing to pinch or point at
        out.update(pinch=None, thumb_tip_px=None, index_tip_px=None)
    return out


def apply_update(doc: dict, frame: int, update: dict) -> dict:
    """Validate and apply a label update to the entry for ``frame``; returns the entry."""
    entry = next((e for e in doc["frames"] if e["frame"] == int(frame)), None)
    if entry is None:
        raise KeyError(f"frame {frame} is not in the labelled sample")
    entry.update(validate_update(update, tuple(doc["image_size"])))
    entry["labelled_at"] = _now()
    return entry


def is_done(entry: dict) -> bool:
    """Labelled enough to count: skipped, no hands, or hand count + pinch state given.
    (Fingertips may be impossible to click when occluded, so they are not required.)"""
    if entry.get("skipped"):
        return True
    hv = entry.get("hands_visible")
    if hv == 0:
        return True
    return hv in (1, 2) and entry.get("pinch") is not None


def progress(doc: dict) -> dict:
    frames = doc["frames"]
    done = [e for e in frames if is_done(e)]
    return {
        "total": len(frames),
        "done": len(done),
        "skipped": sum(1 for e in frames if e.get("skipped")),
        "missing_tips": sum(1 for e in done if not e.get("skipped") and e.get("hands_visible") in (1, 2)
                            and (e.get("thumb_tip_px") is None or e.get("index_tip_px") is None)),
    }
