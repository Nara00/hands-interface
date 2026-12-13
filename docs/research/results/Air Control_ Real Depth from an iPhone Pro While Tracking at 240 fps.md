# Air Control — Real Depth from an iPhone Pro Lying on Its Back While Tracking at 240 fps

On current evidence, no real depth sensor on an iPhone Pro can run while the 0.5x camera streams at 240 fps. LiDAR depth tops out at 30 fps and only comes with the 1x camera. Every multi-cam-capable camera format we found stops at 60 fps. So the best depth you can actually get is **metric scale**: LiDAR (or a one-time calibration) supplies a slow, accurate anchor, and a better monocular model running at 240 Hz carries everything fast. Build the monocular model first.

## TL;DR

- **LiDAR is the only accurate metric source, but not at the same time as 240 fps.** AVFoundation's `builtInLiDARDepthCamera` pairs LiDAR with the wide (1x) camera and streams depth at up to 320×240 / 320×180 at 30 fps.\[1\]\[2\]\[3\] Apple says the ultra-wide can join it in an `AVCaptureMultiCamSession`,\[3\] but every multi-cam-capable format we found is capped at 60 fps. ARKit gives 256×192 depth at 60 Hz, but it takes over the camera and interrupts any other capture session.\[2\]\[4\]
- **Your 7–30 % distance error comes mostly from the model, not from noise.** At 30 cm a palm spans about 200 px in the 0.5x frame, so 1 px of landmark noise is only about 1.5 mm of depth. The error comes from using apparent palm size as a ruler. The fix is a per-user metric hand template (calibrated once against LiDAR) solved as a rigid pose at 240 Hz. Then, where possible, re-anchor scale with slow LiDAR samples inside a Kalman filter that carries a scale state.
- **Stereo, TrueDepth and MANO networks are secondary.** Rear stereo has a baseline of about 1 cm and is limited to ≤60 fps in multi-cam. TrueDepth means flipping the phone, accepting depth at 30 fps and losing the 0.5x camera. HaMeR/WiLoR-class models run at about 30 fps on Apple silicon and still have centimetre-scale absolute depth bias without per-user scale. None of these beats "calibrated hand template + LiDAR re-anchoring".

## Key Findings

### Options table

| Option | Depth rate | Usable range (for 20–45 cm) | Accuracy at 20–45 cm | Latency | Coexists with 240 fps 0.5x? | Main source |
|---|---|---|---|---|---|---|
| LiDAR via AVFoundation (`builtInLiDARDepthCamera`, 1x wide + LiDAR, ML-fused) | ≤30 fps (all formats: "Depth Max FPS" 30); 320×240 (4:3) / 320×180 (16:9) streaming, 768×576 for photos | Not specified by Apple; independent results conflict (see below); likely OK from ~25–30 cm, uncertain at 20 cm | Sub-mm frame-to-frame precision on a matte target (ARKit path, iPhone 17 Pro); cm-level absolute; +~5 mm skin bias plausible for ToF | Not published; ≥1 depth frame (33 ms) by construction (inference) | **Probably no.** LiDAR + ultra-wide multi-cam is supported, but no multi-cam-capable 120/240 fps format was found | WWDC22 session 110429; Apple DTS answer in forum thread 712943 |
| LiDAR via ARKit (`sceneDepth` / `smoothedSceneDepth`) | 60 Hz, 256×192 + confidence map | Same sensor; ARKit offers only the wide camera | Same as above; smoothed layer ~11 % less jitter than raw | Not published; smoothing adds temporal lag (inference) | **No.** ARKit owns the camera; a second AVCaptureSession interrupts it | WWDC20 session 10611 "Explore ARKit 4"; Apple forum thread 847744 |
| Apple dual-wide stereo depth (`builtInDualWideCamera` disparity) | Not documented for 13–17 Pro; 24 fps max at 320×240 on iPhone 7 Plus Dual | Baseline about 1 cm limits accuracy; relative (disparity) depth, not absolute | Relative only; small optical-centre errors give constant disparity offsets | Unknown | **No.** Virtual-device formats exclude slo-mo; multi-cam formats ≤60 fps | WWDC17 session 507; WWDC22 110429; forum thread 767505 |
| Custom stereo / landmark triangulation (0.5x + 1x physical cameras in multi-cam, calibration via `AVCameraCalibrationData`) | ≤60 fps (multi-cam ceiling found) | 20–45 cm OK geometrically if both cameras see the hand | ~6 mm at 30 cm, ~14 mm at 45 cm for 0.5 px disparity error (inference, B≈1 cm, f≈750 px) | Frame-pair latency + processing | **No** at 240 fps; yes at ≤60 fps | AVCameraCalibrationData docs; Apple forum thread 741815 (calibration only with GDC off) |
| TrueDepth (phone face up) | ≤30 fps depth, 640×480 (640×360 format seen) | Observed min ~0.22 m in one test; good to ≥1 m | RMSE 1.2 mm at 40 cm (iPhone XR, 6 readings) | Unknown | **Not applicable.** Rear 0.5x and 240 fps are lost; the front camera has no 240 fps mode | arXiv 2201.10865; forum thread 678547; arXiv 2304.14937 |
| Monocular palm size (current) | 240 Hz | Any | 7–30 % bias with hand rotation/closure (your measurement) | 12 ms median | Yes | Your measurements |
| Per-user metric hand template + rigid pose (PnP) | 240 Hz | Any | Est. 2–5 % after calibration (inference; to be measured) | +<1 ms CPU | **Yes** | Inference; MediaPipe world landmarks; EgoForce |
| MANO regressors (HaMeR / WiLoR class) on Mac | ~30 fps two hands (ViT-H on ANE, M4 Air) | Any | Absolute depth offsets 5–11 cm without scale cue; PA-MPJPE ~6–8 mm | ~33 ms+ per frame | Yes (runs on Mac in parallel) but too slow as primary | fasthamer 0.8.1 (PyPI); Fast-HaMeR; STIER (arXiv 2612.07222) |

