# Capture session 01 — target-geometry footage (Gate 0)

**Why this exists.** Every hand-tracking number before 2026-12-04 came from public stock footage shot
from above or in front. The product looks up at the hands from a phone lying on the desk. Model
adequacy, the click threshold, the lighting policy and the need for fine-tuning can only be judged on
footage from that viewpoint, of the gestures the product will use.

**Revision 2 (2026-12-04, after independent review 01 and the first self-test clip).** Revision 1
changed placement, frame rate and exposure between clips and so could not attribute a difference to
any of them; it also used one spoken script for every placement, a third of which (hands resting on
the desk) is invisible to a camera lying flat. This revision fixes one geometry and changes **one
variable per clip**.

## What a take is

`apps/ACProbe/take.sh <name> [options]` records one clip while the phone **speaks prompts**, then
pulls it, runs the baseline tracker, evaluates it per segment and opens the video with the skeleton
drawn on it. Nothing has to be answered on the Mac. A take lasts about 2.5 minutes.

Fixed for every take in this session: rear Ultra Wide camera, 1920x1080, 240 fps (binned format),
auto exposure (it cannot exceed 4.2 ms at 240 fps), phone flat on the desk, screen down, cameras up.
The probe measures the camera's optical-axis elevation from gravity and stores it with the clip.

## The `air` script and what each segment decides

Each prompt is spoken first; the action window starts when it ends and is logged on the camera clock.
Where the prompt asks for a number of repetitions, that number is the ground truth for event counts.

| Segment | Prompt asks for | What it measures | Product consequence |
|---|---|---|---|
| `hover_still` | open hand, still, in the air | landmark jitter with a free-floating hand | how much the cursor shakes when the user is not moving; how much filtering (= lag) is needed |
| `hover_braced` | the same with the elbow on the desk | jitter with most of the arm tremor removed | separates the tracker's noise from the person's; the lower bound a filter can reach |
| `slow_move` | slow circles | continuity and noise in normal pointing | baseline pointer quality |
| `fast_move` | fast side to side | dropouts under motion blur at 240 fps | whether the cursor freezes or jumps on a quick reach |
| `height` | hand close to the camera, then far | working range of distances; hand size in pixels | how high above the phone the product works; focus limits |
| `pinch_slow` (8) | eight slow pinches | separation between open and closed aperture; event count vs 8 | whether a click can be detected without false or missed clicks, and how wide the usable threshold is |
| `pinch_fast` (10) | ten fast pinches | shortest pinch the tracker resolves | double-click and rapid clicking |
| `pinch_drag` (4) | pinch, drag sideways, release, four times | whether the pinch stays closed while the hand moves | dragging a window without dropping it half-way |
| `fist` (3) | close and open the fist | detector and landmarks on a closed hand | hand at rest between gestures; false clicks from a relaxed curl |
| `rotate_palm` | palm down, sideways, up | self-occlusion; left/right label stability | which hand orientations are usable |
| `exit_reenter` (3) | leave the view and come back | time to find the hand again; behaviour at the image edge | cursor delay when the hand returns from the keyboard |
| `two_hands` | both hands, open, moving | two simultaneous tracks | two-handed gestures; identity of each hand |
| `two_pinch` (5) | both hands pinch together | pinch on each hand at once | zoom / rotate gestures |
| `cross` | one hand over the other | occlusion and identity swaps | the cursor must not jump to the other hand |
| `natural` | free pointing and clicking | whatever the script did not think of | sanity check on everything above |

## Takes for this session (same geometry, one variable each)

| Take | Command | Variable | Question |
|---|---|---|---|
| 1 | `apps/ACProbe/take.sh air-flash torch=0.3` | iPhone LED on at 30% | tracking with the hand well lit from the camera's side |
| 2 | `apps/ACProbe/take.sh air-room` | LED off, ordinary room light | how much the LED buys: noise, dropouts, pinch margin against take 1 |
| 3 (optional) | `apps/ACProbe/take.sh air-lamp` | LED off, a lamp or torch beside the phone pointing up at the hand | whether external light does the same job without the phone's LED |

The 28 s self-test (`selftest`, dim room: exposure and ISO both at their limits) is the dark reference
for the three segments it contains.

Later sessions, each again changing one thing from take 1: phone tilted towards the user; phone
standing at a low oblique angle (with `SCRIPT=gate0`, which adds resting hands and desk taps); 120 fps
un-binned; a second person; a bright window or ceiling light inside the image.

