import json
import os

import numpy as np
import pytest

from aircontrol import labels as L

FPS = 100.0
TS = np.arange(4000) / FPS  # 40 s


def _ann():
    return {"segments": [
        {"label": "countdown", "t_start_s": 0.0, "t_end_s": 5.0, "prompt": "ready"},
        {"label": "hover_still", "t_start_s": 5.0, "t_end_s": 12.0, "prompt": "hover"},
        {"label": "pinch_slow", "t_start_s": 12.0, "t_end_s": 22.0, "t_action_s": 13.0,
         "expected_count": 8, "prompt": "pinch slowly"},
        {"label": "two_pinch", "t_start_s": 22.0, "t_end_s": 30.0, "prompt": "both hands"},
        {"label": "fast_move", "t_start_s": 30.0, "t_end_s": 36.0, "prompt": "fast"},
        {"label": "end", "t_start_s": 36.0, "t_end_s": 40.0, "prompt": "done"},
    ]}


def _by_seg(samples):
    out = {}
    for s in samples:
        out.setdefault(s["segment"], []).append(s)
    return out


def test_usable_window():
    assert L.usable_window({"t_start_s": 5.0, "t_end_s": 12.0}) == (7.0, 12.0)
    assert L.usable_window({"t_start_s": 12.0, "t_end_s": 22.0, "t_action_s": 13.0}) == (13.0, 22.0)
    # t_action_s wins even when it is earlier than t_start_s + 2
    assert L.usable_window({"t_start_s": 12.0, "t_end_s": 22.0, "t_action_s": 12.5}) == (12.5, 22.0)
    assert L.usable_window({"t_start_s": 0.0, "t_end_s": 1.5}) is None


def test_sampling_deterministic():
    a = L.sample_frames(TS, _ann())
    b = L.sample_frames(TS, _ann())
    assert a == b
    c = L.sample_frames(TS, _ann(), L.SamplingParams(seed=1))
    assert [s["frame"] for s in a] != [s["frame"] for s in c]
    assert [s["frame"] for s in a] == sorted(s["frame"] for s in a)


def test_sampling_counts_and_windows():
    samples = L.sample_frames(TS, _ann())
    by = _by_seg(samples)
    assert set(by) == {"hover_still", "pinch_slow", "two_pinch", "fast_move"}  # countdown/end skipped
    assert len(by["hover_still"]) == 8
    assert len(by["fast_move"]) == 8
    assert len(by["pinch_slow"]) == 24
    assert len(by["two_pinch"]) == 24
    # windows: without t_action_s -> t_start+2 .. t_end; with t_action_s -> t_action .. t_end
    assert all(7.0 <= s["t_capture_s"] <= 12.0 for s in by["hover_still"])
    assert all(13.0 <= s["t_capture_s"] <= 22.0 for s in by["pinch_slow"])
    assert all(24.0 <= s["t_capture_s"] <= 30.0 for s in by["two_pinch"])
    assert all(32.0 <= s["t_capture_s"] <= 36.0 for s in by["fast_move"])
    for s in samples:
        assert s["t_capture_s"] == TS[s["frame"]]


def test_sampling_custom_counts_and_short_segment():
    ann = {"segments": [{"label": "pinch_fast", "t_start_s": 0.0, "t_end_s": 2.05},  # 6 usable frames
                        {"label": "idle", "t_start_s": 10.0, "t_end_s": 20.0}]}
    by = _by_seg(L.sample_frames(TS, ann, L.SamplingParams(per_segment=3, pinch_per_segment=50)))
    assert len(by["pinch_fast"]) == 6
    assert len(by["idle"]) == 3


def test_sampling_prefix_stable():
    small = {s["frame"] for s in L.sample_frames(TS, _ann(), L.SamplingParams(per_segment=4, pinch_per_segment=10))}
    big = {s["frame"] for s in L.sample_frames(TS, _ann())}
    assert small < big


def test_no_segments_uniform():
    s = L.sample_frames(TS, {}, L.SamplingParams(uniform_n=50))
    assert len(s) == 50 and len({x["frame"] for x in s}) == 50
    assert all(x["segment"] is None for x in s)
    assert s == L.sample_frames(TS, None, L.SamplingParams(uniform_n=50))
    frames = np.array([x["frame"] for x in s])
    assert frames.min() < 1000 and frames.max() > 3000  # spread over the recording