## Details

### 1. LiDAR through AVFoundation

**Documented (Apple):**
- `builtInLiDARDepthCamera` has been available since iOS 15.4. It "uses the rear-facing wide-angle camera to deliver video with the LiDAR Scanner to capture depth. Both the video and depth are captured in the wide-angle camera's field of view" (WWDC22 session 110429, "Discover advancements in iOS camera capture").\[3\]
- Depth is produced "by fusing sparse output from the LiDAR Scanner with the color image from the rear-facing wide-angle camera… processed using a machine learning model that outputs a dense depth map." It is **absolute** depth, unlike TrueDepth and Dual / Dual Wide / Triple, which "produce relative, disparity-based depth" (same session).\[3\]
- Formats run from 640×480 up to 4032×3024 video. "While streaming, it can output depth maps up to 320 by 240", and up to 768×576 attached to photos. Every format supports depth delivery.\[3\]
- Turn filtering off (`isFilteringEnabled = false`) for computer vision. When filtering is off, "the LiDAR Depth Camera excludes low confidence points."\[3\]
- **Frame rate:** asked whether 60 fps depth was possible, an Apple DTS engineer replied: "Note that all of the formats have a 'Depth Max FPS' of 30 fps" (Apple forum thread 712943).\[2\] Format dumps agree: `'dpth'/'hdep' 320x 180, { 1- 30 fps}` (forum thread 742501), and `320x 240, { 1- 30 fps}` on iPhone 15 Pro (zenn.dev/moutend).\[1\]\[5\]
- **Multi-cam:** "Because the LiDAR Depth Camera uses the rear-facing wide-angle camera, the Telephoto and Ultra Wide cameras can be used in addition with an AVCaptureMultiCamSession" (WWDC22 110429).\[3\]

**Multi-cam cost model (documented, WWDC19 sessions 225/249):**
- Multi-cam formats are "artificially limited". On the hardware discussed in 2019, the multi-cam set was binned formats "from 640x480 all the way up to 1920x1440", "available up to 60 fps", plus unbinned 1920×1080@30 and 1920×1440@30.\[6\]\[7\]
- `hardwareCost` must stay ≤1.0 or the session will not run.\[8\]\[9\]
- In the WWDC19 249 notes, a `systemPressureCost` below 1.0 can run indefinitely, and above 3.0 the system shuts down capture.\[9\]
- The cost is charged for the format's maximum frame rate, not the rate you set: "if you have a 120 FPS format and you say, 'Set the active format to 60,' you still have to pay the cost for a 120." `AVCaptureDeviceInput.videoMinFrameDurationOverride` lowers it.\[10\]
- Apple's `isMultiCamSupported` documentation: "Only this limited subset of capture formats can run sustainably in a multi-camera capture scenario."\[11\]

