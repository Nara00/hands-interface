# Air Control: Detecting Real Thumb–Index Contact From Below at 240 fps

**Bottom line:** On this hardware, the only signal that can reliably tell real contact from a 1 cm gap is the image pixels around the fingertips, not landmark geometry, sound, or depth. Build a small fingertip-crop contact classifier (EgoTouch-style), fused with a short causal temporal model and trained on labels you produce yourself. Published RGB-only touch detectors reach about 96% true positives at about 5% false positives.\[1\] Done well, this should give a contact decision within one or two 240 fps frames (4–8 ms) on top of your 12 ms pipeline, which would beat the 30–50 ms measured for Meta Quest pinch detection. Active ultrasound, LiDAR, TrueDepth and passive microphones cannot settle "touching vs. 1–5 mm apart" on this hardware.

## TL;DR
- **What works:** an appearance-based crop classifier (gap or silhouette, skin deformation, shading) plus a causal sequence model with hysteresis and occlusion locking. EgoTouch (CMU, UIST 2024) reports 96.4% true positives at 5.6% false positives for RGB-only finger-on-skin touch.\[2\] TouchInsight (Meta/ETH, UIST 2024) reports F1 = 0.99 for touch events from hand-pose sequences. Your landmarks alone cannot do this: your own numbers show contact and a 1 cm gap give the same landmark distance.
- **What doesn't work here:** LiDAR (256×192 interpolated from about 576 laser points; 30 fps maximum through AVFoundation)\[3\]\[4\] and TrueDepth (it faces the desk in your setup) cannot resolve a 5 mm gap. No paper shows a single ordinary microphone hearing a bare finger-to-finger pinch at 20–40 cm. Ultrasonic tracking (LLAP: 3.5 mm, under 15 ms) can measure when the fingers stop moving, but not whether they touch.\[5\]
- **What to build first:** (1) a self-labeling pipeline for your 240 fps footage, (2) the crop classifier, (3) temporal fusion with intent gating. No public dataset has frame-accurate thumb–index contact labels at high frame rates, so data is the critical path.

## Key Findings

### 1. Why your current signal fails, and what the fix has to measure
- Your numbers settle it. A real quick pinch gives a landmark distance of 0.15–0.20 hand sizes; a 1 cm gap gives 0.17–0.21. The landmark model's fingertip points sit near the nail tips, not the pads, and are regressed with errors similar in size to the gap. No threshold on these numbers can separate the two states. *(Inference from your measurements.)*
- Commercial stacks mostly don't detect true contact either. Ultraleap's `PinchDetector` enters a pinch at 0.025 m fingertip distance and leaves at 0.03 m (documented defaults).\[6\] MRTK's Ultraleap integration uses 0.02 m to enter and 0.05 m to exit.\[7\] These are hysteresis thresholds on distance, firing before contact. The "feel" comes from latency, hysteresis and intent filtering, not from sensing contact.
- Apple's patents separate **touch** from **pinch**. "Pinch recognition and rejection" (US 2024/0331447) says the hand-tracking network may output touch data: "a machine learning model may be trained to predict whether a thumb pad and index finger are in contact". It defines touch as "contact between two surfaces regardless of intent" and pinch as a touch "performed with the intent of producing a corresponding input action". The same filing describes "locking" the gesture state when the hand is occluded, so that the pre-occlusion state is used.\[8\] Apple has not published accuracy or latency numbers for Vision Pro's pinch. What is documented is that hand poses reach apps at 90 Hz since visionOS 2 (up from 30 Hz), and that visionOS 26 samples the sensors at 90 Hz.\[9\]\[10\]
- Apple's patent "Speed adapted touch detection" (US 12,189,888 B1, granted 2025-01-07; inventors include Lejing Wang and Nicolai Georg) describes regressing a **hover distance** between thumb and index from a depth-image patch around each fingertip. It then applies separate "make touch" and "break touch" thresholds that adapt to speed. This is the patent-literature form of "classify the fingertip patch, not the landmark distance."
- Qingdao Pico Technology's pinch-detection patent (US 11,776,322 B2, granted 2023-10-03) adds a 2D **contour** test: it declares a pinch when "the contour feature distance is greater than the Euclidean distance" between fingertip points *and* the 3D distance is below a threshold. In other words, it checks the silhouette between the fingers, not just the keypoints.