def test_prepare_resume_never_overwrites(tmp_path):
    p = L.SamplingParams(per_segment=4, pinch_per_segment=10)
    doc, n = L.prepare(tmp_path, TS, _ann(), (1920, 1080), 0, p)
    assert n == 28 and (tmp_path / "labels.json").exists()
    assert doc["schema_version"] == L.SCHEMA_VERSION and doc["labeller"] == "human"
    f0 = doc["frames"][0]["frame"]
    L.apply_update(doc, f0, {"hands_visible": 1, "pinch": "touching",
                             "thumb_tip_px": [100.5, 200.25], "index_tip_px": [110, 205]})
    L.save_labels(tmp_path / "labels.json", doc)

    # Same params: nothing added, label kept.
    doc2, n2 = L.prepare(tmp_path, TS, _ann(), (1920, 1080), 0, p)
    assert n2 == 0
    e = next(e for e in doc2["frames"] if e["frame"] == f0)
    assert e["pinch"] == "touching" and e["thumb_tip_px"] == [100.5, 200.25]

    # More samples: added, existing label still intact, sampling history recorded.
    doc3, n3 = L.prepare(tmp_path, TS, _ann(), (1920, 1080), 0, L.SamplingParams())
    assert n3 == 64 - 28
    assert len(doc3["frames"]) == 64
    e = next(e for e in doc3["frames"] if e["frame"] == f0)
    assert e["pinch"] == "touching" and e["hands_visible"] == 1
    assert doc3["sampling"]["per_segment"] == 8 and doc3["sampling_history"][-1]["per_segment"] == 4
    on_disk = json.loads((tmp_path / "labels.json").read_text())
    assert on_disk == doc3

    # Fewer samples requested later: nothing removed.
    doc4, _ = L.prepare(tmp_path, TS, _ann(), (1920, 1080), 0, L.SamplingParams(per_segment=1, pinch_per_segment=1))
    assert len(doc4["frames"]) == 64

    with pytest.raises(ValueError):
        L.prepare(tmp_path, TS, _ann(), (1080, 1920), 90, p)


def test_atomic_save(tmp_path, monkeypatch):
    path = tmp_path / "labels.json"
    L.save_labels(path, {"a": 1})
    assert json.loads(path.read_text()) == {"a": 1}

    def boom(*a, **k):
        raise OSError("disk full")
    monkeypatch.setattr(L.os, "replace", boom)
    with pytest.raises(OSError):
        L.save_labels(path, {"a": 2})
    assert json.loads(path.read_text()) == {"a": 1}  # original intact
    assert os.listdir(tmp_path) == ["labels.json"]   # temp file cleaned up


def test_atomic_save_uses_same_dir(tmp_path, monkeypatch):
    seen = []
    real = os.replace

    def spy(src, dst):
        seen.append((os.path.dirname(src), os.path.dirname(dst)))
        real(src, dst)
    monkeypatch.setattr(L.os, "replace", spy)
    L.save_labels(tmp_path / "labels.json", {"b": 1})
    assert seen == [(str(tmp_path), str(tmp_path))]


def test_validate_update():
    v = L.validate_update({"hands_visible": 0, "pinch": "touching", "thumb_tip_px": [1, 2]})
    assert v == {"hands_visible": 0, "pinch": None, "thumb_tip_px": None, "index_tip_px": None}
    for bad in ({"pinch": "closed"}, {"hands_visible": 3}, {"hands_visible": True}, {"skipped": 1},
                {"thumb_tip_px": [1]}, {"thumb_tip_px": [float("nan"), 1]}, {"model_pred": 1}):
        with pytest.raises(ValueError):
            L.validate_update(bad)
    with pytest.raises(ValueError):
        L.validate_update({"index_tip_px": [2000, 10]}, (1920, 1080))


def test_progress_and_done():
    doc = L.empty_labels("x", (100, 100), 0, L.SamplingParams())
    L.merge_samples(doc, [{"frame": i, "t_capture_s": i / 10} for i in range(4)], L.SamplingParams())
    L.apply_update(doc, 0, {"skipped": True})
    L.apply_update(doc, 1, {"hands_visible": 0})
    L.apply_update(doc, 2, {"hands_visible": 1, "pinch": "apart"})
    L.apply_update(doc, 3, {"hands_visible": 2})
    assert L.progress(doc) == {"total": 4, "done": 3, "skipped": 1, "missing_tips": 1}
    with pytest.raises(KeyError):
        L.apply_update(doc, 99, {"skipped": True})