**What we could not find:** any multi-cam-capable 120 or 240 fps format on iPhone 13–17 Pro. Every flagged format in the dumps we found is ≤60 fps; for example, an ultra-wide `1440x1080, { 1- 60 fps}, binned, supports multicam`.\[12\] A third-party blog that dumped all formats on a 2026 Pro reports that the largest flagged 4:3 format is 1920×1440 "at 30 and 60 fps, on every camera."\[11\] This is absence of a counterexample, not proof, so the 240 fps + LiDAR question has to be settled on your device (experiment E1). One developer forum report (thread 747502) says LiDAR depth forced YUV to 30 fps as well.\[13\]

**Range and accuracy at 20–45 cm (measured by others):**
- Markov & Babenko ran an open dataset on an iPhone 17 Pro (Zenodo 10.5281/zenodo.24572625; abstract Zenodo 24406765) covering 86–741 mm on a matte printed target with the ARKit `sceneDepth` path. At high confidence, frame-to-frame standard deviation was **0.24–0.33 mm from 160 to 750 mm**, rising to 0.42 mm at 110–125 mm. Medium-confidence readings near the minimum range scattered by 0.81–1.50 mm. The smoothed layer had about 11 % less jitter than raw. Averaging beyond about 1 s gains little; the Allan deviation floors near 0.1 mm.\[14\]\[15\] This is **precision on a static matte target**, not accuracy on a moving hand.
- **Minimum range is contested.**
  - Markov's series at 91–124 mm was "close to the sensor's minimum range" (iPhone 17 Pro).\[15\]
  - Tondo, Riley & Morgenthal (Sensors 2023, doi:10.3390/s23187832, iPhone 13 Pro) found "a minimum separation distance of 30 cm, beyond which no significant decline in measurement quality was observed for distances up to 1.00 m", and an optimal 0.30–2.0 m for vibration measurement.
  - An OpenCV.ai blog test reports a rear minimum of about 0.26 m (not probed closer) and states that "The rear camera's depth accuracy at 0.3 meters was suitable for broader AR applications."
  - Treat 20–30 cm as **uncertain and generation-dependent**.
- **Spatial sampling (teardown):**
  - On iPhone 12 Pro, the VCSEL emits 8×8 points diffracted into 3×3 grids, "a total of 576 points" (Luetzenburg et al., Scientific Reports 2021).\[16\]
  - The iPhone 15 Pro module was redesigned (Sony dToF; "8x14 point pattern" from the VCSEL, per Yole). Apple publishes no per-generation spec.\[17\]
  - A third-party developer estimates the native depth at about 32×24, upsampled 10× to 320×240, with occasional freezes (unverified). On refresh rate, Tondo, Riley & Morgenthal (Sensors 2023, iPhone 13 Pro) measured: "Despite an indicated sampling frequency equal to the 60 Hz framerate of the RGB camera, the LiDAR depth map sampling rate is actually 15 Hz."
  - *Inference:* with about 24 dots across a ~60° field, dot pitch is about 2.5°, roughly 13 mm at 30 cm. A palm gets a few dozen true samples; a fingertip gets at most one. **Fingertip depth in the 320×240 map is mostly RGB-guided interpolation, so use LiDAR for palm/hand-centroid distance, not fingertips.**
- **Skin:** in the MAROON dataset (arXiv 2411.00527), a NIR ToF sensor showed a systematic **+4.9 mm** bias on an open hand, attributed to subsurface scattering.\[18\] Expect a few-mm positive bias on palms (inference for the iPhone sensor). It is roughly constant, so a calibration offset can remove it.
- **Latency:** Apple publishes none. "Accuracy and Usability of Smartphone-Based Distance Estimation Approaches for Visual Assistive Technology Development" (IEEE OJEMB 5:54–58, January 2024, iPhone 13 Pro) reports the "back-facing LiDAR camera (320 × 240, 24FPS, 6.14±1.41 ms IPT)" and TrueDepth at "640 × 480, 24FPS, 7.14±0.71 ms IPT", but that is per-frame app processing time, not sensor-to-app latency. One forum developer reports synchronized delivery intermittently stalling (thread 742501).\[1\]