### 2. Measured performance of comparable systems
- **Meta Quest:** end-to-end pinch latency was 30–50 ms from the first frame showing physical thumb–index contact to the system response. This was measured with ≥240 fps video in "Eyes on Many" (arXiv 2602.12406), using Meta's Hand Pose Detection SDK.\[11\] Meta's UmeTrack (SIGGRAPH Asia 2022) raised distance-threshold pinch detection to 97.3% precision and 97.3% recall by adding a pinch loss when training the pose network.\[12\] STMG (Meta, CHI 2024) reached F1 95.5 for pinch start and 96.5 for pinch end on a 20-user test set. It defines pinch start as "the frame when the fingertips first touch".\[13\]\[14\]
- **EgoTouch (Mollyn & Harrison, CMU, UIST 2024):** RGB camera, finger-to-skin touch. 96.4% true positives and 5.6% false positives; 97.6% / 2.6% after correcting ground-truth sync.\[15\] Training labels came from a small force-sensing resistor overlaid with copper foil for capacitive touch sensing (MPR121 chip), taped under the finger out of the camera's view; sync offsets reached up to ±133 ms (±4 frames at 30 FPS). The model learned shadow and skin-deformation cues "without human annotation". This is the closest published analogue to your problem, though the touch is finger-to-palm, not pad-to-pad.
- **TouchInsight (Streli et al., Meta/ETH, UIST 2024):** pose-sequence-only touch detection on surfaces with Quest 3 hand tracking at 30 Hz. F1 = 0.99 for events, 6.3 mm location error, and under 3 ms mean timing error relative to a deliberate 2-frame (about 67 ms) delay. It uses an 8-layer TransformerXL over a 41-frame context. Training used **385 participants** with OptiTrack and a Sensel Morph touchpad as ground truth.\[16\]
- **PressureVision++** (RGB, desk camera, fingertip-to-surface contact): 89.3% accuracy, as cited by EgoTouch, which also notes it has an inference time of 67 ms on an NVIDIA Titan V GPU.
- **FingerInput** (MPI, body-worn depth camera): 91% across 8 thumb-to-finger gesture classes, with automatic ground-truth annotation of touch.\[17\]
- **SurfaceXR** (smartwatch IMU plus egocentric pose): 47 ms median contact-onset latency and 170 ms offset latency.\[18\] This shows how hard lift-off is without a contact sensor.

### 3. Pixel budget at your geometry *(inference: our arithmetic)*
- 0.5x camera (≈13 mm-equivalent, ≈108° horizontal) at 1920 px: about **0.29 mm/px at 20 cm, 0.43 mm/px at 30 cm, 0.65 mm/px at 45 cm**. A 5 mm gap is 8–17 px; a 1 mm gap is 1.5–3.5 px.
- 1x camera (≈24 mm-equivalent, ≈74° horizontal): about 0.23 mm/px at 30 cm, roughly twice the resolution, but it covers only about 45 cm of width at 30 cm. It is worth an A/B test if both hands fit.
- From below with ceiling light, the hand is backlit. The gap between the pads is often a **bright sliver against a dark silhouette**, which is the easiest cue a small CNN can learn. It disappears when the gap lies along the camera's line of sight. That is where shading and deformation cues (EgoTouch) and temporal context have to carry the decision.
- For palm-up pinches (back of hand to the camera), the pads are hidden. The remaining cues are the closed thumb–index **ring hole** in the silhouette (light through the "O" only exists when the loop is closed) and dorsal skin/nail changes. Expect lower accuracy there. Plan a separate class or reduced confidence.

