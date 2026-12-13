# Digest of the deep-research results (2026-12-08)

The reports in this folder were produced by deep research from the prompts in `../prompts/`. Eight were read on
2026-12-08 by two reading agents, whose digests follow as they were returned; the ninth (heat) arrived that
evening and its digest, at the end, is the technical owner's. They are desk research: nothing
in them was measured here, several of their sources are weak, and each digest ends with the claims that must
be checked before anyone builds on them. What this project then did with them is in the experiment ledger
(`docs/experiments/LEDGER.md`: T-2 for the throw window and the tilt-free hand size, P-2 for the read-ahead)
and in the lab app (the Water and Instrument screens, the hand shadow in the 3D stages).

One correction to the second digest: its first "feel rule we are probably breaking" says the pointer runs from
the thumb-index midpoint. It does not: the pointer is the filtered palm centre, and a click lands where the
pointer was before the fingers began to close (`HandState.pressPoint`). The midpoint is only drawn.

## Perception: contact, the hidden index finger, depth, AirPods and the head

**A. Findings that change what we build**

*1. Contact detection*
- Only fingertip pixels can separate touch from a 1 cm gap. Landmarks, sound and depth cannot. Build a crop classifier (two ~96 px crops, MobileNet-class) on the Neural Engine. The analogue is EgoTouch (UIST 2024): 96.4% true positives at 5.6% false positives, FastViT-T8, 3.8M params, 0.75 ms on an iPhone 12 Pro. That case is finger on skin from a headset, so the figure is a hint, not a prediction.
- Cue from below: a bright sliver between the pads against a dark, backlit silhouette. Palm-up: the closed thumb-index "O" ring. Expect lower accuracy palm-up, and plan for it.
- Add a causal GRU/TCN (100-300k params, 100-200 ms window) with hysteresis and occlusion locking: freeze the last confident state during your 25-800 ms glitch. A 2-frame lookahead costs 8 ms at 240 Hz versus 67 ms at 30 Hz. Target is about 20-25 ms contact-to-event, against 30-50 ms measured on Quest.
- Data is the critical path. No public dataset exists. Self-label: an offline bidirectional teacher, the MacBook camera as a second view, and optionally foil pads wired to the Mac headset jack for timing (training sessions only). Aim for 15-25 people × 300 pinches + 300 near-misses each.
- **NOT possible:** LiDAR, TrueDepth (it faces the desk), passive mic (a single mic has never been shown to work), ultrasound (it times when motion stops, not contact).

*2. Index occlusion*
- No off-the-shelf model runs at 240 Hz. HaMeR (671M), WiLoR and Hamba run at about 30 FPS and are tied to non-commercial licences: MANO, WiLoR CC-BY-NC-ND, FreiHAND, HO-3D, DexYCB, InterHand, AssemblyHands, HOT3D hand labels. Commercially safe: MediaPipe (Apache-2.0), Meta MHR, SAM 3D Body; Ego-Exo4D still needs checking.
- Near-term fix: make the Kalman filter visibility-aware. When the tip is judged occluded, propagate it in the hand's local frame and hold the pinch state. That extends your gate; today it only detects.
- Longer term: a MobileOne-S1-class student (≤5M params; S1 runs 0.89 ms on an iPhone 12 Neural Engine) with visibility, contact and GRU heads, trained on iPhone-below + Mac-above triangulated labels. Train with synthetic masking of the tip for 6-200 frames.
- HaMeR runs on the Mac Neural Engine at about 30 FPS, so it works as an offline labeller, but only for evaluation if we want to stay commercially clean.

*3. Depth*
- **NOT possible: LiDAR concurrent with 240 fps.** `builtInLiDARDepthCamera` is 1x only, depth ≤30 fps at 320×240. Every multi-cam format the report found is ≤60 fps. ARKit `sceneDepth` (256×192 at 60 Hz, really about 15 Hz) takes over the camera. The report hedges that this is absence of a counterexample, so it proposes a one-day format audit (E1) to settle it.
- Replace the palm-size ruler with a per-user rigid template and PnP on wrist + MCPs, calibrated once against LiDAR or a card. Claimed 2-5%, which is an estimate, not a measurement.
- A filter state of [Z, Ż, ln S, skin bias] with LiDAR re-anchoring at ≤30 Hz, gated when the palm has fewer than about 15 depth pixels. Expect about +5 mm skin bias. Use LiDAR for the palm only: a fingertip gets at most one real LiDAR dot, so its depth is interpolated.
- Looming (ṡ/s) gives scale-free axial velocity at 240 Hz, which helps throws.
- The multi-cam cost is charged at the format's maximum fps; `systemPressureCost` above 3 shuts capture down. This is the only thermal-relevant hook in the four reports.