### 2. LiDAR through ARKit

- `sceneDepth` is "captured at the same rate as ARFrame, i.e. 60 fps", at 256×192 with a confidence map. `smoothedSceneDepth` is temporally filtered "to lessen its frame-to-frame delta" (WWDC20 10611, Apple docs).\[19\]\[20\]
- ARKit uses only the wide camera; the ultra-wide is unavailable during world tracking.\[21\]\[22\]
- **Coexistence:** an Apple engineer wrote "Think of ARKit as a client holding its own AVCaptureSession. If you have a second AVCaptureSession of your own, the second one you start will steal from the first and interrupt it" (Apple forum thread 847744).\[4\] **ARKit and a 240 fps capture session cannot run together.**
- ARKit 6 (WWDC22 10126) exposes the underlying `AVCaptureDevice` for fine control and high-resolution stills, not a second stream.\[23\]
- ARKit's only advantage over AVFoundation is 60 Hz instead of 30 Hz. For a phone lying still, world tracking is wasted work and may struggle when the camera sees mostly ceiling (inference).

### 3. Stereo from two rear cameras

- **Documented:**
  - Apple supports streaming dual-wide disparity on iPhones via `AVCaptureDepthDataOutput` (DTS, forum thread 767505), but not on iPads (forum thread 756719).\[24\]\[25\]
  - It is relative depth. WWDC17 session 507 explains that small optical-centre shifts (OIS, focus) give "a constant amount of error in every pixel" of disparity, so values are not metric.\[26\]\[27\]
  - On iPhone 7 Plus the Dual camera streamed 320×240 at a maximum of 24 fps, and dropped to 15 with 30 fps video.\[26\] Slo-mo formats (120/240) were absent from the Dual camera.\[28\]\[29\] **No depth frame rate for Dual Wide on 13–17 Pro has been published.**
- **Calibration:** `AVCameraCalibrationData` exposes intrinsics, extrinsics (from which the baseline follows), and lens-distortion lookup tables. Delivery requires geometric distortion correction OFF on the ultra-wide (Apple forum thread 741815, quoting AVCapturePhotoOutput.h).\[30\]
- **Baseline:** the GitHub project "stereo-camera-iphone" (a personal study project that writes its own Metal SGM on synchronized frames) gives "B: baseline, the distance between the two lenses, about 1 cm on iPhone 16" and notes "the baseline is tiny (≈ 1 cm, versus ≈ 6.5 cm between human eyes)". Pro layouts differ, so read the baseline from the extrinsics.
- **Custom stereo** on synchronized physical-camera frames is possible in a multi-cam session,\[31\] but only at multi-cam frame rates (≤60 fps).
- *Inference:* with B≈1 cm and f≈750 px (0.5x at 1920 width), disparity is about 37 px at 20 cm and 17 px at 45 cm. A 0.5 px matching error gives about 6 mm at 30 cm and 14 mm at 45 cm. That is good enough to calibrate scale, but it costs the 240 fps stream and needs the hand inside the narrower 1x field of view. **Not worth it while LiDAR exists on the same phone.**

### 4. TrueDepth (phone face up)

- **Documented/measured:**
  - The depth image is 640×480 on all tested devices (arXiv 2201.10865, which also notes the depth-to-RGB extrinsics are not exposed on some paths).\[32\]
  - Depth formats cap at 30 fps (`'hdep' 640x 360, { 2- 30 fps}`, forum thread 678547).\[33\]
  - On an iPhone XR, RMSE was 0.12 cm at 40 cm and 0.38 cm at 100 cm (arXiv 2304.14937, six readings).\[34\]
  - One test observed a front minimum of about 0.22 m.\[35\]
  - The front camera has no 240 fps mode (1080p up to 120 fps on recent models).
