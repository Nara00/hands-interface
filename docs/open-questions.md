# Open questions

What is not known yet, what would settle it, and what it is blocked on. Closed questions move to the
experiment ledger (`docs/experiments/LEDGER.md`) or a decision record (`docs/decisions/`).

Blocked-on codes: **USER** needs a person at the phone or desk · **PERMISSION** needs a one-time
system prompt accepted · **NONE** can be done autonomously · **LATER** deliberately deferred.

## Perception

| # | Question | What settles it | Blocked on |
|---|---|---|---|
| Q1 | Is pretrained MediaPipe Hand Landmarker good enough from a desk-level camera looking up at palms (the target geometry)? This decides whether any fine-tuning is needed. | Gate-0 footage (`docs/protocols/capture-session-01.md`) through the benchmark: dropout, reacquisition, static jitter, pinch separability per scripted segment, plus visual review of failures. | USER |
| Q2 | Why does a Core ML call cost about 4x more at camera cadence than back to back on the iPhone (E-0004), and how much can be recovered? | E-0006: thread scheduling class, sleep vs spin, one batched call vs two calls. | NONE (phone unlocked) |
| Q3 | Does the penalty in Q2 also appear inside a live capture callback, where the system is not idle? | Capture probe with `infer=` at 120 and 240 fps. | PERMISSION (camera) |
| Q4 | Is pinch detectable with low false activation from 2D aperture alone at the target geometry, or is a 3D / learned contact cue needed? | Gate-0 pinch segments; calibrate thresholds per user; later a physical contact reference. | USER |
| Q5 | How accurate are fingertip positions physically (not just consistent between models)? | A printed target sheet with known dot positions touched in sequence; homography from the sheet gives pixel ground truth. | USER, LATER |
| Q6 | Is NVIDIA EgoHand usable as an offline teacher for this viewpoint, and can it run at all without an NVIDIA GPU? | `docs/research/egohand-feasibility.md` (facts), then a run on Gate-0 footage if feasible. | NONE, then USER |
| Q7 | Why is the official MediaPipe Tasks Python runtime 22-29 ms per frame on this Mac when its landmark model runs in about 1 ms through Core ML? | Profile with one hand / no hand, GPU delegate, XNNPACK thread count. Low priority: it is only a reference implementation here. | NONE, LATER |
| Q8 | Does Apple Vision's hand pose have any role (for example as a bootstrap detector or a fallback)? | Its cost (7-12 ms on the Mac) and visibly worse finger placement on the public corpus argue no; revisit only if MediaPipe's palm detector fails on target footage. | USER |

## Capture and geometry

| # | Question | What settles it | Blocked on |
|---|---|---|---|
| Q9 | Sustained delivery at Ultra Wide 1080p 120 fps and 240 fps (binned): real cadence, drops, delivery delay, exposure reached indoors, heat over 10+ minutes. | Capture probe runs. | PERMISSION |
| Q10 | Which placement works: flat lens-up, tilted, or low oblique; landscape or portrait? | Gate-0 footage in each placement; the probe logs the true optical-axis elevation from the phone's gravity sensor. | USER |
| Q11 | 120 fps un-binned or 240 fps binned? Binning costs sharpness and noise; 240 fps halves frame age and motion per frame. | Same scripted segment recorded both ways; compare jitter, dropout and blur, and the thermal curve. | USER |
| Q12 | How short can exposure be under ordinary desk lighting before noise hurts tracking more than blur does? | Exposure-cap sweep (`max_exposure_ms`) on a moving hand. | USER |
| Q13 | Rolling-shutter skew at these modes. | Fast horizontal sweep of a straight edge; measure slant. | USER, LATER |
| Q14 | Lens calibration and distortion at 106 deg FOV; whether MediaPipe copes with the periphery un-rectified. | Checkerboard calibration; compare tracking on raw vs undistorted frames. | USER, LATER |

## Transport, estimation, input

