# AirPods in Air Control: head pose, spatial sound, and a screen that behaves like a window

The biggest "how is it doing that" moment does not come from the AirPods. It comes from a head-coupled "window" view that uses the Mac's own camera to track the eyes. The AirPods add two things on top of that. First, head-tracked spatial sound that stays fixed to objects on screen, including one held in your hand. Second, cheap head gestures: coarse head-yaw targeting, nod/shake, and in-ear presence. They cannot stand in for gaze. They report orientation only, at 25–50 Hz, and yaw drifts. Their audio path adds about 126 ms, which is too slow for click confirmation.

## TL;DR
- **Build the "window" first, using the Mac camera, not the AirPods.** Off-axis projection needs eye *position*, and `CMHeadphoneMotionManager` gives orientation only. Apple's Vision framework (or MediaPipe Face Landmarker) on the MacBook camera is the right sensor. Classic studies found head coupling cut 3D-task errors from 22% to 3.2% (1.3% with stereo). Head-tracking lag mattered much less than hand-tracking lag.
- **AirPods are a good audio display and a weak pointer.** PHASE, `AVAudioEnvironmentNode` and `AUSpatialMixer` support head-tracked, personalised spatial audio on macOS 15+. Both features are gated behind entitlements (`com.apple.developer.coremotion.head-pose`, `…spatial-audio.profile-access`); you can avoid the first by rotating the listener yourself. Bluetooth output latency (about 126 ms on AirPods Pro 2) rules out sound as the main pinch confirmation. It works well for continuous, positional cues.
- **AirPods head pose is a coarse "which window" signal, not gaze.** Head-only pointing is accurate in headsets (0.32° mean error), but those systems have drift-free optical head tracking. AirPods yaw has no absolute reference and drifts, and on a laptop people move their eyes, not their heads. Use it for left/right/second-display selection, re-anchor it with the camera, and commit with a pinch.

## Key Findings

### 1. AirPods head tracking as a sensor

**Documented / measured by others**
- **API and platforms.** Apple's WWDC23 session "What's new in Core Motion" (10179) states that `CMHeadphoneMotionManager` came to macOS 14, after iOS/iPadOS 14. It streams `CMDeviceMotion` from "audio products that support spatial audio with dynamic head tracking, like AirPods Pro".\[1\]
  - Exposed fields: attitude (quaternion), rotation rate, user acceleration and gravity, plus `SensorLocation` (left or right bud). Data comes from one bud at a time.\[2\]
  - The delegate fires connect/disconnect when buds go in or out of the ear (with Automatic Ear Detection on).\[3\]
  - The header marks the class available on macOS 14 and unavailable on visionOS. `CMMotionManager` is unavailable on macOS.\[4\]
- **Models.** Any AirPods with dynamic head tracking. Apple's AirPods User Guide page "Control Spatial Audio and head tracking" lists them: "AirPods 3, AirPods 4, AirPods 5, AirPods Pro, and AirPods Max use Spatial Audio and head tracking."
- **No position.** Orientation and acceleration only. Third-party projects (e.g. airpod-pose-estimate, MousePods) confirm there is no leaning or translation signal and no way to tell "turned head" from "turned body".\[5\]\[6\]
- **Update rate is undocumented and cannot be set** (there is no interval property).\[2\]
  - Reported values: about 25 Hz in many projects; **50 Hz** measured on AirPods Pro 3 under macOS in a pull request to an Insta360 desktop app.\[4\]\[7\]\[8\]
  - Reading the raw Bluetooth channel on Linux, MousePods measured about 100 Hz on AirPods Pro 2/3 and up to about 210 Hz on AirPods 3.\[6\] Apple's API delivers less than the buds sense.
- **Latency:** undocumented.\[2\] I found no published end-to-end measurement.
- **Microphone kills motion.** If the AirPods are the selected *input* device on macOS, they switch to hands-free mode and `CMHeadphoneMotionManager` delivers nothing: no connect event and no samples. Switching input back to the built-in mic restored 50 Hz (same pull request).\[8\]
- **Drift.**
  - Pitch and roll are referenced to gravity and do not drift. Yaw has no usable magnetometer reference and does drift (MousePods docs).\[9\]
  - In the FaceOri study (arXiv 2203.10553), an earphone IMU tracked yaw with a median absolute error of **17.2°** versus **4.9°** for pitch, "even with the reference calibration provided by the magnetometer".\[10\]
  - A "1–2° per minute" yaw-drift figure circulates on a hobby site with no stated method.\[11\] Treat it as unverified.