- **What you lose:** 240 fps tracking, the 0.5x field of view (that TrueDepth format reports a ~61° FOV), and LiDAR.\[33\]
- **What you gain:** dense structured-light depth that resolves fingers better than the rear LiDAR dot grid. Hands at 20 cm sit at the edge of the observed minimum.
- **Verdict:** a worse trade than the rear setup for Air Control.

### 5. Fusion: slow accurate depth + fast monocular landmarks

**Published foundations:**
- Treating unknown metric scale as a filter state, updated by a slower absolute sensor, comes from monocular SLAM. Nützi et al. (J. Intell. Robot. Syst. 2011) ran a multi-rate EKF that estimates the scale factor λ online and converges quickly.\[36\]\[37\]
- Sparse-depth/relative-depth remapping (scale + offset from a sparse ToF) is in US patent 12488421.\[38\]
- On hands specifically:
  - ESTHER (arXiv 2609.34817) shows a "binding effect between size and depth": short-baseline stereo guidance teaches a wrist regressor to tie apparent hand scale to metric depth, and metric scale survives a lost view or monocular input.\[39\]
  - EgoForce (arXiv 2605.12498) reduces near-field (200–300 mm) hand-scale error from 4.7 to 2.7 mm using the forearm as an extra scale cue. It concludes that precise metric scale from one camera "remains underconstrained without user-specific scale cues (e.g., hand size or limb length)."\[40\]\[41\]
  - Monocular MANO trackers show systematic depth offsets of 5–11 cm (STIER, arXiv 2612.07222, citing HumanEgo). InfiniHand reaches 7.90 mm PA-MPJPE but 45.83 mm absolute error (StereoHand, arXiv 2611.36203).\[42\]\[43\]
- **Conclusion from the literature:** good shape does not mean good absolute depth, and a per-user scale is the missing variable.

**Recommended filter (inference):**
- State: [Z, Ż, ln S_user, b_skin].
  - Measurement 1 at 240 Hz: rigid-template image scale, i.e. Z = f·S/s from a PnP fit of the palm landmarks (wrist, index/middle/ring/pinky MCPs) against a per-user 3D template. This replaces raw palm area.
  - Measurement 2 at ≤30 Hz, when available: median LiDAR depth over the palm polygon, using only high-confidence pixels, timestamp-aligned to the 240 Hz stream.
- Gate LiDAR updates when the palm polygon covers fewer than about 15 depth pixels or confidence is low.
- **Expected accuracy (inference, to be verified in E3):**
  - Distance: about 3–6 mm RMS static and about 1–2 % during rotation, after calibration. The current error is 7–30 %.
- **Velocity along the camera axis:**
  - The relative rate ṡ/s (looming, time-to-contact) needs no metric scale at all.
  - Metric Ż = −Z·ṡ/s inherits only the scale error, so 3 % scale error means 3 % velocity error. At 240 Hz with about 1.5 mm per-frame depth noise, a 3–4 sample derivative gives usable push/throw velocity within about 15 ms (inference).
  - LiDAR at 30 fps (or 15 Hz effective, per Tondo et al., Sensors 2023) cannot provide velocity itself; it only keeps S honest.

### 6. Monocular alternatives (no new sensor)

- **MediaPipe** already outputs "world landmarks" in metres, relative to the hand centre. Their scale comes from a generic hand, so they carry the same per-user error. Combined with a measured per-user bone length set, they give a rigid template for PnP (inference).
- **HaMeR** (CVPR 2024): ViT-H, **671 M parameters, 27 FPS on an RTX 4060 Ti** (Fast-HaMeR, arXiv 2603.16444). A distilled ConvNeXt-L student runs 1.48× faster and is 64 % smaller, close in accuracy.\[44\]\[45\]
- **WiLoR** (CVPR 2025): its detector runs at >100 fps. The ViT-H backbone is about 600 M parameters, 43.5 FPS / 22.99 ms (DenseHap, arXiv 2610.26583, GPU-dependent).\[46\]\[47\]
- **On Apple silicon:** `fasthamer` 0.8.1 (PyPI, third-party, unreviewed) runs the full ViT-H + MANO head as one Core ML program on the ANE with 6-bit palettized weights at 192×144 input. It reports about **30 FPS end-to-end with two hands at 640 px on a fanless M4 MacBook Air**, with the mesh stage at about 0.6 ms per hand.\[48\]
- **Verdict:** MANO models are useful at 10–30 Hz on the Mac for (a) one-off per-user shape calibration and (b) a rotation-robust pose prior for the occluded-index and palm-up failure modes. They cannot replace the 240 Hz path, and they do not fix absolute scale without a per-user cue.