### 4. Closing-speed profile and optical flow
- In the motor-control literature, grasp contact is segmented with heuristics like "aperture decreasing" plus "aperture decelerating" (marker-based mocap).\[19\]\[20\] Nobody reports a bare-hand camera system that separates touch from near-touch on kinematics alone.
- *Inference:* a collision is an impulsive velocity drop, a step within one or two 4.2 ms frames, plus a small rebound or tissue compression. A voluntary stop 1 cm short is a smooth, minimum-jerk deceleration over tens of milliseconds. At 240 Hz the two should differ in jerk. Your still-hand jitter is mostly 1–4 Hz sway, far below the band of interest, so a high-pass on the closing velocity keeps the cue. Use it as a feature for the temporal model, not as a standalone detector. Slow, gentle pinches have no impulse.
- Optical flow at the fingertips is a cheaper way to read the same thing (flow inside the crop goes to zero for both fingers at once, then they move as one rigid unit). We found no published numbers for it as a contact detector.

### 5. Other sensors you own
- **LiDAR:** ARKit `sceneDepth` is 256×192 at 60 Hz.\[21\] A developer-forum answer (community, not Apple) says it is interpolated from 576 laser points.\[3\] A peer-reviewed characterisation (iPhone 13 Pro) found the depth map really updates at **15 Hz**, with an optimal range of **0.30–2.00 m**.\[22\] AVFoundation's `builtInLiDARDepthCamera` streams at most 320×240 at **30 fps** (WWDC22 session 110429; Apple DTS reply).\[4\]\[23\]\[24\] It cannot resolve a 5 mm gap between fingertips at 20–45 cm. An ARKit session would also compete with your 240 fps capture. **Not feasible.**
- **TrueDepth:** 640×480 structured light with a minimum range of about 15 cm,\[25\] but in your setup (rear cameras up) it faces the desk. **Not usable** without flipping the phone, which would lose the 240 fps rear camera.
- **Passive microphones:** we found no primary measurement of the sound level of a bare thumb–index tap picked up by an air microphone at 10–50 cm. The systems that detect finger-on-finger contact acoustically all needed help: SoundBubble (CHI 2026) used a 16-channel array with beamforming guided by hand tracking (94.7% TP / 6.8% FP). A single microphone produced "nearly triple" the false positives, and skin was its worst surface.\[26\]\[27\] AO-Finger (CHI 2023) used a modified skin-contact microphone and notes that pinch gives "lower pitch sound signals… due to the 'soft' contact".\[28\]\[29\] FingerBar (CHI 2026) hears thumb–index **friction** (12–22 kHz) from an earbud microphone within 20–30 cm, but that is rubbing, not tapping.\[30\]\[31\] **Conclusion:** not viable as a product signal. At best it is an offline label aid in a quiet room with deliberately crisp pinches, and that is unproven.
- **Active ultrasound (iPhone speaker and microphones):** LLAP (MobiCom 2016) measured 3.5 mm 1D and 4.57 mm 2D tracking error with under 15 ms latency on phones, including an iOS implementation.\[5\]\[32\] FingerIO measured 8 mm.\[33\]\[34\] Strata (MobiSys 2017) measured 0.3 cm distance error and 1.0 cm median 2D error, with position updates every 12.5 ms (from its patent).\[35\] These systems track one dominant reflector's path-length change. They can time the **moment the closing motion stops**, but a stop at contact and a stop 2 mm short reflect the same. With the phone face-down, the speakers are muffled against the desk, and the second hand and the desk add multipath. *Inference:* marginal value as a timing feature at best. iOS audio I/O buffers can go down to about 5 ms on iPhone 15 Pro and later (developer reports),\[36\] so latency isn't the blocker; physics is. AirPods add about 160 ms or more of output latency, so they are unusable for timing.\[37\]
- **IMU, magnetometer, barometer, UWB, trackpad:** none can sense mid-air finger contact. The trackpad is useful only for labeling (below).