**Head pose versus gaze for targeting (all from headsets with optical head tracking)**
- Kytö et al., CHI 2018 "Pinpointing": head-only selection mean error **0.32°** versus **2.42°** for eye-only.\[12\] Eye gaze was faster; head was more accurate.\[13\]
- Hansen et al., COGAIN 2018 (41 participants, HMD): throughput mouse > head **2.47 bits/s** > gaze **2.13 bits/s**. Error rate 0.26% for head versus 1.53% for gaze. Head pointing was rated more physically demanding.\[14\]\[15\]
- Minakata et al., ETRA 2019: head pointing **3.40 bits/s** versus mouse 3.87 versus gaze 2.55. That is 12% below the mouse.\[13\]\[16\]
- **How products combine them:**
  - HoloLens defines "head-gaze and commit" (commit by air tap, voice or clicker). Microsoft warns that on HoloLens 2, head-gaze "is best paired with any commit input that isn't air tap", because air tap conflicts with far hand rays.\[17\]\[18\]
  - Vision Pro's look-and-pinch descends from Pfeuffer et al., "Gaze + Pinch Interaction in Virtual Reality" (SUI 2017). Its principle is "the eyes select, the hands manipulate", and the hands can be anywhere.\[19\]\[20\]
  - I did not gather a primary source for Quest's head/gaze + pinch model.

**Inference for Air Control**
- A 14" MacBook screen at about 50 cm spans only about 30° horizontally. People scan that range mostly with their eyes, so head yaw tells you little about which window they are looking at.
- Head yaw becomes useful when the head really turns: a second display, or the left/right half of an ultrawide. One macOS developer moves focus between monitors from camera head pose alone, calibrated per screen (dev.to).\[21\]
- So: **partly**. Use "head-biased" targeting. Head yaw and pitch narrow the candidates to a display or half-screen, the hand pointer picks the exact target, and the pinch commits.
- Re-zero AirPods yaw continuously against the Mac camera's face yaw. The camera is drift-free but slower and noisier; the AirPods are smooth but drift. Fusing them is simple: a complementary filter with a time constant of a few seconds.

| Idea | Feasible? | API | Wow | Effort |
|---|---|---|---|---|
| "Look at a window, pinch" with AirPods instead of eyes | **Partly**: display or half-screen granularity, not window-level on one laptop screen | `CMHeadphoneMotionManager` + Vision face yaw for re-anchoring | Medium | 3–5 days |
| True gaze from AirPods | **No**: no eye data, no position | — | — | — |

### 2. Head-coupled perspective ("fish tank VR") on the MacBook screen