### One experiment per option (settles the unknowns)

- **E1 — Format audit (LiDAR + 240 fps):** on the target iPhone, enumerate `formats` for `builtInUltraWideCamera` and `builtInLiDARDepthCamera`. Log `isMultiCamSupported`, `videoSupportedFrameRateRanges` and `supportedDepthDataFormats`. Then try LiDAR (any format) + ultra-wide 1920×1080@240 in an `AVCaptureMultiCamSession`, and log `canAddInput`, `hardwareCost` and `systemPressureCost`. If no 240 fps format is flagged, the answer is final. Also test ultra-wide @60 with `videoMinFrameDurationOverride` as the fallback.
- **E2 — ARKit:** run ARKit `sceneDepth` with the phone flat on a desk. Measure (a) whether world tracking initialises looking at a ceiling, (b) depth on a palm at 20/30/45 cm against a ruler, and (c) the time to stop ARKit and restart the 240 fps session (the "session swap gap").
- **E3 — LiDAR palm accuracy and latency:** put a matte card and then a flat palm on a linear stage (or a stack of known spacers) at 20–45 cm in 5 cm steps. Record LiDAR median-palm depth, confidence and count of valid pixels, and estimate the skin offset against the card. For latency, cross-correlate z(t) of a hand bobbing at 2–4 Hz between the 240 fps monocular track and the LiDAR depth stream.
- **E4 — Stereo:** in multi-cam at 60 fps, triangulate MediaPipe palm landmarks from the 0.5x and 1x streams using `AVCameraCalibrationData` extrinsics (GDC off). Compare against LiDAR/ruler at 20–45 cm and note how often the hand leaves the 1x field of view.
- **E5 — TrueDepth:** phone face up, `builtInTrueDepthCamera`. Measure depth validity on a palm at 18/22/30/45 cm and the maximum video rate available with depth enabled.
- **E6 — Template PnP:** rotate and close the hand at fixed heights (rig or ruler). Compare distance error of palm-size versus a calibrated rigid template (versus MANO shape from fasthamer). The target is error below 5 % across the 7–30 % cases you already measured.

## Recommendations — ranked shortlist

| # | Build | Expected effect | Effort | Main risk |
|---|---|---|---|---|
| 1 | **Per-user rigid hand template + PnP distance at 240 Hz** (replace palm-size ruler). Calibrate the template once from a 3–5 s LiDAR session (palm-median depth + landmarks), or from a known-size card | Distance bias from rotation/closure falls from 7–30 % to an estimated 2–5 % (inference); zero added latency | 1–2 weeks | Landmark errors during occlusion (index-on-middle frames) corrupt PnP; mitigate by using only MCP/wrist points |
| 2 | **E1 format audit** before any LiDAR runtime work | Decides whether live LiDAR fusion is possible at all | 1 day | None; it is cheap and decisive |
| 3 | **Scale-state Kalman filter with opportunistic LiDAR re-anchoring**: either a "depth assist" mode (0.5x at ≤60 fps + LiDAR 30 fps in multi-cam), or short LiDAR session swaps when the hand is idle | Keeps S honest across sessions and users; cancels drift and skin bias; ~3–6 mm absolute (inference) | 2–3 weeks | Session-swap gaps (unmeasured) and a ≤60 fps mode that feels worse; LiDAR minimum range at 20–25 cm |
| 4 | **Looming-based Z velocity** (ṡ/s) for push/throw and pinch-depth gestures | Scale-free axial velocity at 240 Hz, available immediately; metric velocity error = scale error | 2–4 days | Looming is also triggered by hand rotation; gate with template residuals |
| 5 | **MANO regressor on the Mac (Core ML/ANE, ~30 Hz)** as shape calibrator and pose prior for occlusion / palm-up cases | Better per-user shape; possibly fewer phantom-straight-index frames | 3–6 weeks | ~33 ms+ latency, ANE contention with your own pipeline; licence (MANO) |
| 6 | Custom stereo landmark triangulation (60 fps) | Metric scale without LiDAR; ~6–14 mm at 30–45 cm (inference) | 3–4 weeks | Loses 240 fps; narrow 1x FOV; ~1 cm baseline |
| 7 | TrueDepth face-up | Dense depth, but loses 240 fps and the 0.5x FOV | 2 weeks | Strictly worse trade for this product |