## Revision 3 — the next takes (planned 2026-12-04, after review 02; not recorded yet)

The first two takes were used to *write* the click rules (ledger I-1), so they can no longer test
them, and they differed in pace, window lengths and order as well as in light (review 02, finding 7).
The next takes fix that. Nothing in the tracker, the thresholds, the four rules, the pointer filter
or the scoring changes between now and their evaluation.

| Take | Purpose | What is different from take 1 |
|---|---|---|
| 3 `air-v1-a` | **First untouched test of interaction rule v1**: do the counted segments still match, with no false clicks elsewhere? | LED 0.3; script `air2` (`SCRIPT=air2 apps/ACProbe/take.sh air-v1-a torch=0.3`): the `air` segments with a spoken "ya" / "alto" around each counted one, plus `pinch_curled` and `half_pinch` |
| 4 `desk-noclick` | False clicks per minute when no click is intended | Script `desk` (`SCRIPT=desk apps/ACProbe/take.sh desk-noclick torch=0.3`): about three minutes of ordinary desk activity above and around the phone — typing, mouse, reaching for things, a relaxed hand, pointing at the screen, talking with the hands. No pinches on purpose |
| 5, 6 `light-A/B` | Light, properly: one variable | Two short blocks (hover, slow move, eight pinches, both hands), identical script, LED on in one and off in the other, **order decided by coin**; hand at a marked height |
| 7 `air-v1-b` | A second person | Same as take 3 |

The scripts exist (`CaptureScript.air2`, `.desk`; the app builds; neither has been recorded). In
`air2` the instruction and the count are spoken first, then "ya" opens the window and "alto" closes
it; each prompt's completion and the cue times are kept in the log; a pinch with the other fingers
curled (`pinch_curled`, six asked) and a pinch that stops short of touching (`half_pinch`, no click
asked) are their own segments — the fist rule and the thresholds have seen neither.

**Changed after the freeze and before take 3 exists (2026-12-04, review 03; ledger R-3).** The
thresholds and the four rules are untouched. What changed is what the engine does when it stops
seeing a hand: identities now expire by elapsed time (0.1 s, the same 24 frames at 240 per second)
before new hands are matched, a stream that jumps back in time cancels what was held, a hand with
non-finite numbers is ignored, and the press point is never older than its lookback. Re-scored on
takes 1 and 2, on both tracker streams: every count, every start time and every identity is
unchanged; one pinch that ends by loss ends one frame earlier. Nothing else may change before take 3.

**How take 3 is scored.** `take.sh` now does it by itself: the take is tracked by the Swift tracker
(what the phone runs) and by the Python reference, the engine runs on each stream, and the first
result of each is written once to `bench/results/G0-target-geometry/<take>/interaction/` with the
commit and the input hashes, before anybody looks at the footage. Later runs go beside it; the first
is kept whatever is changed afterwards. The count that is compared with the script is the same as
before (a pinch belongs to the segment in which it starts, from the start of the prompt); the count
per hand and the count between the spoken cues are printed beside it. *(Before this revision the
documented command ran only the older per-segment scorer: it would not have tested the rule at all.)*

Labels: before any accuracy statement, the counted gestures of takes 1 to 3 are marked by hand
(contact and release per hand) with `label_tool.py`, after its frame-binding fix.

## Before a take

* Phone unlocked, on the same Wi-Fi as the Mac, lying flat with the screen down where the right hand
  normally hovers, long side parallel to the desk's front edge.
* Sleeves up to the wrist. Hand about 20 cm above the phone unless the voice says otherwise.
* Do not help the tracker: move and pinch the way you naturally would. If you lose count, carry on.
* Tell me afterwards about anything unusual (a ring or watch, a lamp in view, a miscount).

## What comes out

`bench/results/G0-target-geometry/<take>/SEGMENTS.md` (one row per segment: frames short of the hands
asked for, gaps, left/right flips, speed, hand size, fingertip noise, pinches detected vs asked and the
range of thresholds that reproduces the asked count, false pinches while the hand was asked to stay
open) and `overlay.mp4`. All of it is "vs script" or ground-truth-free; none of it is landmark
accuracy. Accuracy needs human labels on sampled frames:

```sh
cd perception && uv run python scripts/label_tool.py <take>
```

## Privacy

Clips, renders and labels stay on this Mac under `data/captures/` and `bench/results/`, excluded from
version control. Nothing is uploaded.