### 6. Data
- **No public dataset with frame-accurate thumb–index (mid-air) contact labels at ≥240 fps was found.** The closest are:
  - STMG (Meta): pinch start and end defined at the touch frame; no public release found.\[14\]
  - EgoPressure (CVPR 2025): 21 participants, 31 gestures, 5 h, including "pinch thumb-down no-contact" variants, but the contact is hand-to-surface with pressure ground truth at 30 Hz.\[38\]\[39\]
  - PressureVision++ / ContactLabelDB: 51 participants, hand-to-surface.\[40\]
  - OMG-Bench: 18 participants, 13,948 micro-gesture instances including tap, pinch and release, but skeleton only at 30 FPS.\[41\]
  - µDPad: 66 participants, 25 h of wrist IMU and PPG data, about 3,300–3,400 pinch close/open samples.\[42\] These are wrist-sensor labels, not video.
- **Cheap self-labeling, ranked by fidelity per effort:**
  1. *Offline non-causal teacher on your own 240 fps video.* An annotator, or later a bidirectional model, sees the future: a held pinch, the separation, and the gap sliver from neighbouring frames. That makes contact far easier to label than in real time. A causal student is then trained on the teacher's labels. This fully meets your hardware constraints.
  2. *Second view from the MacBook camera* (side or front, 30–60 fps). It gives the contact *state* clearly when the gap is visible from the side. Onset can be refined to the exact 240 fps frame using the closing kinematics from the iPhone view. Sync with a visible-and-audible clap or a screen flash.
  3. *Electrical ground truth (label sessions only; this breaks your "no extra hardware" rule):* thin conductive tape on the thumb and index pads, wired to the MacBook's 3.5 mm headset jack. Output a tone and read the microphone input; the circuit closes only on pad contact. Sample-accurate (≤1 ms) labels, as EgoTouch did with its hidden touch sensor.\[1\] The tape changes appearance, so use these sessions to calibrate onset timing, not as the training images.
  4. *Audio impulse from the Mac or iPhone microphones:* unproven at this distance for soft pinches (see §5). Treat as a weak supplementary label.
- **How much data** *(inference, scaled from the references)*: EgoTouch recruited 15 participants and evaluated with leave-one-participant-out cross-validation; STMG's test set alone had 20 users. TouchInsight used 385, but for ten-finger typing.\[16\] For a binary contact decision, start with **15–25 people × about 300 pinches plus 300 deliberate near-misses (1–10 mm) each**, across both palm orientations, lighting conditions and skin tones. Hard negatives (near-misses and occluded index) matter more than volume.