## Caveats

- Several key numbers come from third-party or very recent sources:
  - the LiDAR native ~32×24 resolution (zenn.dev); note that Tondo et al. (Sensors 2023) measured an effective 15 Hz LiDAR depth sampling rate on iPhone 13 Pro despite a 60 Hz indicated rate;
  - fasthamer's ANE speed (PyPI);
  - the multi-cam format ceiling on 2026 Pro phones (a vendor blog);
  - the Markov & Babenko iPhone 17 Pro data (a conference abstract plus dataset; the full paper is under submission).
  
  Treat them as strong hints, not specifications.
- Apple publishes no LiDAR minimum range, depth latency, or per-generation dot count. Independent minimum-range findings conflict (about 9–12 cm on iPhone 17 Pro versus about 26–30 cm on older models).
- The high LiDAR precision figures were measured on a static, matte, flat target. Moving skin, edges and fingertips will be worse, and fingertip depth is largely ML interpolation.
- All "expected accuracy" figures for fusion, template PnP and stereo are our engineering estimates, not published results. E3 and E6 exist to replace them with measurements.

## Sources

1. [Synchronized depth and video data not being received with builtInLiDARDepthCamera](https://developer.apple.com/forums/thread/742501)
2. [LiDAR (AVFoundation) gives low fra… | Apple Developer Forums](https://developer.apple.com/forums/thread/712943)
3. [Discover advancements in iOS camera capture: Depth, focus, and multitasking - WWDC22 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2022/110429/)
4. [ARKit AR View on both screens](https://developer.apple.com/forums/thread/847744)
5. [（Swift）iPhoneのLiDARセンサーから無加工のデータを取得する](https://zenn.dev/moutend/articles/552aa982f5cefb)
6. [Introducing Multi-Camera Capture for iOS - WWDC19 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2019/249/)
7. [Advances in Camera Capture & Photo Segmentation - WWDC19 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2019/225/)
8. [WWDC 2019 Session 249 - Introducing Multi-Camera Capture for iOS - ASCIIwwdc](https://asciiwwdc.com/2019/sessions/249)
9. [contributors | originalUrl |](https://github.com/FiveStarsBlog/WWDCNotes/blob/main/content/notes/wwdc19/249.md)
10. [Introducing Multi-Camera Capture for iOS - WWDC19 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2019/249/?time=303)
11. [Can an iPhone Record 4K From the Front and Back Camera at the Same Time? (2026)](https://contentcam.app/blog/iphone-4k-front-and-back-camera-same-time/)
12. [AVFoundation](https://developer.apple.com/forums/tags/avfoundation?page=8&sortBy=newest&sortOrder=DESC)
13. [LiDAR camera low FPS problem](https://developer.apple.com/forums/thread/747502)
14. [Frame-to-frame precision of smartphone LiDAR scene depth at close…](https://zenodo.org/records/24406765)
15. [Supplementary data and code for: A Study of the Close-Range Limits…](https://zenodo.org/records/24572625)
16. [Evaluation of the Apple iPhone 12 Pro LiDAR for an Application in Geosciences](https://www.nature.com/articles/s41598-021-01763-9)
17. [Yole Group - Follow the latest trend news in the Semiconductor Industry](https://www.yolegroup.com/product/report/iphone-15-pro-lidar-module/)
18. [MAROON: A Dataset for the Joint Characterization of Near-Field High-Resolution Radio-Frequency and Optical Depth Imaging Techniques](https://arxiv.org/pdf/2411.00527)
19. [Explore ARKit 4](https://wwdcnotes.com/documentation/wwdc20-10611-explore-arkit-4/)
20. [\[SWIFT\] ARKit 4 LiDAR Depth API](https://linuxtut.com/en/722077b4bbe868f58ddc/)
21. [GitHub - thirdcat/nav-data-recorder: iOS app for navigation model training data collection · GitHub](https://github.com/thirdcat/nav-data-recorder)
22. [GitHub - yahoo388yahoo4-design/test-claude · GitHub](https://github.com/yahoo388yahoo4-design/test-claude)
23. [View in English](https://developer.apple.com/videos/play/wwdc2022-10126)
24. [Camera Calibration Data](https://developer.apple.com/forums/thread/767505)
25. [Why is \`isDepthDataDeliverySupport…](https://forums.developer.apple.com/forums/thread/756719)
26. [Capturing Depth in iPhone Photography - WWDC17 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2017/507/)
27. [WWDC 2017 Notes — Kevin Chen](https://kevinchen.co/blog/wwdc-2017-notes/)
28. [WWDC 2017 Session 507 - Capturing Depth in iPhone Photography - ASCIIwwdc](https://asciiwwdc.com/2017/sessions/507)
29. [What's new in Camera Capture on iP…](https://developer.apple.com/forums/thread/63347?page=2)
30. [Get cameraCalibrationData with .bu…](https://forums.developer.apple.com/forums/thread/741815)
31. [Get cameraCalibrationData with .builtInDualWideCamera when isGeometricDistortionCorrectionEnabled = True](https://developer.apple.com/forums/thread/741815)
32. [arXiv:2201.10865v2 \[cs.CV\] 8 Mar 2022 On the Issues of TrueDepth Sensor Data](https://arxiv.org/pdf/2201.10865)
33. [AVCaptureDeviceTypeBuiltInTrueDepthCamera i can't configurate more frame rates](https://developer.apple.com/forums/thread/678547)
34. [Contactless hand tremor amplitude measurement using smartphones: development and pilot evaluation](https://arxiv.org/pdf/2304.14937)
35. [Depth Estimation: Revolutionizing Photography and AR with iPhone's LiDAR Technology](https://www.opencv.ai/blog/depth-estimation)
36. [Fusion of IMU and Vision for Absolute Scale Estimation in Monocular SLAM](https://link.springer.com/article/10.1007/s10846-010-9490-z)
37. [UAV manuscript No. (will be inserted by the editor)](https://www.ifi.uzh.ch/dam/jcr:e885ca94-b971-4bcb-be00-c04b67bebfaa/UAV10_nuetzi.pdf)
38. [Depth estimation based on data fusion of image sensor and depth sensor frames](https://image-ppubs.uspto.gov/dirsearch-public/print/downloadPdf/12488421)
39. [ESTHER: Egocentric Stereo Hand Estimation and Reconstruction in the Wild Hongyu](https://arxiv.org/pdf/2609.34817)
40. [EgoForce: Forearm-Guided Camera-Space 3D Hand Pose from a Monocular Egocentric Camera](https://arxiv.org/html/2605.12498)
41. [EgoForce: Forearm-Guided Camera-Space 3D Hand Pose from a Monocular Egocentric Camera](https://doi.org/10.1145/3799902.3811047)
42. [STIER: Stereo-Anchored, Identity-Aware Metric 4D Hand Egocentric Reconstruction for Robot Learning](https://arxiv.org/pdf/2612.07222)
43. [StereoHand: Geometry-Aware Hand Motion Reconstruction from Egocentric Stereo Videos](https://arxiv.org/html/2611.36203)
44. [Fast-HaMeR: Boosting Hand Mesh Reconstruction using Knowledge Distillation](https://arxiv.org/pdf/2603.16444)
45. [Fast-HaMeR: Boosting Hand Mesh Reconstruction using Knowledge Distillation](https://www.dfki.de/fileadmin/user_upload/import/16578_Fast-HaMeR_CR_Updated.pdf)
46. [DenseHap: Dense Hand Haptic Estimation from Monocular Images](https://arxiv.org/pdf/2610.26583)
47. [WiLoR: End-to-end 3D Hand Localization and Reconstruction in-the-wild](https://openaccess.thecvf.com/content/CVPR2025/papers/Potamias_WiLoR_End-to-end_3D_Hand_Localization_and_Reconstruction_in-the-wild_CVPR_2025_paper.pdf)
48. [fasthamer · PyPI](https://pypi.org/project/fasthamer/0.8.1/)