**Documented / measured by others**
- **Origin.** Ware, Arthur & Booth, "Fish tank virtual reality" (CHI '93). In a tree-tracing task, error rates were **22%** for a static picture, **14.7%** with stereo alone, **3.2%** with head coupling alone, and **1.3%** with both.\[22\]\[23\] The authors concluded head coupling is probably more important than stereo for 3D visualisation.\[24\]\[25\]
- **Lag.**
  - Arthur's 1993 UBC thesis (the same experiments as the TOIS paper) found "serious degradation in response times as lag is increased, even at relatively low lags of approximately 200 milliseconds". Frame rate mattered less than tracker lag.\[26\]\[27\]
  - Ware & Balakrishnan, TOCHI 1994: head-tracker lag (114, 214 and 364 ms) had **no significant effect** on reaching, while **hand lag was critical**.\[28\]\[29\] They advise input devices "ideally less than 50 msec" of lag and note that 10 Hz rendering adds about 175 ms of effective lag.\[30\]
  - Caveat: their subjects barely moved their heads,\[30\] and these are task-performance results, not a threshold at which the illusion breaks. I found no primary source giving a perceptual latency threshold or a required head-position accuracy.
- **Later evidence on what matters.** Kongsilp & Dailey (Presence, 2018) found that fish-tank users "rely on stereopsis for depth perception… more than they do on motion parallax".\[31\] A monoscopic laptop window will feel less deep in person than it looks on video.
- **Johnny Lee's Wii Remote demo (Dec 2007):** "a 1024x768 camera with built-in hardware for IR blob tracking of up to 4 points at 100Hz", with a 45° field of view. A head-mounted pair of IR LEDs supplied the head position.\[32\] In later slides Lee suggests the true sensor is 128×96 with sub-pixel output.\[33\]
- **Current webcam descendants** all use MediaPipe Face Landmarker plus Kooima's generalised off-axis projection in the browser. Examples:
  - axeljaeger/head-coupled-perspective (model about 3.7 MB, with MacBook screen presets);\[34\]
  - World Labs' "Off-Axis Projection" Gaussian-splat demo by Ian Curtis;\[35\]
  - window3D, which adds red/cyan anaglyph stereo from the tracked eye midpoint plus or minus half the eye spacing.\[36\]
- Google's Project Starline paper (Lawrence, Goldman et al., ACM TOG 40(6), 2021) reports "a tracking latency of approximately 33 ms", hidden by extrapolating 3D eye positions, from a tracker that combines facial landmarks, triangulation and double exponential filtering "to yield accurate predictions at 120Hz". It warns that "large lag can even cause stereo reversal".
- **What tracks the head on our hardware:**
  - ARKit face tracking does not exist on macOS.
  - The iPhone's TrueDepth camera faces the desk in our setup, so it is unusable.
  - macOS Vision: `VNDetectFaceRectanglesRequest` revision 3 returns continuous roll, yaw and pitch (pitch since macOS 12).\[21\]\[37\] `VNDetectFaceLandmarksRequest` revision 3 returns a 76-point layout "with accurate pupil detection" (WWDC21 session 10040).\[38\]\[39\]\[40\]
  - Apple publishes **no runtime or accuracy figures** for these on a Mac.

**Inference**
- **The sensor is the MacBook camera.** Eye position (x, y from the pupil midpoint; z from eye spacing or iris size) drives the frustum.
- **AirPods help only at the margins.** Their gyro can predict head motion 30–60 ms ahead to hide camera latency (Starline-style extrapolation), and can keep the view stable for a few hundred ms when the face is briefly lost. Acceleration cannot be integrated into position for longer than a fraction of a second.
- **Budget:** aim for under 50 ms motion-to-photon on the head path. The 1994 data suggest head lag is forgiving. Hand-to-cursor lag is not: your 12–18 ms iPhone path is the asset to protect.
- **Failure modes:**
  - one viewer only, and a second face in frame steals tracking;\[36\]\[41\]
  - wrong screen size or camera field of view, which makes the scene "swim";
  - low light, where auto-exposure drops the camera frame rate;
  - glasses and reflections;
  - no stereo, so the effect is weaker in person than on video;
  - the lid angle changes the camera-to-screen geometry, so calibrate it or read the hinge sensor.
- **Why it suits Air Control:** your hands are already tracked in 3D. If the iPhone's frame is calibrated to the screen, a hand pushing "into" the window can occlude, grab and cast shadows on objects that sit behind the glass. That combination is the actual "how is it doing that" moment.

| Idea | Feasible? | API | Wow | Effort |
|---|---|---|---|---|
| Window view from Mac camera | **Yes** | AVCaptureSession + Vision (`VNDetectFaceLandmarksRequest` rev 3) or MediaPipe Face Landmarker; Metal off-axis projection | **High** | 1–2 weeks |
| Window view from AirPods alone | **No**: no position | — | — | — |
| Camera + AirPods fusion | **Partly**: latency hiding and dropout bridging only | Vision + `CMHeadphoneMotionManager` | Small extra gain | +3–5 days |

### 3. Spatial audio as feedback

**Documented**
- **Three Apple paths render head-tracked spatial audio on macOS 15+,** according to Apple's "Personalizing spatial audio in your app" as summarised in a third-party GitHub issue:
  - PHASE: `PHASEListener.automaticHeadTrackingFlags`;\[42\]
  - `AVAudioEnvironmentNode.isListenerHeadTrackingEnabled`;\[42\]
  - `AUSpatialMixer`: `kAudioUnitProperty_SpatialMixerEnableHeadTracking`.\[42\]
- **Entitlements.** Apple's entitlement list includes `com.apple.developer.coremotion.head-pose` and `com.apple.developer.spatial-audio.profile-access` (personalised HRTF).\[43\]
- **Entitlement limits, in practice:**
  - In a Developer ID build signed without a provisioning profile, `isListenerHeadTrackingEnabled` "did nothing" (rubycatco/plinth pull request).\[44\]
  - Another developer states the head-pose entitlement "is not granted to ordinary developer accounts" (spatialize-stereo README).\[45\]
  - One forum report says the profile-access entitlement was rejected at signing on iOS 17.\[46\]
  - I could not confirm Apple's granting policy. **Treat both entitlements as a risk to test in week one.**
- **Mono only.** `AVAudioEnvironmentNode` spatialises mono inputs only, not stereo.\[45\]
- **A shipping example.** At WWDC26, CD PROJEKT RED said Cyberpunk 2077 on Mac uses Apple's spatial audio APIs via AVAudioEngine for head-tracked audio with AirPods, on by default.\[47\] So a shipping Mac app can do it.
- **Personalised Spatial Audio** profiles sync to Macs on macOS 13 and later (Apple Support).\[48\]
- **Output latency.** Stephen Coyle measured tap-to-sound on iPad: AirPods Pro 2 **126 ms**, first-generation AirPods Pro 167 ms, built-in speakers **83 ms**. He concluded that up to two-thirds of the delay happens before Bluetooth, and that AirPods Pro 2 are still too slow for "snappy" audio feedback.\[49\] I found no rigorous Mac-specific measurement; vendor figures from 45 to 160 ms are not trustworthy.\[50\]\[51\]
- **Research on audio instead of haptics in mid-air interaction:**
  - Cornelio Martinez et al., "Agency in Mid-air Interfaces" (CHI 2017): auditory and haptic outcomes produced intentional binding (a measurable sense of agency) for touchless gestures; visual outcomes did not.\[52\]
  - Freeman, Brewster & Lantz ("Do That, There", CHI 2016) gave "Geiger counter" feedback, with intervals between pulses (70–370 ms) mapped to distance from the sensing sweet spot. Users found the spot accurately (51–80 mm) and quickly (3.7 s).
  - Shakeri et al. (AutoUI 2017, CHI 2018) found auditory feedback suitable for in-car mid-air gestures.\[53\]
  - Evangelou et al. (AutomotiveUI 2024, 30 participants, driving simulator) found "the implicit feeling of SoA was much stronger with mid-air haptic feedback as compared to audio", with no difference in explicit judgements of agency. Audio helps, but it is not a full substitute.

**Inference**
- **The cleanest route around the entitlement:** don't use automatic head tracking. Read `CMHeadphoneMotionManager`, which needs only a motion usage string as far as I found, and rotate the PHASE listener or `AVAudioEnvironmentNode` listener yourself at 25–50 Hz. You lose Apple's fused iPhone/Mac-plus-headset tracker, but you keep control. The personalised HRTF probably still needs `profile-access`.
- **A hand-held object can audibly follow the hand: yes.** Feed the 240 Hz hand position into the source position. The roughly 126 ms Bluetooth delay is fine for a continuous sound that moves smoothly: a hum that follows the hand, or a texture that rises in pitch as the fingers close. It is not fine for a discrete click.
- **Use the AirPods for continuous, positional sound. Use the MacBook speakers or the visuals for the pinch click,** and accept that the speakers are not spatial.
- **A direct fix for your 1 cm pinch ambiguity:** a continuous "closing" tone whose pitch tracks fingertip distance. Users learn to hear the difference between "almost" and "closed". This adds to the visual cue, not replaces it.

| Idea | Feasible? | API | Wow | Effort |
|---|---|---|---|---|
| Sounds anchored to on-screen/behind-glass objects, head-tracked | **Yes** (manual listener rotation); automatic needs entitlement | PHASE / `AVAudioEnvironmentNode` + `CMHeadphoneMotionManager` | **High** with the window view | 3–5 days |
| Held object audibly moves with hand | **Yes** | Same; source position from iPhone hand stream | Medium-high | 2 days on top |
| Personalised HRTF | **Partly**: entitlement-gated | `com.apple.developer.spatial-audio.profile-access` | Low (subtle) | Unknown (approval) |
| Audio as primary pinch confirmation | **No** (latency) | — | — | — |

### 4. Other AirPods inputs

**Documented**
- **Head nods and shakes.** Since iOS 18 and macOS Sequoia, AirPods Pro 2 and AirPods 4 (H2 chip) can answer Siri, calls and notifications by nodding or shaking, recognised by machine learning on the H2 chip (Apple firmware release notes via Apple Community; AppleInsider).\[54\]\[55\]\[56\] I found **no public API** that delivers these events to third-party apps; one claim otherwise came from a low-quality source.\[57\]
- **In-ear detection** is exposed indirectly: `CMHeadphoneMotionManagerDelegate` connect/disconnect fires on insertion and removal (WWDC23).\[3\]
- **Stem clicks on iOS 26** reach third-party apps only as camera capture events through `AVCaptureEventInteraction` (H2 AirPods; WWDC25 session 253). The system sends them only to apps actively using the camera.\[58\]
- **Microphones** work as ordinary audio input. On macOS, selecting them switches the AirPods to hands-free mode, which drops audio quality and stops head motion (see §1).

**Inference**
- **Nod/shake:** write your own detector from the rotation-rate stream. A nod is pitch swinging down and back; a shake is yaw oscillating.\[5\] Even at 25 Hz this works well enough for yes/no confirmation dialogs.
- **Stem press as a "commit" or clutch:** on macOS the only route I know is `MPRemoteCommandCenter` (play/pause, next and previous track) while your app is the Now Playing app. I did not verify its latency or reliability, and it conflicts with the user's media.
- The iOS 26 capture-event route is interesting because the iPhone app *is* a camera app. But the AirPods would have to be connected to the iPhone, not the Mac, which conflicts with Mac spatial audio. Test it, but don't plan around it.
- **Voice and non-speech sounds:** use the **MacBook microphones**, not the AirPods, to keep head motion alive. Use Apple's Speech and SoundAnalysis frameworks for things like a "snap" or "click" confirmation.
- **In-ear presence:** use it to switch modes. AirPods in means spatial audio plus head bias on; out means visual-only.

| Idea | Feasible? | API | Wow | Effort |
|---|---|---|---|---|
| Nod = confirm, shake = cancel | **Yes** (own detector) | `CMHeadphoneMotionManager` | Medium | 2–3 days |
| System nod/shake events | **No** public API found | — | — | — |
| Stem press as commit/clutch | **Partly**: media-key route only on macOS | `MPRemoteCommandCenter` | Low-medium | 1–2 days to test |
| In-ear presence → mode switch | **Yes** | `CMHeadphoneMotionManagerDelegate` | Low | <1 day |
| AirPods mic for voice | **Partly**: kills head motion | Use Mac mics instead | — | — |

## Recommendations: ranked shortlist

| # | Build | Expected effect | Effort | Main risk |
|---|---|---|---|---|
| 1 | **Head-coupled window** from the Mac camera (Vision or MediaPipe eye position → Metal off-axis projection), with iPhone-tracked hands reaching "into" it | The headline demo: objects behind and in front of the glass that the hand can touch | 1–2 weeks (plus iPhone-to-screen calibration) | Camera latency and jitter make the scene swim; one viewer; weaker in person than on video (no stereo) |
| 2 | **Head-tracked spatial audio anchored to window objects**, listener rotated manually from `CMHeadphoneMotionManager`; a held object hums from the hand's position | Sound stays put when you turn your head; objects "live" in the room | 3–5 days | Entitlement policy for automatic tracking and HRTF; about 126 ms Bluetooth delay |
| 3 | **Continuous "closing" tone** tied to fingertip distance, plus a visual cue | Directly addresses the 1 cm pinch ambiguity; adds a sense of agency (CHI 2017) | 2 days | Annoyance and fatigue; latency makes it a trend cue, not a trigger |
| 4 | **Head-biased targeting** (AirPods yaw/pitch, re-zeroed by camera face yaw) to pick display or half-screen, then pinch | Feels like "look and pinch" on multi-display setups | 3–5 days | Yaw drift; on a single laptop screen, eyes move instead of the head, so the gain is small |
| 5 | **Nod/shake confirm + in-ear mode switch** | Hands stay in the air for yes/no; tidy mode handling | 2–3 days | False positives from ordinary head motion; 25 Hz rate |
| 6 | Camera + AirPods fusion for the window (gyro prediction) | Hides 30–60 ms of camera lag during quick head turns | 3–5 days | Gain may be too small to notice; motion stops if the AirPods mic is selected |

## Caveats
- The AirPods motion rate (25 vs 50 Hz), latency and drift come from third-party measurements. Apple documents none of them. Measure on your own hardware first: rate, timestamp jitter, and yaw drift over 10 minutes.
- Head-versus-gaze accuracy figures come from headsets with drift-free optical tracking. They are an upper bound for AirPods.
- I found no Apple-published runtime or accuracy figures for Vision face pose on a Mac, and no primary source for a perceptual latency threshold in head-coupled displays. The 1993–94 numbers are task-performance results.
- Entitlement availability for automatic head tracking and personalised HRTF comes from developer reports, not from Apple policy text.
- I did not verify Quest's head/gaze + pinch model, or `MPRemoteCommandCenter` behaviour with AirPods on current macOS.

## Sources

1. [View in English](https://developer.apple.com/videos/play/wwdc2023/10179)
2. [Facts of CMHeadphoneMotionManager on macOS · Issue #3 · andreaspitzer/subvox · GitHub](https://github.com/andreaspitzer/subvox/issues/3)
3. [What’s new in Core Motion](https://wwdcnotes.com/documentation/wwdc23-10179-whats-new-in-core-motion/)
4. [GitHub - mcpeixoto/MotionCues: Vehicle Motion Cues for macOS — dots at the screen edges move with the car's real acceleration to reduce motion sickness. Menu-bar app plus an iPhone sensor companion. Swift/SwiftUI, no telemetry, no dependencies. · GitHub](https://github.com/mcpeixoto/MotionCues)
5. [GitHub - changtimwu/airpod-pose-estimate: Head-pose estimation from AirPods motion sensors: Swift capture tool + Python pose pipeline, gesture stubs, and hardware-free synthetic mode · GitHub](https://github.com/changtimwu/airpod-pose-estimate)
6. [GitHub - starman-tech/Mousepods: Your AirPods are a mouse: AirPods 3 head tracking on Linux, and the first public documentation of Apple RemoteHID (HID over AACP) · GitHub](https://github.com/starman-tech/mousepods)
7. [Teleoperate a myCobot 280 Robotic Arm with AirPods Pro - Hackster.io](https://www.hackster.io/Elephant-Robotics-Official/teleoperate-a-mycobot-280-robotic-arm-with-airpods-pro-ca4cd9)
8. [feat(camera): steer the gimbal with AirPods head tracking by ibraschwan · Pull Request #13 · Ripwords/insta360-luna-ultra-desktop · GitHub](https://github.com/Ripwords/insta360-luna-ultra-desktop/pull/13)
9. [mousepods/docs/SIMS.md at main · starman-tech/mousepods · GitHub](https://github.com/starman-tech/mousepods/blob/main/docs/SIMS.md)
10. [FaceOri: Tracking Head Position and Orientation Using Ultrasonic Ranging on Earphones](https://arxiv.org/pdf/2203.10553)
11. [Head-Tracked Stereo Pan Lab](https://makerportal.ai/lab/head-tracked-stereo-pan)
12. [(PDF) Pinpointing: Precise Head- and Eye-Based Target Selection for Augmented Reality](https://www.researchgate.net/publication/323970135_Pinpointing_Precise_Head-_and_Eye-Based_Target_Selection_for_Augmented_Reality)
13. [Pointing by Gaze, Head, and Foot in a Head-Mounted Display](https://www.yorku.ca/mack/etra2019a.html)
14. [A Fitts’ Law Study of Click and Dwell Interaction by Gaze, Head](https://www.yorku.ca/mack/etra2018.pdf)
15. [(PDF) A Fitts' law study of click and dwell interaction by gaze, head and mouse with a head-mounted display](https://www.researchgate.net/publication/325481052_A_Fitts%27_law_study_of_click_and_dwell_interaction_by_gaze_head_and_mouse_with_a_head-mounted_display)
16. [(PDF) Pointing by gaze, head, and foot in a head-mounted display](https://www.researchgate.net/publication/333502868_Pointing_by_gaze_head_and_foot_in_a_head-mounted_display)
17. [Gaze and commit - Mixed Reality](https://learn.microsoft.com/en-us/windows/mixed-reality/design/gaze-and-commit)
18. [Geistlich MR Access Guide & Instructions With Microsoft HoloLens 2 -](https://static1.squarespace.com/static/6399f1ee00ae995d3fd1d250/t/647de0673101e81f55e92b0c/1685971049547/Geistlich-HoloLens-2-User-Guide.pdf)
19. [DEPARTMENT: SPATIAL INTERFACES Design Principles and Challenges for Gaze +](https://eprints.lancs.ac.uk/id/eprint/223408/1/CGA_24_Design_Principles_2_.pdf)
20. [Design Principles & Issues for Gaze and Pinch Interaction](https://medium.com/antaeus-ar/design-principles-issues-for-gaze-and-pinch-interaction-a95e251169ae)
21. [Moving focus and cursor between monitors with head pose on macOS - DEV Community](https://dev.to/arefbhrn/moving-focus-and-cursor-between-monitors-with-head-pose-on-macos-780)
22. [Fish tank virtual reality](https://www.semanticscholar.org/paper/Fish-tank-virtual-reality-Ware-Arthur/7be7d7e823a7a9ecb1da28f6e05af4f65b9c06c1)
23. [Fish tank virtual reality](https://dl.acm.org/doi/10.1145/169059.169066)
24. [(PDF) Fish tank virtual reality](https://www.researchgate.net/publication/221517266_Fish_tank_virtual_reality)
25. [(PDF) Enhancing fish tank VR](https://www.researchgate.net/publication/2857656_Enhancing_fish_tank_VR)
26. <https://scispace.com/pdf/3d-task-performance-using-head-coupled-stereo-displays-26ycdzu1yn.pdf>
27. [\[PDF\] Subjective Usefulness of CAVE and Fish Tank VR Display Systems for a Scientific Visualization Application](https://www.semanticscholar.org/paper/Subjective-Usefulness-of-CAVE-and-Fish-Tank-VR-for-Demiralp-Laidlaw/47440327f3f2e632568d0fbda94c589304d9c2d3)
28. [Reaching for objects in VR displays: lag and frame rate: ACM Transactions on Computer-Human Interaction: Vol 1, No 4](https://dl.acm.org/doi/10.1145/198425.198426)
29. [(PDF) Reaching for Objects in VR Displays: Lag and Frame Rate](https://www.researchgate.net/publication/2458568_Reaching_for_Objects_in_VR_Displays_Lag_and_Frame_Rate)
30. <https://www.dgp.toronto.edu/~ravin/papers/tochi94_lag.pdf>
31. [User Behavior and the Importance of Stereo for Depth Perception in Fish Tank Virtual Reality](https://direct.mit.edu/pvar/article/27/2/206/96076/User-Behavior-and-the-Importance-of-Stereo-for)
32. [Procrastineering - Project blog for Johnny Chung Lee: 2007](http://procrastineering.blogspot.com/2007/)
33. [Johnny Chung Lee Carnegie Mellon University May 2008 Interaction Techniques](http://gotocon.com/dl/jaoo_aus2008/slides/JohnnyLee_wiimote.pdf)
34. [GitHub - axeljaeger/head-coupled-perspective · GitHub](https://github.com/axeljaeger/head-coupled-perspective)
35. [Off-Axis Projection](https://worldlabs.ai/labs/showcase/off-axis)
36. [GitHub - michaeljohnsontv/window3D: Ultra-wide monitor with red-cyan glasses to look at 3D from a webpage · GitHub](https://github.com/michaeljohnsontv/window3D)
37. [GitHub - sreejithkmenon/face-pose-segmentation · GitHub](https://github.com/sreejithkmenon/face-pose-segmentation)
38. [Detect people, faces, and poses using Vision - WWDC21 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2021/10040/)
39. [objc2\_vision - Rust](https://docs.rs/objc2-vision/latest/objc2_vision/)
40. [Applying Matte Effects to People in Images and Video](https://developer.apple.com/documentation/vision/applying-matte-effects-to-people-in-images-and-video?changes=_3_10)
41. [GitHub - Obycodez55/funsies: Head-tracked 3D in the browser: your webcam follows your head and the scene shifts like a window (MediaPipe + Three.js off-axis projection). · GitHub](https://github.com/Obycodez55/funsies)
42. [macOS のプレビュー再生で、5.1/7.1 を AirPods の空間オーディオ（ヘッドトラッキング）で聞けるようにする · Issue #3799 · b-editor/beutl · GitHub](https://github.com/b-editor/beutl/issues/3799)
43. [Entitlements](https://developer.apple.com/documentation/bundleresources/entitlements)
44. [Temper knocks by hour and season, place them across displays, add a mallet key, and ring the scroll fish in ink and calls in full by ya-luotao · Pull Request #35 · rubycatco/plinth · GitHub](https://github.com/rubycatco/plinth/pull/35)
45. [GitHub - mabdmay/spatialize-stereo: Play ordinary stereo music as if it were coming from a speaker across the room - a reverse-engineered Apple Spatialize Stereo, as a web app and a native iOS app with AirPods head tracking. · GitHub](https://github.com/mabdmay/spatialize-stereo)
46. [Spatial audio personalised profile access entitlement "not available on iOS"](https://developer.apple.com/forums/thread/772104)
47. [Bringing Cyberpunk 2077 to Mac - WWDC26 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2026/356/)
48. [Control Spatial Audio and head tracking](https://support.apple.com/mr-in/guide/airpods/control-spatial-audio-and-head-tracking-dev00eb7e0a3/26/web/26)
49. [AirPods Pro 2 Audio Latency - Stephen Coyle](https://stephencoyle.net/airpods-pro-2)
50. [AirPods Pro 2 Latency & Codec Guide — Bluetooth Audio Delay in ms](https://onlineaudiotest.com/devices/airpods-pro-2/)
51. [Best Earbuds for MacBook Users: 2026 Testing & Latency Guide](https://trendytechreviews.com/use-cases/the-best-earbuds-for-macbook-users/)
52. [(PDF) Agency in Mid-air Interfaces](https://www.researchgate.net/publication/316652097_Agency_in_Mid-air_Interfaces)
53. [(PDF) May the Force Be with You: Ultrasound Haptic Feedback for Mid-Air Gesture Interaction in Cars](https://www.researchgate.net/publication/327634708_May_the_Force_Be_with_You_Ultrasound_Haptic_Feedback_for_Mid-Air_Gesture_Interaction_in_Cars)
54. [How to enable head gestures in AirPods Pr… - Apple Community](https://discussions.apple.com/thread/255755219)
55. [Hands on: All the new features AirPods Pro get in iOS 18](https://appleinsider.com/articles/24/09/17/hands-on-all-the-new-features-airpods-pro-get-in-ios-18)
56. [AirPods Are Getting Even Better Thanks to iOS 18 \<\< Apple Airpods :: Gadget Hacks](https://airpods.gadgethacks.com/how-to/airpods-are-getting-even-better-thanks-ios-18-0385557/)
57. [AirPods Siri Interactions on iOS - PC Outlet](https://pcoutlet.com/parts/headphones/airpods-siri-interactions-on-airpods-in-ios-18)
58. [Enhancing your camera experience with capture controls - WWDC25 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2025/253/)