*4. AirPods*
- The window effect needs eye position; `CMHeadphoneMotionManager` gives orientation only. Use Mac camera + Vision `VNDetectFaceLandmarksRequest` rev 3 (pupils). **NOT possible: an AirPods-only window.**
- AirPods motion: 25-50 Hz, rate not settable, yaw drifts. It stops entirely if AirPods are the selected input mic.
- Head-tracked audio: the automatic modes (PHASE, `AVAudioEnvironmentNode`, `AUSpatialMixer`) need an entitlement that may not be granted. To avoid it, rotate the listener yourself from the motion stream. Only mono sources can be spatialised.
- Output latency is about 126 ms on AirPods Pro 2 (measured on iPad). Good for continuous cues (a hum that follows the hand, a closing tone tied to finger gap), not for click confirmation.
- No public API for system nod/shake. Write your own detector; in-ear state comes from connect/disconnect events.

**B. Contradictions**
- The depth report says the error is the model, not noise ("1 px ≈ 1.5 mm"). Your 7-12% spread while hovering still is 20-35 mm at 30 cm, which is noise. Landmarks are regressed on a ~224 px crop with about 10% palm-size error, not at full-frame pixels. Template PnP fixes the rotation bias, not the hover spread.
- AirPods latency: about 126 ms (AirPods report) vs "160+ ms" (contact report).
- LiDAR minimum range: about 9-12 cm (iPhone 17 Pro) vs 26-30 cm (older models), both in the depth report. Your 20-25 cm zone is unresolved.
- The two HaMeR-on-Mac repos differ: "fasterhamer" on GitHub vs "fasthamer 0.8.1" on PyPI, with different input details.
- WiLoR speed: detector only at 138-175 FPS vs ViT-H at 43.5 FPS.
- None of the plans (crop CNN + landmark + student on the Neural Engine, LiDAR assist) budgets for your thermal "serious" state after about 400 s.
- Report 2 says aperture "saturates at 0.17" in both states. Your data shows overlapping ranges, not saturation.

**C. Next steps (ranked by wow per effort)**
1. Head-coupled window from the Mac camera driving the existing off-axis prototype. [Mac-only, no phone needed] Payoff: the headline demo; head lag is forgiving. Risk: the scene "swims" from wrong screen size, FOV or lid angle; one viewer; weaker in person than on video.
2. Occlusion lock: hold pinch state and propagate the tip in the hand frame, replayed on existing recordings. [Mac-only, no phone needed] Payoff: glitches stop reaching the UI. Risk: false holds when the index really straightens.
3. E1 format audit plus logging `hardwareCost` and `systemPressureCost`. [needs phone] Payoff: one day settles LiDAR for good. Risk: none.
4. Looming-based axial velocity for throws. [Mac-only, no phone needed] Payoff: likely cuts the 20° throw error. Risk: hand rotation also looks like looming.
5. Template PnP depth on recordings, ground truth from a card or ruler. [Mac-only to prototype; needs phone for truth] Payoff: 7-30% bias down to an estimated 2-5%. Risk: unproven, and occluded landmarks corrupt the fit.
6. Spatial audio with manual listener rotation, a hum that follows the hand, and a closing tone. [needs AirPods] First measure rate, jitter and 10-minute yaw drift. Risk: 126 ms latency; the mic-selection trap.
7. Synced iPhone + MacBook capture with cued pinch/hover sessions. [needs phone] Payoff: unlocks 8 and the student network. Risk: sync drift; the lid angle limits the Mac view.
8. Crop contact classifier, plus an A/B of the 1x lens (about 2× the pixels). [needs phone] Payoff: the only real fix for the 1 cm false pinch. Risk: the gap along the line of sight, palm-up, the Neural Engine/thermal budget at 240 fps.

