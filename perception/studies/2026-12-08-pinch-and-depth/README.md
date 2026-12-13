# Study scripts behind ledger entries K-1, T-1, T-2, P-2 and the P-1 addendum (2026-12-08)

Exploratory code, kept as it was run so the figures quoted in the ledger can be traced. It is not the product:
the rule that shipped is `swift/ACTrackingCore/Sources/ACInteraction/PinchTrigger.swift`, scored by
`scripts/eval_interaction.py`; the throw figures come from `scripts/eval_throws.py`; the pointer table from
`scripts/pointer_bench.py`.

Run from `perception/` (the scripts read `../bench/results/G0-target-geometry/<take>/<tracker>/every_frame/frames.npz`
and `../data/captures/<take>/annotations.json`, which are not in version control):

    uv run python studies/2026-12-08-pinch-and-depth/<script>.py [mp-coreml-ane | swift-ane]

| Script | What it answers | Ledger |
|---|---|---|
| `pinch_proto.py` | Rule 1 emulated on the main hand; the table of asked counts | K-1 |
| `pinch_v2.py`, `pinch_v3.py` | First gates against the hidden-index fault (jump and index-by-middle) | K-1, point 2 |
| `pinch_v5.py` | Two-level entry, guards for a hand leaving the view, the gate's episodes listed | K-1 |
| `pinch_v6.py` | The gate with the thumb test, against no gate and the gate without it; how late releases are reported | K-1, point 3 |
| `gate_feat.py` | Thumb and index displacement in the palm's frame at every gate trigger | K-1, point 3 |
| `depth_feat.py` | Spread of seven hand-size measures while the hand stays in place | T-1, result 1 |
| `gain_pick.py`, `stopgo.py` | Precision-gain settings: rest steadiness, movement error, drawn speed by hand-speed band | P-1, addendum |
| `stop_overshoot.py`, `stop_variants.py` | How far the read-ahead draws the pointer past its resting place when the hand stops, and the scaling that reduces it | P-2 |
| `throw_window.py` | Throw direction error for release windows of 100 / 150 / 200 ms ending 0 to 60 ms before the release | T-2 (a) |
| `depth_feat2.py` | A hand size that ignores tilt (scale of the affine map from a flat-palm template) against the shipped one, while the hand stays in place | T-2 (b) |
| `throw_size.py` | The 19 throws with that size instead of the shipped one | T-2 (b) |

Limits that apply to all of them: one person's hands, four takes, the prototypes follow only the main hand (the
hand nearest to where it was on the previous frame), and the counts they are compared with are what the voice
asked for, not what the hand did.
