"""The interaction scorer's own rules, on made-up engine output (no recording needed)."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))

import eval_interaction as ei  # noqa: E402


def _pinch(i: int, t0: float, t1: float, **more) -> dict:
    return {"id": i, "t0": t0, "t1": t1, "t0_seen": t0, "t1_seen": t1, **more}


def _rows(pinches: list[dict], label: str = "pinch_tap", count: int = 2) -> list[dict]:
    segs = [{"label": label, "t_start_s": 0.0, "t_end_s": 10.0, "expected_count": count}]
    return ei.score({"pinches": pinches}, segs)


def test_a_quick_repinch_follows_a_pinch_that_ended_by_opening():
    rows = _rows([_pinch(5, 1.0, 2.0), _pinch(5, 2.1, 2.5)])
    assert rows[0]["repinched_within_150ms"] == 1


def test_a_new_hand_given_a_lost_hands_number_is_not_a_repinch():
    # review 06, finding 27: identity 5 is lost at 2.0 s while pinching; a pinch of a hand numbered 5 at 2.1 s
    rows = _rows([_pinch(5, 1.0, 2.0, cancelled="lost"), _pinch(5, 2.1, 2.5)])
    assert rows[0]["repinched_within_150ms"] == 0
    assert rows[0]["ended"] == {"lost": 1, "opened": 1}


def test_nor_is_one_after_a_pinch_whose_fingertips_went_out_of_sight_or_that_never_ended():
    assert _rows([_pinch(5, 1.0, 2.0, cancelled="unseen"), _pinch(5, 2.1, 2.5)])[0]["repinched_within_150ms"] == 0
    assert _rows([_pinch(5, 1.0, 2.0, open_at_end=True), _pinch(5, 2.1, 2.5)])[0]["repinched_within_150ms"] == 0


def test_a_fist_taken_back_is_counted_apart_and_is_not_a_pinch():
    rows = _rows([_pinch(5, 1.0, 1.1, cancelled="fist"), _pinch(5, 3.0, 3.5)], count=1)
    assert rows[0]["pinches"] == 1 and rows[0]["cancelled_as_fist"] == 1


def test_a_label_nobody_listed_is_flagged_and_not_scored():
    rows = _rows([_pinch(5, 1.0, 2.0)], label="some_new_label")
    assert rows[0]["unknown_label"] and rows[0]["asked"] is None