### 7. Temporal models
- TouchInsight shows that a causal sequence model over pose features can time events precisely and reach F1 0.99. It does this partly by **deliberately waiting 2 frames**: at 30 Hz that costs 67 ms,\[16\] but at 240 Hz the same 2-frame delay costs only 8.3 ms. That is the key advantage of your 240 fps stream.
- Recommended form *(inference)*: a causal 1D-TCN or GRU, around 100–300 k parameters, over a 100–200 ms window. Inputs per frame: the crop-classifier logit and embedding, normalised thumb/index landmarks, high-passed closing velocity and jerk, and an occlusion/confidence flag. Train it with a CTC-style loss plus a fixed-offset loss (TouchInsight's recipe). Then add hysteresis and Apple-style **occlusion locking**, so the 25–800 ms "index drawn straight" glitch freezes the last confident state instead of releasing it.

## Comparison table

| Method | Evidence (documented) | Expected accuracy here (inference unless noted) | Added latency | Compute on iPhone @240 fps | Data needed |
|---|---|---|---|---|---|
| Landmark distance threshold (current) | Ultraleap 2.5/3.0 cm, MRTK 2/5 cm hysteresis; UmeTrack 97.3% P/R with pinch-aware training (multi-view) | Cannot separate contact from a 1 cm gap (your measurement) | 0 | Already running | None |
| **Fingertip-crop contact CNN** (gap sliver, shading, deformation) | EgoTouch 96.4% TP / 5.6% FP (RGB, skin); PressureVision++ 89.3% (surfaces) | ~93–97% frame accuracy palm-down; lower palm-up | ~0.75 ms (EgoTouch's 3.8M-param FastViT-T8 on 100×100 patches, Core ML, iPhone 12 Pro) | 2 crops of ~96×96, MobileNet-class (~10–30 MFLOPs each), ≈5–15 GFLOP/s, small for the Neural Engine | 15–25 users, ~10–15 k labeled events incl. near-misses |
| Closing-speed / jerk profile | Mocap grasp segmentation uses deceleration heuristics; no bare-hand camera numbers found | Weak alone; useful feature for fast pinches | 1–2 frames (4–8 ms) | Negligible | Same labels |
| Optical flow in fingertip crop | No published contact-detection numbers found | Supporting feature only | 0–1 frame | Low (Vision optical flow on small crops) | Same labels |
| **Causal temporal fusion** (TCN/GRU plus hysteresis plus occlusion lock) | TouchInsight F1 0.99, <3 ms timing error at a fixed 2-frame offset; STMG F1 95.5/96.5 pinch start/end; Apple patent occlusion locking | Removes flicker and occlusion drops; +2–4 points over the crop CNN | 1–2 frames lookahead (4–8 ms) | <0.5 ms | Same labels plus sequences |
| Active ultrasound (LLAP/Strata) | LLAP 3.5 mm 1D, <15 ms; Strata 1.0 cm 2D, 12.5 ms updates | Times motion stop; cannot tell touch from a 2 mm gap | ~5–15 ms | Low CPU (LLAP: 512-sample segments, <3% CPU on iOS) but speaker muffled face-down | Calibration per desk |
| Passive microphones | No single-microphone finger-to-finger detection found; SoundBubble needed 16 microphones | Not viable as a product signal | — | — | — |
| LiDAR | 256×192 from ~576 points; 15 Hz effective; 30 fps AVFoundation | **Infeasible** for a 5 mm gap | ≥33 ms | Conflicts with 240 fps capture | — |
| TrueDepth | 640×480, min ~15 cm | **Infeasible** (faces desk) | — | — | — |

## Recommendations: ranked shortlist

1. **Self-labeling pipeline** (240 fps capture, Mac second view, offline teacher; optional jack-wired pad electrodes for timing calibration only).
   - *Effect:* turns every later choice into a measured TP/FP rate and onset error.
   - *Effort:* about 1–2 weeks.
   - *Main risk:* label onset error. Calibrate the teacher against a few electrode sessions so you know it is within one frame.
2. **Fingertip-crop contact classifier.** Crops sized from the 2D hand box, not from your palm-size depth, which drifts 7–30%.
   - *Effect:* the only component that directly fixes the 1 cm false pinch. Expect EgoTouch-class performance palm-down (around 95% TP at a few percent FP), lower palm-up.
   - *Effort:* 2–4 weeks including data collection.
   - *Main risk:* the gap aligned with the viewing axis, plus lighting changes (desk lamp vs. ceiling). Mitigate with hard-negative mining and an A/B test of the 1x camera for twice the pixels.
3. **Causal temporal fusion plus hysteresis plus occlusion lock.**
   - *Effect:* stable make/break events with 4–8 ms added latency; absorbs the 25–800 ms landmark glitch.
   - *Effort:* 1–2 weeks once labels exist.
   - *Main risk:* the lookahead–accuracy trade-off. Tune the offset per event type: allow faster make, slower break.
4. **Intent gating (Apple's touch-vs-pinch split).** Report *touch* from the classifier, but emit *pinch* only when hand pose and context say it is deliberate: hand raised into the interaction zone, pointer stable, not mid-throw.
   - *Effect:* cuts false clicks from incidental contact.
   - *Effort:* days.
   - *Main risk:* added perceived lag if the gating needs future frames.
5. **Kinematic jerk and fingertip-flow features.**
   - *Effect:* small gains on fast pinches and when the gap is hidden.
   - *Effort:* days.
   - *Main risk:* none significant; keep them as features only.
6. **Do not build** passive-microphone, LiDAR or TrueDepth contact detection. Park active ultrasound unless items 2–3 plateau, and test it only as a motion-stop timing feature.

**Target to aim for:** contact-to-event ≈ 12 ms capture/inference + ~1 ms classifier (EgoTouch: 0.75 ms on iPhone 12 Pro) + 4–8 ms temporal lookahead + transport and Mac handling, i.e. about 20–25 ms. That is under the 30–50 ms measured for Quest pinches. *(Inference; measure it with the same 240 fps video method.)*

## Caveats
- EgoTouch measures finger-on-skin touch from a head-mounted view, and TouchInsight measures finger-on-surface touch. Neither measures pad-to-pad pinch from below, so their numbers are analogues, not predictions.
- Apple publishes no Vision Pro pinch accuracy or latency. Statements about how Apple decides pinches come from patent filings, which describe possible embodiments, not shipped behaviour.
- Assignees for US 12,189,888 (Apple Inc.) and US 11,776,322 (Qingdao Pico Technology) come from Google Patents records, not from the patent PDFs we read.
- The LiDAR "576 points" figure comes from a developer-forum community answer and secondary papers, not from Apple documentation.
- The ≈5 ms iOS audio buffer figure comes from developer reports, not Apple documentation.
- Strata's operating range and any sound-level measurement for a bare finger tap could not be found.
- The pixel-scale, compute and latency estimates are our arithmetic and must be measured on your device.

## Sources

1. [CMU's EgoTouch Creates Simple Interfaces for Virtual and Augmented Reality - News - Carnegie Mellon University](https://news.pantheon.cmu.edu/stories/archives/2024/november/cmus-egotouch-creates-simple-interfaces-for-virtual-and-augmented-reality)
2. [EgoTouch: On-Body Touch Input Using AR/VR Headset Cameras](https://arxiv.org/pdf/2509.01786)
3. [Technical Inquiry regarding iPhone LiDAR Specifications and ARKit Data Integrity](https://developer.apple.com/forums/thread/812600)
4. [LiDAR (AVFoundation) gives low fra…](https://developer.apple.com/forums/thread/712943)
5. [Device-Free Gesture Tracking Using Acoustic Signals Wei Wang† Alex X. Liu†‡](https://dl.acm.org/doi/pdf/10.1145/2973750.2973764)
6. [Pinch Detector - Ultraleap documentation](https://docs.ultraleap.com/xr-and-tabletop/xr/unity/plugin/features/pinch-detector.html)
7. [Using Leap Motion and Ultraleap - MRTK 2](https://learn.microsoft.com/en-us/windows/mixed-reality/mrtk-unity/mrtk2/supported-devices/leap-motion-mrtk?view=mrtkunity-2022-05)
8. [Apple Patent | Pinch recognition and rejection - Nweon Patent](https://patent.nweon.com/38246)
9. [visionOS 2 Is Out Now, Bringing Significant Improvements To Apple Vision Pro](https://www.uploadvr.com/vision-os-2-out-now-apple-vision-pro/)
10. [visionOS 26 To Bring PS VR2 Controllers, Photorealistic Personas, Spatial Scenes & More](https://www.uploadvr.com/visionos-26-announced-apple-vision-pro-wwdc25/)
11. [Eyes on Many: Evaluating Gaze, Hand, and Voice for Multi-Object Selection in Extended Reality](https://arxiv.org/pdf/2602.12406)
12. [UmeTrack: Unified multi-view end-to-end hand tracking for VR](https://arxiv.org/pdf/2211.00099)
13. [STMG: A Machine Learning Microgesture Recognition System for Supporting Thumb-Based VR/AR Input](https://dl.acm.org/doi/10.1145/3613904.3642702)
14. [STMG: A Machine Learning Microgesture Recognition System for Supporting Thumb-Based VR/AR Input](https://dl.acm.org/doi/fullHtml/10.1145/3613904.3642702)
15. [EgoTouch: On-Body Touch Input Using AR/VR Headset Cameras](https://dl.acm.org/doi/fullHtml/10.1145/3654777.3676455)
16. <https://arxiv.org/pdf/2410.05940>
17. [FingerInput: Capturing Expressive Single-Hand Thumb-to-Finger Microgestures](https://pure.mpg.de/rest/items/item_3012707_3/component/file_3325500/content)
18. [SurfaceXR: Fusing Smartwatch IMUs and Egocentric Hand Pose for Seamless Surface Interactions](https://arxiv.org/pdf/2603.19529)
19. [Effects of material properties and object orientation on precision grip kinematics - PMC](https://pmc.ncbi.nlm.nih.gov/articles/PMC4923101/)
20. [Natural Grasping is not Precision Grip](https://unire.unige.it/bitstream/handle/123456789/6142/tesi24633482.pdf?sequence=1)
21. [Turning an iPhone into a LiDAR, IMU and GPS Sensor - DEV Community](https://dev.to/aharshit123456/turning-an-iphone-into-a-lidar-imu-and-gps-sensor-5cfi)
22. [Characterization of the iPhone LiDAR-Based Sensing System for Vibration Measurement and Modal Analysis - PMC](https://pmc.ncbi.nlm.nih.gov/articles/PMC10537187/)
23. [View in English](https://developer.apple.com/videos/play/wwdc2022-110429)
24. [Discover advancements in iOS camera capture: Depth, focus, and multitasking - WWDC22 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2022/110429/)
25. [Which Scanner is Best? TrueDepth vs LiDAR vs Structure Sensor 3 - Structure](https://structure.io/blog/which-scanner-is-best-truedepth-vs-lidar-vs-structure-sensor-3-/)
26. [SoundBubble: Finger-Bound Virtual Microphone using Headset/Glasses Beamforming](https://dl.acm.org/doi/full/10.1145/3772318.3791589)
27. [SoundBubble: Finger-Bound Virtual Microphone using Headset/Glasses Beamforming](https://doi.org/10.1145/3772318.3791589)
28. [AO-Finger: Hands-free Fine-grained Finger Gesture Recognition via Acoustic-Optic Sensor Fusing](https://dl.acm.org/doi/10.1145/3544548.3581264)
29. [AO-Finger: Hands-free Fine-grained Finger Gesture Recognition via Acoustic-Optic Sensor Fusing](https://chenhanxu.github.io/publication/chi_23/paper.pdf)
30. [Novel Interaction Systems for Wearable Devices Using Acoustic Sensing](https://www.intechopen.com/online-first/1254316)
31. [FingerBar: A Mid-Air Touch Bar Interface for Earphones Using Finger-Generated Acoustics](https://dl.acm.org/doi/full/10.1145/3772318.3790462)
32. [LLAP](https://kandi.openweaver.com/c++/Samsonsjarkal/LLAP)
33. [AcouLetter: Enabling Fine-Grained Mid-Air Alphabetic Thumb Gesture Recognition on Smartphones with Acoustic and Inertial Sensing](https://dl.acm.org/doi/full/10.1145/3742413.3789093)
34. [IEEE COMMUNICATION SURVEYS & TUTORIALS, VOL. XX, NO. X, XX 2021](https://arxiv.org/pdf/1901.03450)
35. [Controlling a device by tracking the movement of a finger](https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/10572001)
36. [Severe sound issues on iOS with AVAudioSession's IOBufferDuration shorter than 20ms (iPhone \>= 15 Pro) · Issue #57 · BelledonneCommunications/mediastreamer2 · GitHub](https://github.com/BelledonneCommunications/mediastreamer2/issues/57)
37. [Audio](https://developer.apple.com/forums/tags/audio/?page=2&sortBy=oldest)
38. [EgoPressure: A Dataset for Hand Pressure and Pose Estimation in Egocentric Vision](https://arxiv.org/html/2409.02224v2)
39. [EgoPressure: A Dataset for Hand Pressure and Pose Estimation](https://openaccess.thecvf.com/content/CVPR2025/papers/Zhao_EgoPressure_A_Dataset_for_Hand_Pressure_and_Pose_Estimation_in_CVPR_2025_paper.pdf)
40. [PressureVision++: Estimating Fingertip Pressure from Diverse RGB Images](https://pressurevision.github.io/pressurevision2.pdf)
41. [OMG-Bench: A New Challenging Benchmark for Skeleton-based Online Micro Hand Gesture Recognition](https://arxiv.org/pdf/2512.16727)
42. [𝜇DPad: A Large-Scale Multimodal PPG and IMU Dataset for](https://dl.acm.org/doi/pdf/10.1145/3776574.3831197)
