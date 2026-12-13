# Desk map clutter, 12 December 2026

One bounded pass, tested on synthetic desks only. The report describes about twenty overlapping
outlines on an otherwise empty 120 × 97 cm map at 15–20° down. The ranking below is by expected
reduction in visible clutter for that case. The causes can overlap. There is no live count per cause.

## 1. The map drew every track and every caption

`EditorDesk.paint` drew every confirmed object, including the last pose held under a hand or during
the one-second removal delay. Each got an independent label just above its outline. Text and “covered”
made those boxes taller. The editor also hit-tested every track. Hiding only the dashed stroke would
have left invisible click targets and suppressed the empty-desk hint.

**Sensing → Show unrecognised things** defaults off and persists on this Mac. Painting, click selection
and the empty hint use the same list. A recognised workspace thing remains visible through motion and
coverage. Naming an already described card now checks its cached appearance against the changed
workspace on the next picture, so it needn't move to be recognised. The existing uniqueness rules
still apply. The inspector remains available for naming things with the map overlay off.

Labels reserve their measured space including the second line. Regions and editing annotations get
space first, then named things, then unknowns. Names can move a few rows to fit. An unknown gets one
position. If no position fits, the caption is omitted and the visible outline remains selectable.
This is the biggest visual change because it covers all sources of false tracks at once.

## 2. A hand outline stopped at the wrist

`SurfaceGeometry.place` reduced up to 21 landmarks to a convex hull. `SurfaceHub.picture` passed
only that hull to both vision stages. The 15 mm margin around it missed the forearm. A separate
patch such as a watch, cuff or part of a sleeve could pass both the size test and the hand test.
The synthetic sweeping arm used in earlier tests was usually connected to a hand or the grid edge.

Keep landmark zero as the wrist. For each hand, extend a 9 cm strip away from the middle knuckle
through the wrist to the desk boundary, overlapping the hand by 2 cm. Short sections keep the
finder's circular shadow search local. The finder skips those pixels and the tracker holds things
behind them. A missing wrist or a direction shorter than 2 cm leaves just the hand mask. A bent arm,
lost hand, or the displacement of a raised arm when projected onto the plane at a shallow angle can
still defeat this estimate. The strip can also hide a real card until the arm moves.

## 3. The edge of the picture can be inside the map

`ObjectTracker` already refused to start tracks from `touchesEdge` blobs. `ObjectFinder` tested
only the outer rows and columns of the rectangular desk grid. The displayed dimensions describe
that bounding box. The camera sees only part of it. `DeskRectifier` filled the rest with black,
so a body, sleeve or laptop cut off at the camera border could still look like a complete interior
blob. At 17° down the synthetic check originally tracked both a clipped card and a whole one.

Carry the camera's sampling footprint through rectification. Ignore incomplete pixels during learning,
lighting and colour sampling. A blob against the grid boundary or a still-unlearnt neighbour, including
camera padding, cannot start or confirm a track. **Limit** — bring a real thing fully into view to
introduce it. An isolated laptop detail entirely inside the view can still look like a thing.

## 4. The first second could include the person

Learning advanced by elapsed time while masking only individual hand pixels. A sleeve elsewhere
could become background. Its removal then produced a difference in the opposite direction. The
existing ghost repair requires the exposed patch to resemble the surrounding desk and the old patch
to differ enough. Grain, shadows or a nearby hand can prevent that repair.

On startup and relearn, a detected hand interrupts the whole learning interval and discards its samples.
After learning, normal per-pixel masking resumes. A hand kept in view can delay learning indefinitely.
The finder cannot tell a motionless object or an undetected person from the original desk. Clear the
view and use **Sensing → The desk is empty now: learn it again**, leaving it clear for a second.

## 5. Time under a hand counted toward confirmation

The 0.3 s test compared a centre with its first position. A covered candidate could survive, and a
partial match could return without resetting its clock. An edge match could even confirm an interior
candidate. Once confirmed, moving, missing and covered unknowns were drawn just like stable ones.

Require 0.75 s of clear, still observations (four pictures at 4 Hz). Restart after displacement over
5 mm from the interval's start, a change of axis over 0.10 radians for an elongated thing, a partial
or missed view, coverage, or a gap over 0.5 s. A round blob's box angle is too noisy to use this way.
Keep confirmed identities and the removal grace period separate from eligibility for the optional
overlay. The thresholds trade some delay for fewer transient outlines and need a live check.

## Evidence from this pass

The seven new vision tests and the wrist assertion failed against the previous behaviour and passed
after the change. The 17° case kept only the whole card. All 46 ACSurface tests passed. The vision
suite passed 23 of 25. Registration could not create a pixel buffer and OCR returned no text. Both
failures reproduced on unchanged `d3cf2d3` in the same sandbox.

`tools/check.sh --quick` failed on sandbox restrictions during package resolution. The full script
would use a private recording. The app compiled directly with Swift. Its generated-input self-test
stopped at the unrelated Metal device check, so the editor and hub checks were also run on their
own. Both passed. No live input or visual inspection of a running map was possible.