**D. Check before building on these**
- Entitlement `com.apple.developer.coremotion.head-pose`: its existence and grant policy come from READMEs and PRs only.
- `PHASEListener.automaticHeadTrackingFlags` and macOS 15+ gating: sourced from a third-party GitHub issue.
- "Microphone kills head motion": a single pull request.
- Cyberpunk 2077 head-tracked audio, WWDC26 session 356.
- "AirPods 5" in a quoted Apple guide line.
- `AVCaptureEventInteraction` stem clicks on iOS 26.
- EgoTouch's arXiv 2509.01786 (a 2025 ID for a UIST 2024 paper) and its 0.75 ms on iPhone 12 Pro.
- arXiv IDs with five-digit numbers above about 30000 (2609.34817, 2611.36203) look malformed. Also check STIER and EgoForce.
- The "2026 Pro: multi-cam ≤1920×1440@60" figure comes from a vendor blog.
- LiDAR "native about 32×24", "576 points", "8×14 pattern": forum posts and teardowns.
- Markov & Babenko iPhone 17 Pro precision data: an abstract only.
- All "expected accuracy", GPU-hour and latency targets (2-5% PnP, 20-25 ms contact event, student under 4.17 ms for two hands) are the authors' arithmetic.
- SAM 3D Body / MHR "commercial" licences, from secondary sources.
- The Meshcapade acquisition by Epic Games.
- Patent assignees (Google Patents records).
- "Eyes on Many" 30-50 ms Quest pinch latency (arXiv 2602.12406).

## Product and feel: the design playbook, driving macOS, demo ideas, who wants it

**A. Findings that change what we build**

*Design Playbook*
1. **Click lands off target (the "Heisenberg effect").** The act of pinching moves the pointer, and published studies blame it for 30–82% of selection errors (Wolf et al., CHI 2020). Our pointer runs from `pinchPoint`, the midpoint of thumb tip and index tip (`HandInteraction.swift:35`), so this hits us at full strength. Fix: drive the pointer from the index knuckle plus an offset (Apple patent US 2024/0402826). When a pinch starts, freeze the pointer and place the click where it was before the fingers began to close. A small dead zone decides tap versus drag; shrink it at rest and keep it above our 0.5–2 px sway.
2. **Meta's published pinch numbers.** Starts at 1.6 cm. Releases at the smallest gap seen plus 2 cm, and always above 3 cm. Sliding the fingertip along the thumb never releases. Target stickiness: 10° to enter after a 100 ms dwell, 20° to leave. Hover: 5 cm to enter, 8 cm to leave.
3. **Telling a real pinch from a near-pinch.** No distance threshold separates a 1 cm idle gap from a quick pinch. A real pinch closes fast and then sits flat at its minimum; an idle hand drifts slowly.
4. **Sound is the main confirmation when there is no touch.** Play it at contact, not at release, with a separate release sound and slight random pitch/volume. Play it from the iPhone speaker under the hand. Show a pinch-progress cue on the cursor before contact.
5. **Throws.** Take the release velocity from a window that ends before the fingers start to open. That fits our 20° throw error. For momentum, decay 0.998/ms and project rest = position + (v/1000)·d/(1−d).

*Driving macOS*
1. **Posting events needs only the PostEvent permission, not full Accessibility** (Apple DTS). It is reportedly moving to a "System & App Protection Override" pane in the 27.3 betas, where `CGEventPost` drops events silently. Add a check that listens for our own posted events and alerts when they stop arriving.
2. **Post from a dedicated high-priority thread, one move per display frame**, at `kCGHIDEventTap` (we already use that tap). Median cost is 0.008–0.017 ms, but 22 ms when WindowServer is busy.
3. **Scroll needs phases.** `CGEventCreateScrollWheelEvent2` with field 88 (continuous) and 99/123 (finger phase and momentum phase). We must generate the momentum ourselves: 0.96 per 1/60 s tick, stop below 0.3 pt.
4. **Pinch-zoom, rotate and Spaces swipes use private event types 29/30.** Mac Mouse Fix's version broke on macOS 27 and had to move the data into an attached `IOHIDEvent`. Keep a shortcut fallback for each.
5. **The system cursor beats any overlay.** A windowed `CAMetalDisplayLink` adds a 41.5–49.8 ms lead; drawing on demand measured 13.6 ms. Draw affordances on demand.