| # | Question | What settles it | Blocked on |
|---|---|---|---|
| Q15 | Latency and jitter of phone-to-Mac delivery: infrastructure Wi-Fi UDP, peer-to-peer, wired (usbmuxd). | Timestamped echo test with both ends instrumented. | NONE |
| Q16 | Clock alignment between phone and Mac good enough to quote end-to-end latency. | Round-trip offset estimation over the chosen transport. | NONE |
| Q17 | `CGEvent` injection latency and coalescing at 120 Hz; behaviour of drag and scroll. | Mac-side injector with event-tap timestamps. | PERMISSION (Accessibility) |
| Q18 | Physical motion-to-photon latency. | High-speed video (the phone's own 240 fps camera filming hand and screen together). | USER |
| Q19 | Filter design: lag vs jitter for pointing; prediction horizon that helps without overshoot. | Replay of recorded tracks through candidate filters; needs Q1 footage to be meaningful. | USER |

## Sensors beyond the camera

| # | Question | What settles it | Blocked on |
|---|---|---|---|
| Q20 | Can the phone's own accelerometer time a desk tap (contact "when") well enough to pair with optical "where"? | Gate-0 `desk_tap` segment: motion log vs fingertip trajectory. | USER |
| Q21 | LiDAR as a one-shot scale / desk-plane calibration. | After Q10 fixes the placement. | LATER |
| Q22 | AirPods head-motion rate on macOS; webcam gaze as a coarse region selector. | Direct measurement when head input is started. | LATER |

## Raised by the first target-view measurements (2026-12-04)

| # | Question | What settles it | Blocked on |
|---|---|---|---|
| Q23 | MediaPipe's left/right label flips while a single hand moves (about 8% of frames from below, G0-1; about 50 flips per corpus minute on public footage, E-0002). What per-track estimator is stable and still recovers when two hands cross and tracks swap? | Store the raw handedness score per frame; replay candidate estimators on the `two_hands` / `cross` segments. | USER (takes with two hands) |
| Q24 | One 2.17 s gap between frames in the first capture after an app launch (E-0013). Start-up artefact or something that can happen mid-session? | Gap check on every imported take; a cold-start capture repeated ten times. | NONE |
| Q25 | The phone's LED as fill light: flicker or banding at 4 ms exposures, heat and battery cost, the level available when warm, glare. | Takes `air-flash` vs `air-room` (`scripts/luma_flicker.py`, SEGMENTS.md); E-0012 repeated with the LED on. | USER |
| Q26 | The format survey gives the binned 240 fps format `maxISO` 750 (un-binned 120 fps: 1200), which matches the 746 seen in a dim room (G0-0) — yet one run reported 906 (E-0013). Is 750 a hard limit for auto exposure, and how much light does the un-binned format really gain once binning's larger effective pixels are counted? | A fixed dim scene captured in both formats, with `ev=0/+1/+2`: compare image noise and luma, not ISO numbers. | NONE |
| Q27 | Is "hover" really still? In G0-0 the hand asked to hold still wandered by 17% of its own size. A still-hand reference needs a hand that is actually still. | `hover_braced` segment (elbow on the desk) in the `air` script. | USER |

## Raised by review 02, the model survey and the first interaction work (2026-12-04)

| # | Question | What settles it | Blocked on |
|---|---|---|---|
| Q28 | Apple Vision hand pose on the iPhone under the current OS: Apple announced a smaller, faster model in 2025. Latency and behaviour on frame-filling and edge-on hands? (The 12 ms in ADR-0001 is a Mac number.) | A probe mode that runs the Vision request on live frames next to the baseline. | USER (phone) |
| Q29 | Does a larger landmark network fix edge-on palms and close-ups? | RTMPose-m Hand5 converted and run in the harness as an internal comparator (weights not shippable); labelled edge-on frames. | Labels |
| Q30 | EgoHand's training-data lineage through SAM 3D Body (survey reports InterHand2.6M and DexYCB, both non-commercial, in the backbone's mix); HaGRIDv2's share-alike terms; the velocity-gated pinch patent. | Counsel. | USER |
| Q31 | Interaction rule v1 (thresholds 0.30 / 0.70 plus fist, arming, in-view and release-hold rules; ledger I-1) was written on the two takes it is reported on. Does it hold on an untouched take, another person, and ordinary desk activity with no click intended? | Take 3 scored with the rule frozen; labelled contact and release times; false activations per minute of non-click use. | USER (takes), labels |
| Q32 | With one hand in view the detector runs on three frames in four looking for a second hand (S-1). What does running it less often, or off the frame's critical path, cost in time-to-second-hand? | Replay with `fillInterval` 2 / 4 / 8 on the two-hand segments; then the asynchronous detector with the freshness contract of review 02 finding 9. | NONE |
| Q33 | The pointer filter (1.0 Hz, beta 20, in image heights) was chosen on recorded tracks against the unfiltered pointer. What do people actually prefer and achieve? | The pointing game in the Mac app (throughput, misses) at three or four settings. | USER |

| Q34 | Binned 240 fps or binned 120 fps? The latency difference is about 3 ms at the median (ledger F-1 as corrected, E-0010), against twice the light per frame and half the frames to process; the simulation could not decide it and changed two-hand counts in room light. | One real take at each rate, same binned format, matched light and motion, both scored with the frozen rule; phone timings and heat at each. | USER (takes) |
| Q35 | Two hands close together: which hand owns a click, and what happens to a held drag when that is ambiguous (review 03, finding 4)? Today a duplicate is removed before identities are assigned and matching is greedy in packet order. | Both assignments scored with motion, elapsed time and scale; cancel a held drag on ambiguity; tests for convergence, overlap and crossing while held; then the `cross` and `two_pinch` segments with per-hand labels. Until then real clicks stay inside the lab app. | Labels |
| Q36 | What is the pointer's real latency, hand to pixel? Nothing so far measures it: the filter study compares trajectories (review 03, finding 13), and the wire ages are loopback. | Hand and display in one high-speed camera view; on the wire, receive-side age over Wi-Fi with previews on and off. | USER |
