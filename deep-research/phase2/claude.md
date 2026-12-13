# Resolving the Critical Unknowns of an iPhone-Camera Spatial Input System for macOS: Audit, Evidence and Revised Architecture

The architecture is viable only in a corrected form: track hands with the iPhone's main wide camera (not the Ultra Wide) using a MediaPipe-class two-stage landmark network, move landmarks to the Mac over usbmuxd (PeerTalk-style), not a private CDC-NCM link, inject input via CGEvent rather than a virtual HID, and treat desk-tap localization as an optical problem with acoustic/vibration signals used only for contact timing — because four of the six consequential prior claims the brief enumerates are false, unverified, or not distributable through public interfaces.

## TL;DR

- **Four of the six audited premises fail as stated.** No primary source shows the back Ultra Wide exposing 120/240 fps formats in AVFoundation (the only dumps found top out at 30–60 fps); the iPhone's CDC-NCM interface is a private CoreDevice/RemoteXPC transport, not an app API; CoreHID/DriverKit virtual HID requires a managed Apple entitlement;\[1\] and the MacBook IMU is an undocumented interface whose non-root access path Apple acknowledged in May 2026, confirming reproduction of the leak and developing mitigations (per the BRUTUS paper, arXiv:2609.21569). Neural Engine timings and metric 3D claims were extrapolations, not measurements.
- **The strongest foundation is conservative:** MediaPipe Hand Landmarker (a 1.76M-parameter hand detector plus a 2.01M-parameter landmark net, per Qualcomm AI Hub's MediaPipe-Hand-Detection model card) or a Core ML port of it on the main wide camera at 120 fps (240 fps only if light allows), usbmux transport for wired and Network.framework UDP over Wi-Fi/AWDL for wireless, scale-invariant 2.5D geometry for pinch, a one-time hand-size calibration for metric depth, and CGEvent injection with Accessibility permission under Developer ID distribution.
- **Interaction design must change:** webcam gaze (L2CS-Net reports 3.92° on MPIIGaze and 10.41° on Gaze360, per Abdelrahman et al., arXiv:2203.03339) can select a screen region or window but not a UI element, so the Vision Pro "look-and-pinch" model degrades to "gaze/head chooses region, relative hand motion with clutching plus Accessibility-based target snapping chooses element, pinch confirms." Desk "regions" beyond four memorized taps require the camera to see the contact, not the microphones.

## Key Findings

1. **Ultra Wide at 120/240 fps is unverified and probably wrong for third-party apps.** The only Ultra Wide format strings found in primary sources are `1920x1080, { 1- 30 fps}` (iPhone 11, iOS 15.4/16.0.2)\[2\] and a binned `1440x1080, { 1- 60 fps}` format on an unidentified iPhone.\[3\] Apple does state that the built-in Camera app records macro slo-mo with the Ultra Wide on supported models,\[4\] but the Camera app is not proof of AVFoundation exposure: developers report 4K60 formats visible in Camera but absent from AVFoundation on several Pro models.\[5\] High-frame-rate formats that are documented (main wide camera) are binned, e.g. iPhone XS `1920x1080, { 1-240 fps}, fov:69.654, binned`.\[6\]
2. **Direct CDC-NCM networking between an App Store iOS app and a Mac app is not available.** Since iOS 17 the iPhone's USB NCM interface (`anpi0`, class `AppleUSBDeviceNCMPrivateEthernetInterface`) carries RemoteXPC/CoreDevice developer traffic; Linux kernel maintainers label it "Apple's private interface."\[7\]\[8\] The supported-in-practice wired path is usbmuxd (PeerTalk, MIT-licensed, shipped in App Store apps such as Duet Display), which is itself an undocumented but long-stable protocol.\[9\]\[10\]
3. **Published hand-tracking latencies are not iPhone ANE numbers.** Google's official Hand Landmarker (full) benchmark is 17.12 ms CPU / 12.27 ms GPU on a Pixel 6 for the whole task;\[11\] Qualcomm AI Hub's headline figure is 327 µs (3,058 inferences/s) on an unstated device for a model pair of 1.76M (detector) + 2.01M (landmark) parameters. Neither measures two-hand end-to-end latency on an iPhone.
4. **Metric monocular 3D is scale-ambiguous by construction.** HaMeR/WiLoR regress MANO pose/shape plus a weak-perspective camera; Apple Vision returns 2D only. Absolute depth must come from a known hand size, a depth sensor, or a second view.
5. **Virtual HID is gated.** CoreHID `HIDVirtualDevice` (macOS 15+) needs `com.apple.developer.hid.virtual.device`; one developer reports a request stuck for 2.5 months, and creation also triggered an Accessibility prompt.\[12\]\[13\]\[14\] Karabiner's DriverKit route requires DriverKit entitlements and accepts commands only from root processes.\[15\]
6. **The MacBook IMU is real but a liability.** The BRUTUS paper ("Et Tu, MacBook?", arXiv:2609.21569) found that the AppleSPUHIDDevice path "continues to deliver approximately 800 Hz accelerometer and gyroscope data" (6-axis; believed Bosch BMI286) even with Input Monitoring authorization turned off, and showed non-root access; the authors reported it to Apple in March 2026, and in May 2026 Apple "acknowledged the vulnerability and confirmed the successful reproduction of the IMU data leakage" and was developing mitigations. Any product feature depending on it should be assumed to break.
7. **Built-in-microphone desk-tap localization is limited to a few calibrated zones.** Holo (MIT) deliberately uses four broad zones, 40 calibration taps, and invalidates the profile if the MacBook moves;\[16\] published sub-centimetre systems (UbiTap) need at least three microphones spread across the surface and 192 kHz sampling.\[16\]\[17\]

## 1. Technical audit of the previous research

Because the prior reports are unavailable, this audit tests the claims enumerated in the brief plus the overconfident patterns typical of this architecture.

### 1.1 Ultra Wide sustained 120/240 FPS via AVFoundation — **Unverified; treat as false for design**

- Evidence for: Apple's macro documentation says Camera "uses the Ultra Wide camera to capture macro photography" and supports macro slow-motion;\[4\] Apple's iPhone 13 Pro launch states "Macro also extends to video including Slo-mo and Time-lapse."\[18\] Neither gives frame rate or resolution.
- Evidence against or absent: no format dump for iPhone 13 Pro–17 Pro Ultra Wide shows 120 or 240 fps. The iPhone 17 Pro forum report concerns 30↔60 fps switching on the Ultra Wide.\[19\] An Apple engineer stated for the iPhone 7 Plus that the Dual camera exposes the same formats as the wide camera "except for the slo-mo (120 and 240 fps) formats which are absent" — precedent that virtual/secondary cameras can lack slo-mo formats.\[20\]
- Consequence: the "wide FOV + high frame rate" premise is the load-bearing assumption of the tracking volume. If the Ultra Wide caps at 60 fps, the design must choose between FOV (Ultra Wide, ≤60 fps) and temporal resolution (main wide, 120/240 fps, about 70° horizontal FOV in the binned 240 fps format on older models).
- Also missing from the prior claim: high-fps formats are binned (lower effective resolution),\[21\] require exposure ≤ 1/fps (≤4.2 ms at 240 fps, increasing noise under office lighting), and "sustained" capture is limited by thermal state — none of this is in the format table.
- Resolution experiment: enumerate `AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)!.formats` on each target model and log `videoSupportedFrameRateRanges`, `isVideoBinned`, `videoFieldOfView`; then run 10-minute captures logging dropped frames and `ProcessInfo.thermalState`.

### 1.2 Direct USB-C CDC-NCM networking — **False for distributable apps**

- macOS performs a vendor mode-switch to expose the NCM interfaces; on macOS, usbmuxd/Apple Devices "often holds the live NCM config." iOS 17 moved developer services onto RemoteXPC over HTTP/2 over IPv6 on this interface, tunnelled with QUIC.\[7\]\[22\]\[23\] There is no public iOS API to bind an app socket to this interface, and no documented way for a Mac app to address the phone over it.
- USB tethering via Personal Hotspot does create a real IP link, but it depends on a cellular plan with hotspot enabled and changes the user's routing — not a product dependency.
- USB-C link speed (USB 3 on Pro models) is irrelevant: the payload is a few kilobytes per frame. Latency and jitter, not bandwidth, matter.

### 1.3 Reported Neural Engine inference times for two-hand tracking — **Extrapolated**

- Typical overconfident pattern: quoting a per-model NPU time (e.g. sub-millisecond on Qualcomm, or ~1 ms "fasthands" on an M-series Mac) as the iPhone pipeline latency. Real per-frame cost includes pixel-buffer conversion and crop/rotate warps, palm detection when tracking is lost, one landmark pass per hand, Core ML/ANE dispatch overhead, and CPU post-processing.
- An independent Flutter integration measured 87 ms median end-to-end on an iPhone 13 Pro — an implementation-quality warning, not a model limit.\[24\]
- Apple Vision's `VNDetectHumanHandPoseRequest` latency is not published; Apple's WWDC20 session warns that raising `maximumHandCount` "will have a latency impact because the pose will be generated for every detected hand," and that hands near frame edges are "not guaranteed to work well."\[25\]

### 1.4 Monocular metric 3D finger reconstruction — **Overstated**

- Root-relative 3D is learnable; absolute metric depth is not observable from one image without a scale prior. Benchmarks commonly report Procrustes-aligned errors, which remove scale, rotation and translation — exactly the quantities a desk-contact or 3D-cursor system needs.

### 1.5 Public/distributable macOS virtual HID — **Gated, not public**

- DriverKit's `com.apple.developer.driverkit.family.hid.virtual.device` is documented, but a forum thread describes it as "documented, but no way to request it — superseded by CoreHID?"\[26\] CoreHID's entitlement is listed in the Capability Requests portal as "HID Virtual Device."\[1\] Approval is discretionary.

### 1.6 Completeness of latency budgets — **Incomplete in the typical form**

Commonly omitted terms: sampling delay (half a frame interval on average), exposure midpoint and rolling-shutter readout, ISP and driver delivery, buffer queueing in `AVCaptureVideoDataOutput`, filter group delay, WindowServer/compositor frame, app render frame, display scanout and pixel response. Section 9 rebuilds the budget.

### 1.7 Overlooked items

- **Licensing:** MANO (used by HaMeR, WiLoR and their derivatives) is distributed under the MANO license,\[27\] which is non-commercial; InterHand2.6M is CC-BY-NC 4.0; FreiHAND is research-only with commercial use explicitly prohibited.\[28\]\[29\] A product trained on or shipping these assets needs separate commercial terms.
- **Prior art for upward-facing desk tracking:** the Leap Motion/Ultraleap desktop mode solved the same viewpoint with very wide-FOV IR stereo and active illumination — the features the iPhone lacks.
- **Security research on the MacBook IMU (BRUTUS)** directly undermines any plan to rely on it long-term.

## 2. Hand-tracking model and inference stack

| Candidate | Output | Size/arch | License (code / weights / data) | Two hands | Realistic role |
|---|---|---|---|---|---|
| MediaPipe Hand Landmarker (`hand_landmarker.task`, full) | 21 landmarks: image xy + relative z; also "world" landmarks in approximate metres | Palm detector (BlazePalm-style) + landmark CNN; 1.76M + 2.01M params; inputs 192/224 (landmark), 256 (detector, per Qualcomm export)\[30\] | Apache-2.0 code and model; training data proprietary | Yes; detector skipped while tracking | **Primary candidate** |
| Core ML port of MediaPipe Hands (e.g. "fasthands" used by fasthamer) | Same | Same | Inherits upstream; port-specific | Yes | Candidate if ANE execution verified on iPhone |
| Apple Vision `VNDetectHumanHandPoseRequest` | 21 2D joints + confidence, chirality | Closed | Apple SDK | Default max 2 | Baseline/fallback; cannot be fine-tuned |
| WiLoR | MANO θ, β, weak-perspective cam; detector >130 FPS on RTX 4090\[31\] | YOLO-style DarkNet detector + ViT-L refinement; ~630M params total | Paper CC BY-NC-ND; requires MANO (non-commercial)\[32\] | Yes | Offline teacher / pseudo-labeler only |
| HaMeR / fasthamer | MANO mesh, 3D/2D joints | ViT-H; ~470 MB Core ML bundle | Requires MANO | Yes | ~30 FPS with two hands at 640 px on fanless M4 MacBook Air ANE — Mac-side low-rate refiner or teacher\[33\] |
| Fast-HaMeR (distilled students) | MANO | MobileViT/ConvNeXt/ResNet students | Research code; MANO | Yes | Jillani et al. (arXiv:2603.16444) report 1.5× faster runtime "with an accuracy difference of just 0.4mm," and a best ConvNeXt-L student with a 1.48× FPS boost and 64% size reduction — still far from 120 Hz on a phone |

**Runtime comparison.** The landmark net is small and depthwise-separable; such networks are often dispatch-bound, so ANE is not automatically fastest. LiteRT/MediaPipe on iOS (CPU XNNPACK or Metal GPU delegate) is the reference implementation with Google's tracking logic (ROI propagation from previous landmarks, so palm detection runs only on loss).\[34\] Core ML with `computeUnits = .all` can place it on ANE, but unsupported ops silently fall back to GPU/CPU; verify with Xcode's Core ML performance report and Instruments' Neural Engine track. ONNX Runtime with the Core ML EP adds a layer without benefit here. Custom Metal is justified only if profiling shows the crop/warp preprocessing dominates.

**Selection.** Ship MediaPipe Hand Landmarker (full) as reference; build a Core ML conversion of the same weights and keep whichever wins on measured p99 latency on the target iPhone. Use HaMeR/WiLoR only offline (teacher, pseudo-labels, evaluation) because of size and MANO licensing. A custom network is justified only if Section 3's viewpoint test fails — not by default.

## 3. Training data and the bottom-up viewpoint

| Dataset | Scale / views | Annotation | Licence | Relevance to low/upward viewpoint |
|---|---|---|---|---|
| InterHand2.6M | 1.36M train / 849K test images; multi-camera rigs (often >50 cameras)\[35\]\[36\] | 3D joints (42 for two hands), MANO fits | CC-BY-NC 4.0 | Best coverage of interacting hands and varied elevations, including views from below; non-commercial |
| FreiHAND | 32,560 training frames; green screen\[35\]\[37\] | MANO | Research-only | Limited viewpoint diversity |
| DexYCB | 582K frames, 8 views, 1,000 sequences, black background\[37\] | Hand + object pose | Non-commercial research | Grasping, not mid-air gestures |
| HO-3D | Multi-view hand–object | MANO + object | Research | Object-centric |
| AnyHand (synthetic) | MANO shapes sampled from FreiHAND/InterHand2.6M distributions; randomized intrinsics/extrinsics\[38\] | Perfect 3D | Check terms | Viewpoint can be rendered to match the deployment camera |

**Assessment.** No public dataset is captured from a phone lying under the hands looking up at palms over a desk. MediaPipe's in-the-wild training data plausibly covers palm-facing views (palm detection is literally trained on palms) but the extreme "camera below fingertips" case, with fingers foreshortened along the optical axis, is the known weak case for any monocular model.

**Decision rule.** Before any training: record a 30–60 minute evaluation set in the actual placement, with ground truth from a temporary multi-camera rig (three or more synchronized cameras with triangulation) or a reference tracker (Ultraleap) registered to the iPhone camera. If MediaPipe's 2D reprojection error and dropout rate are acceptable, stop. If not, the cheapest effective path is: (1) rotation/viewpoint augmentation; (2) fine-tuning the landmark net on pseudo-labels produced by multi-view triangulation (commercially clean if you own the capture); (3) distillation from HaMeR/WiLoR only if licensing permits commercial use of the outputs. Reference devices and multi-camera rigs are valuable in training/calibration even though excluded from production.

## 4. Metric 3D without LiDAR

- **What is observable:** image-plane landmark positions (well constrained), relative finger articulation (constrained by learned priors), and depth only up to scale. With pinhole intrinsics, Z ≈ f·L/l, where L is a physical length (e.g. palm width) and l its image length. Relative depth error ≈ relative error in L plus relative error in l. Example (estimate): 3% bone-length uncertainty plus 1.5 px noise on an 80 px palm width gives roughly 5% depth error — about ±1.5 cm at 30 cm. That is adequate for cursor gain and coarse hover height, inadequate for detecting 2–3 mm fingertip-desk contact.
- **Calibration:** per-user hand scale can be estimated once from asynchronous depth — iPhone Pro LiDAR via ARKit/AVFoundation depth at low rate — or from a known-size reference, then frozen. Low-rate depth should feed a scale state with long time constant, never sit in the 120 Hz loop.
- **Ultra Wide distortion:** if used, intrinsics and distortion must be calibrated (Apple provides lens-distortion data via `AVCameraCalibrationData` for some configurations; otherwise calibrate with a checkerboard), because image-edge landmarks are where wide-angle bias is largest.
- **What to compute in 2.5D instead:** pinch state should use the thumb-tip–index-tip distance normalized by a hand-intrinsic length (e.g. index MCP–pinky MCP), with hysteresis. This ratio is scale-invariant and does not need metric depth. Absolute hand position for cursor control can be image-plane position with depth-dependent gain.
- **When metric depth is needed:** desk contact, 3D manipulation, and "hover vs press" in mid-air. For these, combine (a) calibrated scale, (b) a kinematic model with fixed bone lengths, and (c) PnP of the palm landmarks to recover wrist pose. Fingertip depth relative to the palm remains a learned estimate; its error in the upward viewpoint is unmeasured.
- **Evidence gap:** no published measurement of fingertip absolute-depth error for MediaPipe-class models on a phone at 20–40 cm. Required experiment: ArUco-board-registered iPhone plus reference (Ultraleap or triangulated rig), fingertips at known heights above the desk, report per-joint absolute error vs distance and angle.

## 5. Camera placement and optical geometry

- **Flat on desk, rear camera up:** the desk plane coincides with the lens plane, so a fingertip touching the desk lies at ~90° off-axis — outside any camera with ≤120° diagonal FOV. Contact cannot be observed, only inferred. Visible radius at height h is h·tan(HFOV/2): with ~70° HFOV (binned high-fps main camera), a hand 15 cm above the lens is visible within only ~10 cm horizontally; with the Ultra Wide the volume is far larger but frame rate is likely ≤60 fps. Overhead lights put palms in silhouette (backlighting), and palm-facing views self-occlude fingertips during pinches.
- **Slightly tilted toward user / in front of the MacBook:** improves fingertip visibility and puts the desk surface in view at a grazing angle; with the camera 5–10 cm above the desk and tilted 15–30°, the fingertip-to-desk gap becomes an image-plane measurement, which is far better conditioned than monocular depth for contact.
- **Beside the trackpad:** similar optics; conflicts with typing posture and the hand covers the lens.
- **Desk contact recovery when the contact point is not visible:** extrapolating descending fingertip trajectories and enforcing kinematic constraints gives a plausible contact location but cannot distinguish a tap from a stop 5 mm above the desk; a contact sensor (audio/vibration) must supply the event, and accuracy of the inferred XY is limited by depth error (Section 4).
- **Recommendation (reasonable engineering conclusion, to be validated):** a low stand placing the iPhone 5–10 cm above the desk, 25–40 cm from the interaction zone, optical axis tilted 15–30° above horizontal and facing the hands obliquely from in front/side, using the main wide camera at 120 fps. This gives a usable volume, visible fingertip-desk gap, and avoids backlit palm views. Ergonomically, interaction should be desk-supported (wrists resting) rather than mid-air, to avoid the well-known mid-air fatigue problem.

## 6. Desk tap detection and localization

### 6.1 Four separate problems

| Problem | Best signal | Expected feasibility |
|---|---|---|
| Tap occurred | Acoustic transient (MacBook mic) and/or optical fingertip arrest | High, with rejection of typing/trackpad clicks the hard part |
| Contact time | Acoustic onset (48 kHz → sub-ms resolution) | High; camera alone is limited to ±½ frame (±4.2 ms at 120 fps) |
| Region (4–8 zones) | Optical fingertip position at contact time | High if fingertip visible; acoustic-only ~4 zones with calibration |
| Continuous X/Y | Optical | Acoustic-only with built-in mics: not identifiable to useful precision |

### 6.2 Evidence from implementations and papers

- **Holo** (JustinGamer191, MIT, signed/notarized v0.1.0): four fixed zones; ten taps per zone (40 total); adaptive onset detection; fixed 90 ms analysis windows; regularized linear model with nearest-example novelty and out-of-distribution rejection; requires the built-in microphone;\[16\] "Moving or rotating it changes the acoustic path and invalidates the profile"; and "No physical accuracy claim is made without a saved 60-tap evaluation." Its Windows port's acceptance threshold is ≥80% accuracy with median response under 200 ms — far below product quality.\[16\]\[39\]\[40\] Its design itself confirms that single-device acoustic fingerprinting is a per-placement memorized classifier.
- **ghost_pad and DeskTap** repositories could not be inspected in this research; their claims remain unaudited.
- **Toffee** (CMU, MobileHCI 2014): bearing-only localization with a mean error of 4.3° on a laptop — but using four added vibro-acoustic sensors under the device, not built-in mics.\[41\]\[42\]\[43\]
- **UbiTap** (SenSys 2018): models flexural-wave dispersion; "UbiTap requires at least three microphones"; samples at 192 kHz; 98th-percentile error of 0.76 cm on wood with 18 calibration points. It notes Toffee's accuracy "has fallen by several tens of cm because it does not properly address the dispersive characteristics."\[17\]
- **Acustico:** wrist-worn TDOA combining surface and air waves; evaluated on plastic, glass and wood.\[44\]

### 6.3 MacBook internal IMU

- Hardware: 6-axis MEMS IMU under `AppleSPUHIDDevice` (vendor page 0xFF00; usage 3 accel, usage 9 gyro); per the BRUTUS paper (arXiv:2609.21569) the path "continues to deliver approximately 800 Hz accelerometer and gyroscope data" even with Input Monitoring authorization off; the Python reference library decimates to ~100 Hz by default; 22-byte reports with int32 axes. Reported incompatible: Intel Macs, M1 MacBooks, Mac Studio M4 Max. BRUTUS confirmed consistent behaviour on MacBook Air M3, M4 and M5 across Sonoma, Sequoia and Tahoe.\[45\]
- Access: the original project uses root;\[46\] BRUTUS showed `IOHIDDeviceOpen` checks only administrator-group membership and callbacks check console UID — no TCC prompt. The authors reported this to Apple in March 2026; in May 2026 Apple "acknowledged the vulnerability and confirmed the successful reproduction of the IMU data leakage," and at submission Apple "was investigating the root cause and developing mitigations," so expect it to become root-only or entitlement-gated. A sandboxed App Store app cannot rely on it.
- Physics: at 800 Hz the sample period is 1.25 ms; flexural waves in desks travel at hundreds of m/s, so one sample spans tens of centimetres of propagation. TDOA localization with this sensor is not physically viable. It can detect impacts and classify coarse zones, but BRUTUS found trackpad and keystroke energies overlap with "no energy threshold" separating them, and chassis-coupled speaker playback degraded discrimination.\[45\]
- iPhone accelerometer via public CoreMotion runs on the order of 100 Hz; same conclusion.

### 6.4 Comparison of approaches A–G

- **A (single-mic fingerprint):** works for ~4 memorized zones per placement; fails on device movement, desk change, and noise.
- **B (multi-mic):** MacBook mic arrays are closely spaced on one device; the air-path TDOA gives at best a bearing with ambiguity, and structure-borne vs air-borne paths mix.
- **C (dual-device vibration):** two low-rate IMUs; coarse zones only.
- **D (TDOA across devices):** requires cross-device sync well under 100 µs plus sample-level alignment; not achievable over usbmux/Wi-Fi with consumer audio clocks without a shared reference, and dispersion degrades it further.
- **E (optical position + vibration/acoustic timing): recommended.** Camera gives where; microphone gives when; fused with a contact gate that requires both a fingertip near the desk plane and an acoustic transient within a ±1-frame window.
- **F (multimodal ML):** useful as the fusion classifier inside E.
- **G (physics-informed wave models):** needs dedicated contact sensors.

**Region count:** 4 zones are achievable with acoustics alone per calibrated placement; 6–8+ reliable regions, and continuous X/Y, require the optical channel. Expected optical X/Y accuracy depends on Section 5 geometry and is unmeasured; a reasonable target is ~1 cm.

**Camera-labelled self-training** of an acoustic classifier is feasible (optical position at the acoustic onset provides labels), but it adds little: when the camera can see the tap, it already localizes it; when it cannot (occlusion), the acoustic model trained on that desk is the only fallback. Its value is graceful degradation, not primary localization.

## 7. Eye tracking and Vision Pro-style interaction

- **Accuracy:** L2CS-Net reports 3.92° mean error on MPIIGaze and 10.41° on Gaze360; an independent robot-interaction evaluation found off-the-shelf models at roughly 10° error in practice.\[47\]\[48\] Personalized few-shot calibration reaches 1.43 cm on phones with 5 calibration points (shorter viewing distance).\[49\]
- **Screen-coordinate conversion (at 50 cm viewing distance):** 2° → 1.7 cm; 4° → 3.5 cm; 10° → 8.8 cm. A 13-inch MacBook Air screen is roughly 30 × 19 cm. So 4° error spans about 12% of screen width — enough for a 3×3 region grid or choosing a window, not a 1 cm button.
- **Capabilities of the MacBook webcam:** identify active monitor (yes, with head pose); intended window (usually); broad region (yes); individual UI element (no); precise gaze selection (no).
- **Accessibility:** `AXUIElement` can supply candidate target frames for snapping (requires Accessibility permission). Coverage varies (custom-drawn UIs, games, some web content), and enumeration latency is unmeasured.
- **AirPods head motion** (`CMHeadphoneMotionManager`) provides head orientation as an alternative coarse-region selector; head orientation is less accurate than gaze for targeting but stable.
- **Recommended interaction architecture:** relative hand pointing with clutching (trackpad-like gain curve) as the precise channel; gaze or head orientation as an optional coarse "warp" prior; probabilistic target snapping using AX element geometry; pinch to confirm. This retains Vision Pro's separation of targeting and confirmation where hardware allows, without pretending the webcam is an eye tracker.

## 8. Communication architecture

| Option | Public API? | Distributable? | Notes |
|---|---|---|---|
| CDC-NCM direct | No | No | Private CoreDevice transport |
| usbmuxd (PeerTalk) | Undocumented protocol; public BSD sockets | Yes in practice (Duet, Origami); sandboxed Mac apps need an exception for `/private/var/run/usbmuxd`\[50\] | **Recommended wired** |
| USB tethering IP | Yes | Fragile | Needs hotspot/cellular plan |
| Network.framework UDP over infrastructure Wi-Fi | Yes | Yes | Jitter depends on AP and power-save |
| Apple peer-to-peer Wi-Fi (AWDL) | Yes (peer-to-peer parameter) | Yes | Works on all Apple platforms;\[51\] known periodic channel hopping |
| Wi-Fi Aware | iOS 26+, iPhone 12+\[51\] | Not macOS | Apple DTS confirmed macOS lacks it; QUIC over Wi-Fi Aware not before iOS 27\[52\]\[53\] |
| Bluetooth LE | Yes | Yes | Interval-quantized; only for control/fallback |

**Protocol:** send each frame's landmarks (2 × 21 × 3 floats plus confidence, handedness, capture timestamp ~600 bytes) immediately; never queue — newest-wins. Over usbmux (TCP), disable Nagle and keep one packet per frame. Timestamp with the capture `CMSampleBuffer` presentation time, map clocks with periodic ping/pong and minimum-RTT filtering. Required measurements: one-way latency distribution, p95/p99 jitter, packet age at consumption, and clock-offset accuracy, each over 30-minute sessions with Wi-Fi under load. No public iPhone-to-Mac usbmux or AWDL latency benchmark was found; Mac-to-PC USB networking figures are not transferable.

## 9. End-to-end responsiveness (estimates, not measurements)

| Stage | 120 fps capture, wired, 120 Hz display (ms) | 60 Hz MacBook Air display (ms) |
|---|---|---|
| Sampling delay (avg ½ frame) | 4.2 | 4.2 |
| Exposure midpoint + rolling readout | 2–8 | 2–8 |
| ISP + driver + buffer delivery | 3–15 (unpublished) | 3–15 |
| Inference (tracking mode, 2 hands) | 3–10 | 3–10 |
| Serialize + usbmux transport | 0.5–2 | 0.5–2 |
| Filtering (One-Euro-class) effective lag | 0–8 | 0–8 |
| Event injection to WindowServer | ~1 | ~1 |
| Compositor/app render | 8–17 | 17–33 |
| Scanout (avg ½ refresh) + pixel response | 4–8 | 8–12 |
| **Total motion-to-photon** | **~26–73** | **~38–93** |

Context: Unlu & Xiao (PAIR, VRST '21), as quoted in arXiv:2311.09716, estimated that "the iPhone tracking system is estimated to introduce around 120 ms of latency" — a body-tracking estimate, not a hand-tracking measurement — and a research prototype measured 358 ms motion-to-photon with a 240 FPS camera. These show how easily real pipelines exceed nominal budgets.

- **Cursor motion:** the macOS cursor is composited by WindowServer, so pointer movement may skip app rendering; dragging content does not.
- **Pinch onset/release:** depends on the frame where aperture crosses threshold plus hysteresis; prediction cannot anticipate onset; 120/240 fps materially helps by reducing sampling delay and giving more samples for velocity-based early detection.
- **Dragging:** cursor latency plus app render frame.
- **Desk tap:** acoustic onset can arrive before the camera confirms; fire on acoustic onset if the optical gate (fingertip within a few mm of the desk plane in the previous frame) is satisfied.
- **Gaze-assisted selection:** webcam gaze at 30 fps plus smoothing adds tens of milliseconds, acceptable because gaze is only a prior.
- **Reacquisition after occlusion:** requires the palm detector (full-frame pass) — the slowest path; measure separately.
- **Prediction:** 60 Hz tracking with 20–30 ms extrapolation can make steady motion feel responsive, but overshoots on starts, stops and reversals, and adds jitter. Prediction reduces apparent latency only; it does not change motion-to-photon. The hardware bottlenecks are display refresh and camera exposure/readout; inference, transport, filtering and queueing are software-improvable.
- **Measurement method:** LED driven by a microcontroller in camera view plus a photodiode on the Mac screen, both on one oscilloscope/logic analyzer; report median, p95 and p99 over thousands of events for each interaction type.

## 10. Revised architecture

- **Hand tracking:** MediaPipe Hand Landmarker (full) via LiteRT on iPhone; Core ML port as candidate; Apple Vision as fallback; HaMeR/WiLoR offline only.
- **Camera:** main wide, 1080p binned format at 120 fps (240 fps if exposure allows), fixed exposure ceiling, locked focus at working distance, auto-exposure biased for hands.
- **Placement:** low tilted stand, 15–30° above horizontal, 25–40 cm from interaction zone.
- **iPhone:** capture, inference, ROI tracking, landmark serialization with timestamps.
- **Mac:** clock mapping, filtering (One-Euro or Kalman with kinematic model), prediction, gesture state machines, pinch hysteresis, target snapping, event injection, tap fusion with microphone.
- **Transport:** usbmux wired; Network.framework UDP over Wi-Fi/AWDL wireless.
- **Depth:** scale-invariant 2.5D for gestures; one-time hand-size calibration plus PnP for metric root; asynchronous LiDAR or reference for calibration.
- **Gaze/head:** optional coarse priors only.
- **Surface interaction:** optical localization plus acoustic timing (option E); no IMU dependency.
- **macOS input:** CGEvent (Accessibility permission) under Developer ID distribution and notarization; CoreHID virtual HID only if Apple grants the entitlement; Karabiner-style DriverKit avoided. Mac App Store distribution of system-wide event injection should be treated as unlikely until verified.

### Classification of conclusions

- **Verified capabilities:** usbmuxd/PeerTalk communication in shipped App Store apps;\[10\] Wi-Fi Aware on iOS 26 but not macOS;\[54\] CoreHID virtual devices on macOS 15 with entitlement; AppleSPUHIDDevice ~800 Hz data;\[45\] MediaPipe Hand Landmarker two-hand tracking.
- **Published measurements:** MediaPipe Pixel 6 latencies;\[11\] Qualcomm NPU timing;\[30\] L2CS-Net gaze errors; Toffee bearing error; UbiTap accuracy; fasthamer ~30 FPS on M4; Fast-HaMeR distillation results.\[33\]\[47\]\[55\]\[56\]\[57\]
- **Reasonable engineering conclusions:** optical-plus-acoustic tap fusion; tilted placement; 2.5D pinch; relative pointing plus snapping.
- **Unverified hypotheses:** Ultra Wide frame-rate limits on current models; ANE speed of a MediaPipe Core ML port on iPhone; upward-viewpoint accuracy; ISP delivery latency; usbmux jitter.
- **Not resolvable from literature alone:** per-device format tables, end-to-end latency distributions, fingertip depth error in the target geometry, user-perceived quality versus Vision Pro and Ultraleap.

## Caveats

- Several sources are community repos, forum posts or secondary blogs; claims about Apple behaviour may change with OS updates.
- Latency figures in Section 9 are engineering estimates and must not be reported as measured.
- BRUTUS's findings depend on macOS versions before Apple's patch.
- ghost_pad and DeskTap were not inspected.

## Sources

1. [HIDDriverKit](https://developer.apple.com/forums/tags/hiddriverkit)
2. [developer.apple.com](https://developer.apple.com/forums/thread/726566)
3. [Photos & Camera](https://developer.apple.com/forums/topics/media-technologies/photos-and-camera?page=2&sortBy=lastUpdated)
4. [Take macro photos and videos with your iPhone camera - Apple Support](https://support.apple.com/guide/iphone/take-macro-photos-and-videos-iphfaacf2eb0/ios)
5. [FPS not able to do \> 30 fps for Pro and ProMax models only](https://developer.apple.com/forums/thread/809047)
6. [1080p 240FPS P3 D65](https://developer.apple.com/forums/thread/681431)
7. [iOS: a journey in the USB networking stack](https://www.synacktiv.com/en/publications/ios-a-journey-in-the-usb-networking-stack)
8. [CDC-NCM: add support for Apple's private interface · torvalds/linux@3ec8d75 · GitHub](https://github.com/torvalds/linux/commit/3ec8d7572a69d142d49f52b28ce8d84e5fef9131)
9. [GitHub - rsms/peertalk: iOS and Mac Cocoa library for communicating over USB · GitHub](https://github.com/rsms/peertalk)
10. [Read/Write between Mac and iPhone using libusbmuxd - ios](https://ios.developreference.com/article/17666058/Read+Write+between+Mac+and+iPhone+using+libusbmuxd)
11. [MediaPipe Tasks for AI agents | Google AI Edge | Google for Developers](https://developers.google.com/edge/mediapipe/solutions/agents)
12. [macOS: obtain and verify CoreHID HID Virtual Device capability · Issue #153 · luceat-lux-vestra/crossinput · GitHub](https://github.com/luceat-lux-vestra/crossinput/issues/153)
13. [Core HID](https://developer.apple.com/documentation/corehid)
14. [Developer Tools](https://developer.apple.com/forums/tags/developer-tools?page=8)
15. [GitHub - pqrs-org/Karabiner-DriverKit-VirtualHIDDevice · GitHub](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice)
16. [GitHub - JustinGamer191/Holo · GitHub](https://github.com/JustinGamer191/Holo)
17. [UbiTap: Leveraging Acoustic Dispersion for Ubiquitous Touch Interface on Solid Surfaces](https://yshu.org/paper/sensys18ubitap.pdf)
18. [www.businesswire.com](https://www.businesswire.com/news/home/20210914005966/en)
19. [iPhone 17 (Pro) App Freeze When Changing Ultra-Wide Camera Frame Rate on iOS 26.1](https://developer.apple.com/forums/thread/808479)
20. [What's new in Camera Capture on iPhone 7 ...](https://developer.apple.com/forums/thread/63347?page=2)
21. [Technical Note TN2409: New AV Foundation Camera Features for the iPhone 6 and iPhone 6 Plus](https://developer.apple.com/library/archive/technotes/tn2409/_index.html)
22. [GitHub - envoidshield/webusb-remote-pairing: Browser WebUSB iOS 17+ remote pairing (CDC-NCM, RSD, SRP-3072) · GitHub](https://github.com/envoidshield/webusb-remote-pairing)
23. [CDC-NCM: add support for Apple's private interface](https://patchew.org/linux/20240607074117.31322-1-oleavr@frida.re/)
24. [Flutter MediaPipe Gesture Control: Sub-100ms Latency - DEV Community](https://dev.to/umair24171/flutter-mediapipe-gesture-control-sub-100ms-latency-5dcf)
25. [Detect Body and Hand Pose with Vision - WWDC20 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2020/10653/)
26. [Entitlements](https://developer.apple.com/forums/tags/entitlements/?page=3)
27. [GitHub - NikoPicello/WiLoR: WiLoR: End-to-end 3D hand localization and reconstruction in-the-wild · GitHub](https://github.com/NikoPicello/WiLoR)
28. [HandVQA: Diagnosing and Improving Fine-Grained Spatial Reasoning about Hands in Vision-Language Models](https://arxiv.org/pdf/2603.26362)
29. [GitHub - saqib22/3D\_Hand\_Keypoint\_Detection: Modified the InterHand2.6M for 3D hand detection on custom images for pose estimation using a Single RGB Image. · GitHub](https://github.com/saqib22/3D_Hand_Keypoint_Detection)
30. [MediaPipe-Hand-Detection - Qualcomm AI Hub](https://aihub.qualcomm.com/models/mediapipe_hand)
31. [WiLoR: End-to-end 3D Hand Localization and Reconstruction in-the-wild](https://www.alphaxiv.org/abs/2409.12259)
32. [WiLoR: End-to-end 3D Hand Localization and Reconstruction in-the-wild](https://arxiv.org/html/2409.12259v2)
33. [fasthamer · PyPI](https://pypi.org/project/fasthamer/0.8.1/)
34. [Hand landmarks detection guide | Google AI Edge | Google AI for Developers](https://ai.google.dev/edge/mediapipe/solutions/vision/hand_landmarker)
35. [Multi-view Hand Reconstruction with a Point-Embedded Transformer](https://arxiv.org/pdf/2408.10581)
36. [DF-Mamba: Deformable State Space Modeling for 3D Hand Pose Estimation in Interactions](https://arxiv.org/pdf/2512.02727)
37. [DexYCB: A Benchmark for Capturing Hand Grasping of Objects Yu-Wei Chao1 Wei](https://arxiv.org/pdf/2104.04631)
38. [AnyHand: A Large-Scale Synthetic Dataset for RGB(-D) Hand Pose Estimation](https://arxiv.org/html/2603.25726v3)
39. [GitHub - kyrixdev/plaudit: Clap, snap or knock to control your Windows PC · GitHub](https://github.com/kyrixdev/plaudit)
40. [Release Holo 0.1.0 · JustinGamer191/Holo · GitHub](https://github.com/JustinGamer191/Holo/releases/tag/v0.1.0)
41. [1 Toffee: Enabling Ad Hoc, Around-Device Interaction](https://chrisharrison.net/projects/toffee/ToffeeCMU.pdf)
42. [RTDS: Real-Time Discussion Statistics](https://ktfoerster.github.io/paper/2016-mum-paper.pdf)
43. [Toffee](https://dx.doi.org/10.1145/2628363.2628383)
44. [Acustico: Surface Tap Detection and Localization using Wrist ...](https://www.jungong.me/pdfs/Acustico.pdf)
45. [Et Tu, MacBook? Unprivileged Keystroke Inference and Context Profiling via the Built-in IMU Side Channel](https://arxiv.org/pdf/2609.21569)
46. [GitHub - olvvier/apple-silicon-accelerometer: reading the undocumented mems accelerometer + gyroscope on apple silicon macbooks via iokit hid · GitHub](https://github.com/olvvier/apple-silicon-accelerometer)
47. [\[2203.03339\] L2CS-Net: Fine-Grained Gaze Estimation in Unconstrained Environments](https://arxiv.org/abs/2203.03339)
48. [Gaze Estimation for Human-Robot Interaction: Analysis Using the NICO Platform](https://arxiv.org/html/2509.24001v1)
49. [Exploring Transfer Learning for Gaze Estimation: A Study on Model Adaptability](https://www.mdpi.com/2076-3417/16/9/4540)
50. [rsms/peertalk](https://deepwiki.com/rsms/peertalk)
51. [TN3111: iOS Wi-Fi API overview](https://developer.apple.com/documentation/technotes/tn3111-ios-wifi-api-overview)
52. [Research: native nearby links, Wi-Fi Aware, Android direct/hotspot and reliable fallback · Issue #116 · raiseCatError/meowdisplay · GitHub](https://github.com/raiseCatError/meowdisplay/issues/116)
53. [How does Wi-Fi Aware work?](https://www.offlineprotocol.com/learning/resilience/how-does-wi-fi-aware-work)
54. [macOS 26 (Tahoe) lacks Wi‑Fi Aware support — any roadmap or plans?](https://developer.apple.com/forums/thread/787701)
55. [(PDF) ALTo: Ad Hoc High-Accuracy Touch Interaction Using Acoustic Localization](https://www.researchgate.net/publication/353941102_ALTo_Ad_Hoc_High-Accuracy_Touch_Interaction_Using_Acoustic_Localization)
56. [GitHub - hunainahmedj/Fast-HaMeR · GitHub](https://github.com/hunainahmedj/Fast-HaMeR)
57. [UbiTap: Leveraging Acoustic Dispersion for Ubiquitous Touch Interface on Solid Surfaces - Microsoft Research](https://www.microsoft.com/en-us/research/publication/ubitap-leveraging-acoustic-dispersion-for-ubiquitous-touch-interface-on-solid-surfaces/)