*Wild Demos*
1. **Hand in water:** MLS-MPM fluid (Metal) with 2×(21 spheres + 20 capsules, r = 8 mm) as colliders. The prior art is a 65K-particle Vision Pro prototype (DELUGE) at about 71 ms because it simulated remotely; ours runs locally.
2. **Instruments.** Continuous sound tolerates 20–30 ms of delay (theremin study); drums need ≤10 ms with ≤1 ms jitter, so fire hits at the predicted lowest point. AirPods add 126–144 ms, so they cannot be used for playing.
3. **Constraints.** LiDAR looks at the ceiling and runs at 30/60 Hz. Macs have no UWB chip. The lid-angle sensor is readable without root; the 800 Hz IMU needs root. Both are undocumented IOKit.
4. **Our 240 Hz beats Vision Pro's 90 Hz developer hand data**, a real talking point.

*Market*
1. **The pointer is the weakest product.** Mid-air pointing reaches 2.6–2.8 bits/s against about 4.2 for a mouse, with about 3× the errors. Leap Motion died on it.
2. **The only paying market is music.** ROLI Airwave sells for $299 at 90 fps; ROLI bought Ultraleap.
3. **The best lab evidence for hands is two-handed 3D manipulation.**
4. **MIDI and OSC need no permission, so they could go through the Mac App Store** (the report's inference). A system-wide pointer cannot.
5. **Launch video:** open with something only hands can do, never a cursor on a small button. An open-source Mac app is already called "AirControl" (a name clash).

**B. Feel rules we are probably breaking**

1. **Pointer anchor.** Move it from the thumb–index midpoint to the index knuckle (MCP) plus an offset. Add the freeze and pre-pinch click position from A1. Retune the precision gain after the change.
2. **Pinch release is a fixed 0.32.** Make it relative: smallest gap seen + about 0.38 hand sizes (2 cm), hard release at about 0.57 (3 cm). These use the 1 cm ≈ 0.19 hand-size conversion. Add the fast-close-then-plateau test before starting a pinch.
3. **Read-ahead up to 50 ms is probably too long.** The 1€ filter paper leaves 10–20 ms for filtering. Test 15–25 ms. This is my inference.
4. **Occlusion.** Hold the pinch through gaps of 150–250 ms with the pointer frozen. If tracking does not come back, cancel the drag rather than committing it.
5. **Throws.** Take velocity from a window that ends about 1 frame before the fingers start to open.
6. **Palm-up menu.** Let the flip itself open the menu and commit on flip-back or dwell. Never ask for a pinch while the hand is flipped, since palm-up pinches are mostly missed.
7. **Sound.** Add a press click and a separate release click on every pinch, with ±small random pitch. Sending them to the phone is a later step.
8. **Typing and confidence.** Ignore hand input for about 300 ms after each keystroke. Fade the hand glyph and freeze the pointer when confidence is low.
9. **The pointer driver does not need full Accessibility.** Ask for PostEvent (`CGRequestPostEventAccess`). Note that the preflight answer is cached for the life of the process.

**C. Ranked ideas** (★ = build first)

1. ★ **Hand-in-water MLS-MPM fluid** [Mac-only]. It grows out of the particle field we already have, and water flowing between fingers is the "how?" moment. Risk: depth wobble of 7–30% makes contact feel mushy, so confine the water to a thin slab.
2. ★ **Air MIDI / theremin over a CoreMIDI virtual source** [build on recorded takes; playing needs the live phone]. 240 fps against Airwave's 90 fps, a proven paying market, and no permission needed. Risk: Wi-Fi jitter, so default to the cable and wired headphones.
3. ★ **Hand shadow from a top light, plus a reach-in window with the head from the FaceTime camera** [Mac-only]. The shadow hides the depth error, and it extends the head-coupled prototype and Stage3D. Risk: webcam head lag at 30–60 Hz.
4. **Two-hand 3D viewer with clutch, for USDZ** [Mac-only]. Strongest lab backing, and it extends the gallery. Risk: absolute depth drift, so use relative motion.
5. **Knock-to-commit (IMU) + lid-angle dial** [Mac-only]. Nobody knows the laptop has these sensors. Risk: root, undocumented IOKit, no base M1.
6. **Phase-correct scroll with our own momentum** [Mac-only to build; needs the live phone to judge feel]. Native rubber-banding and swipe-back. Risk: momentum tuning.
7. **Grab the window under my hand** (AX + `CGWindowList`) [needs live phone]. Risk: Chromium stalls (toggle `AXEnhancedUserInterface`), windows that cannot be moved.
8. **Say-a-gesture** (an LLM turns words into a JSON state machine over finger states) [Mac-only]. Risk: predicates that depend on fingertip contact.
9. **Predictive air drums** [needs live phone]. Risk: the 1 ms jitter target.
10. **Pinch-zoom of Maps through the private gesture events** [needs live phone]. Risk: breaks with OS updates.

[needs AirPods]: nothing in these four reports. They rule AirPods out for anything timed.

**D. Check before building**

- 27.3 PostEvent pane move and silent drops: beta reports only.
- macOS 27 gestures needing an attached `IOHIDEvent`, and `SLEventSetIOHIDEvent`: private, community-sourced.
- Vibepollo's virtual HID touchscreen and its development-only entitlement: the accounts conflict.
- TN3212 and the "PROLED XDR" touch MacBook announced 2026-10-28: verify they exist.
- The `CAMetalDisplayLink` 41.5–49.8 ms lead: single community repos. Our FrameClock uses `NSView.displayLink`, not `CAMetalDisplayLink`, so measure ours.
- DELUGE (arXiv 2609.19750) and Zhou et al. (arXiv 2602.01061): confirm the papers and their figures.
- IMU at "800 Hz" and lid angle without root: test on our MacBook model.
- fasthamer at about 30 FPS on the Neural Engine; WebGPU particle counts.
- Momentum constants (0.96/tick, 1.5–2.5 s trackpad coast) come from a GitHub issue.
- Mac audio output about 19.8 ms; AirPods figures are 2019/2022 models.
- "MIDI/OSC apps pass Mac App Store review" and "a global `NSCursor` change needs private API": both labelled inference in the reports.
- Apple's patent gives no dead-zone sizes, and no source gives click-sound frequencies or durations. Those values are ours to choose.
- Leap and Ultraleap revenue and units: secondary sources that conflict.
- Claim that no prior system puts a phone flat under the hands: based on limited searching; do a patent search first.

## Heat: keeping the phone at nominal or fair for an hour (ninth report, 2026-12-08 evening)

Report: `Air Control_ cómo mantener el iPhone en nominal_fair durante una hora a 240 fps.md` (prompt 09). Read by
the technical owner. Desk research like the others: its power figures come from Macs and old phones, and it says
so. What it reasons from is ledger L-2: "serious" in under 7 minutes, 5 % of battery in 700 s (its estimate:
3.3 to 4.4 W).

**A. What changes what we do**

- Nobody has published a phone holding 240 fps capture, two models per frame and 240 packets a second for an
  hour. The one lever Apple documents as always helping is the capture frame rate; within one format
  (`activeVideoMinFrameDuration`) the change is immediate, while changing `activeFormat` is a long
  reconfiguration. So: one 240 fps format, run slower when nothing needs 240.
- Already switchable in our stream, no phone build needed: `preview=0` (JPEG previews off) and `fill=4` (the
  detector looks for a second hand every 4th frame: ledger D-1 measured it on 24 % of frames instead of 75 %,
  at the cost of slower recovery of the second hand after a crossing in room light).
- Needs a phone build: a black screen at minimum brightness (the screen faces the desk); 30 fps while no hand
  is in view and 240 when one is; later 120 for a slow hand away from a pinch; stepping down from "fair" on
  `systemPressureState` instead of waiting for "serious".
- Physical, free: no case, no MagSafe, not charging if it can be avoided, air under the phone.

**B. Not possible or not worth it, by the report**

- Lowering frames near a pinch: that is exactly where we confuse a touch with a 1 cm gap.
- Batching two frames per packet to rest the radio: at 120 packets a second it still never sleeps.
- A lighter landmark model before the other levers are used up.

**C. Check before building**

- Whether the 240 fps format has video HDR switched on by default (`isVideoHDRSupported`): where it applies it
  doubles the sensor's real rate.
- What a hand entering at 30 fps costs: one or two frames (33 to 66 ms) plus the detector.
- USB instead of Wi-Fi: unknown either way (the cable also charges, and charging heats).
- Low Power Mode: may cool it and may drop frames. Measure, last.

**D. Order, one variable per session against L-2**, with the per-second thermal log the stream already writes:
(1) `preview=0`; (2) `fill=4`; (3) a phone build with the black screen and 30 fps without a hand.

