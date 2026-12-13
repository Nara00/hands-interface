# Ultra-Low-Latency Spatial Interaction System for macOS

## Executive conclusion and evidence standard

The brief asks a harder question than “can an iPhone track hands?”: it asks which architecture can make spatial input feel closer to a conventional input device than to a gesture-recognition demo, while using existing Apple consumer hardware. That means optimising the **entire control loop**—capture, estimation, transport, prediction, intent, macOS injection and display—not merely maximising model accuracy. It also means rejecting sensors that add interesting signals but worsen tail latency or failure behaviour. This report follows that standard across all of the requested sensing, tracking, distributed-processing, transport, fusion, interaction, macOS-integration and evaluation topics. fileciteturn0file0

I use four evidence labels throughout:

| Label | Meaning |
|---|---|
| **[V] Verified** | Capability documented by Apple or directly visible in an implementation/API. |
| **[P] Published** | Measurement or result reported in a paper or reproducible research system. |
| **[E] Engineering estimate/target** | Derived quantity or proposed performance requirement, not a claimed measurement. |
| **[H] Hypothesis** | Plausible but must be experimentally validated on the target hardware. |

The recommended architecture is **hybrid, but heavily phone-local**: use one rear iPhone Pro RGB camera as the authoritative high-rate hand sensor; run a specialised two-stage hand tracker on the iPhone; transmit timestamped landmarks, uncertainty and motion state—not video—to the Mac over a direct Network.framework peer-to-peer path; maintain the authoritative interaction state, sensor fusion, prediction and intent engine on the Mac; and inject conventional mouse/button/wheel semantics using the lowest-level supported macOS mechanism available. Apple’s own Vision Pro architecture is useful conceptually because ARKit exposes both asynchronous hand updates and a predicted-hand-anchor API intended to compensate for tracking-to-display delay, but those APIs are visionOS-specific rather than a reusable Mac/iPhone hand tracker. citeturn755559search0turn755559search1

The baseline should **not depend on LiDAR, acoustic Doppler, desk acoustics, Apple Watch or multi-rear-camera capture**. They either operate in the wrong spatial/frequency regime, add thermal or synchronisation costs, lack sufficiently useful public interfaces, or provide information that the RGB hand tracker already estimates more directly. AirPods head motion and the MacBook camera are different: they can add useful *independent* information, but should remain optional asynchronous side channels rather than be put in the latency-critical hand-pointer loop. Apple documents headphone motion on macOS and iOS, and research implementations report roughly 100 Hz AirPods motion streams, making that signal much more relevant to continuous head orientation than Watch/UWB is to finger pose. citeturn810898search1turn810898search4turn163418search0

The most consequential architectural choice is to avoid transporting camera video in steady state. An uncompressed 1280×720 4:2:0 8-bit stream is about **664 Mbit/s at 60 fps and 1.33 Gbit/s at 120 fps**; 1920×1080 is about **1.49 Gbit/s at 60 fps and 2.99 Gbit/s at 120 fps**. Those are arithmetic payload rates before protocol overhead. By contrast, two hands × 21 landmarks × four 32-bit values is only 672 bytes before metadata; even a deliberately roomy ~1 KB state packet at 120 updates/s is roughly 1 Mbit/s. **[E]** The bandwidth difference matters less for throughput than for avoiding encode/decode, buffering and queue formation.

The product objective should therefore be a **sub-30 ms median movement-to-visible-response target, <40–45 ms P95 and <60 ms P99 under nominal sustained conditions**, with a 120 Hz capture/update path wherever target hardware permits it. These are **engineering targets, not measured claims**. They are deliberately demanding because HCI work on low-pass filtering reports material performance degradation from roughly 50 ms of added lag and recommends keeping lag low while controlling jitter; Apple likewise exposes future-predicted hand anchors in visionOS specifically because extrapolation can trade some positional accuracy for less apparent delay. citeturn685589view0turn492441view0turn755559search0

## Prior art and the lessons that matter

No implementation found in this research combines all of the target properties—**iPhone rear camera facing upward, phone-local high-rate finger estimation, low-latency peer-to-peer state transport, a Mac-side intent/prediction engine and system-wide macOS input**—into a demonstrated product-quality system. That is a search conclusion, not proof that none exists. What does exist is a useful set of partial precedents whose implementation choices are surprisingly consistent.

Apple Vision Pro is the strongest architectural reference, not because its hardware can be reproduced with an iPhone, but because its software model treats tracking as a continuously evolving state rather than a sequence of “gestures”. ARKit’s hand-tracking provider supplies asynchronous updates, exposes current anchors, and now provides time-indexed/predicted anchors for a future target time. Apple explicitly describes prediction as a latency-versus-accuracy trade-off. This supports a design in which visual pose is estimated first, then resampled or predicted as close as possible to the display/input-consumption instant. citeturn755559search0turn755559search4

Ultraleap provides a second reference architecture. Hyperion is built around dedicated stereo infrared sensing and a host tracking service; its API reports tracking frame rate separately from the underlying image rate, and its documented tracking modes expose explicit trade-offs among high-fidelity fingers, fast motion, microgestures, computational load and power. That is evidence for an important systems point: **sensor frame rate does not equal usable tracking update rate**, and different operating modes move the accuracy/latency/resource frontier. Ultraleap’s dedicated stereo IR hardware is outside the allowed Apple-only hardware set, but it remains the appropriate quality benchmark for near-field desktop hand tracking. citeturn755559search9turn755559search10turn755559search11

MediaPipe Hands is the most directly reusable open architecture. Its published design splits the problem into a palm detector and a hand-landmark estimator, with the landmark stage operating on a crop and tracking across frames so the expensive detector need not run continuously. The current Hand Landmarker exposes separate detection, presence and tracking confidence parameters and an asynchronous live-stream mode; Google’s documentation says that live-stream processing drops incoming frames when the task is busy rather than building an unbounded queue. That “freshest sample wins” behaviour is exactly what a low-latency pointer needs. citeturn630266academia8turn630266search0turn630266search7

Apple Vision’s hand-pose request is a useful native baseline. `VNDetectHumanHandPoseRequest` supports a configurable maximum hand count and provides identified hand keypoints; Apple’s sample processes camera `CMSampleBuffer`s through Vision and uses point confidence to reject unreliable observations. Apple also suggests object tracking as a companion technique. What Apple does **not** publish is an iPhone-model-specific inference latency guarantee, a guaranteed 120 Hz mode, or an iOS/macOS equivalent of visionOS’s 3D hand skeleton. It should therefore be benchmarked, not assumed to win merely because it is native. citeturn705392search1turn705392search22turn705392search30

Open-source macOS implementations expose useful control-loop details. AuraMotion’s native Swift pipeline is explicitly organised as camera capture → latest-frame mailbox → Vision landmarks → tracking/filtering → gesture state machine → permission-checked event output. It discards stale camera work, uses adaptive/One-Euro-style filtering, rejects stale event data and coalesces updates. Those are more important lessons than its choice of Vision itself. `gesture-mouse` similarly combines MediaPipe landmarks with Quartz events, calibration, pinching, hysteresis and debouncing, although some of its longer arming/hold intervals are intentionally conservative and would be unsuitable for the target responsiveness. citeturn677274search1turn565031search0turn677274search0

Other repositories show that the individual plumbing pieces are feasible. Tactyle Touch maps webcam MediaPipe hand tracking into macOS Quartz events, while Simo demonstrates simultaneous iPhone front/rear sensing and multiple body-related modalities using Apple/Unity facilities. Neither establishes the required end-to-end latency or robustness, but both reduce implementation uncertainty around capture and event injection. citeturn565031search1turn565031search4

The acoustic prior art is much less favourable for the primary loop. Microsoft Research’s SoundWave emits an approximately 18–22 kHz acoustic signal and analyses Doppler shifts using 2048-sample FFT windows at 44.1 kHz. The paper reports coarse motion, velocity/direction and proximity gestures, but also reports false motion detections in real environments and notes that requiring four consecutive analysis frames—about 185 ms—eliminated false gestures in its evaluation. It also documents hardware that suppresses high frequencies and potential audibility/annoyance to children or animals. That makes Doppler attractive as a research modality but fundamentally mismatched to a sub-30 ms finger-control loop. citeturn425480view0turn618256view0

Surface acoustics are more promising for *events* than for continuous pointing. TapSense showed that impact acoustics can classify different touch/impact types, while Microsoft’s UbiTap used acoustic propagation through surfaces to localise taps with a specialised sensing setup. The published results demonstrate that ordinary surfaces carry useful information, but their robustness depends heavily on surface material, sensor coupling, geometry and calibration. This is a case for an optional tap-confirmation channel, not for replacing vision. citeturn319467search0turn319467search1

### What the prior art implies

| System/approach | Sensing and processing | Source availability | Latency lesson | Relevance |
|---|---|---|---|---|
| Vision Pro / ARKit | Proprietary multi-sensor tracking with predicted hand state | Public API, not tracker internals | Predict towards consumption/display time rather than merely smoothing old poses. citeturn755559search0 | Architectural reference |
| Ultraleap Hyperion | Stereo IR + dedicated tracking service | SDK/docs; core tracker proprietary | Image rate, tracking rate, fidelity and resource consumption are separate variables. citeturn755559search9turn755559search10 | Quality benchmark |
| MediaPipe Hands | Palm detector + per-frame ROI landmark network | Open implementation/models | Detector need not run each frame; live mode drops stale work. citeturn630266academia8turn630266search7 | Strongest starting architecture |
| Apple Vision hand pose | RGB → native hand keypoints | Public framework/sample, internals proprietary | Excellent baseline, but no published Apple-device latency guarantee. citeturn705392search1turn705392search30 | Baseline/fallback |
| AuraMotion | Mac camera → Vision → bounded/latest frame → filter → Quartz | Open source | Never accumulate a frame backlog; make filtering adaptive. citeturn677274search1 | Directly reusable system patterns |
| SoundWave | Near-ultrasonic Doppler | Published paper | Robust decisions can require analysis windows far too long for pointer control. citeturn425480view0 | Exclude from critical loop |

The common pattern is clear: **continuous state estimation with bounded queues beats “gesture recognition over clips”; the perception model should run on a small tracked ROI; prediction belongs near the consumer; and stale work should be discarded rather than completed.**

## Hardware, sensing and hand-tracking choices

### The iPhone should be the authoritative hand sensor

Recent iPhone Pro hardware can expose high-rate rear-camera formats through AVFoundation; available formats and supported frame-rate ranges are runtime-queryable, and high-frame-rate formats are selected explicitly through `activeFormat`/frame-duration configuration. Apple’s current Pro specifications include rear-camera modes as high as 120 fps for normal video and 240 fps for slow motion on supported cameras, but the camera app’s advertised recording modes must not be treated as guarantees that every lens/resolution combination is available to an arbitrary `AVCaptureVideoDataOutput` pipeline. **[V]** The application must enumerate formats on the exact device. citeturn429535search0turn429535search4turn429535search5

For a desk-mounted tracker the first camera to test should be the **ultra-wide**, because its wide field of view gives the largest usable interaction volume at short range. A recent Pro ultra-wide is specified around a 120° field of view. **[V]** The main camera may nevertheless win in practice because it generally offers better image quality and lower distortion; that is an **[H]** requiring measurements at the actual 10–50 cm hand distances. Minimum useful focus distance, close-up distortion, auto-exposure behaviour and the exact 120 fps data-output modes are not sufficiently specified by Apple to declare a winner on paper. citeturn429535search0turn429535search1

The “phone perfectly flat on the desk” assumption should also be challenged. A flat upward-facing phone produces a highly unusual bottom-up view, and when the hand is low over the device the palm and proximal fingers can obscure distal joints. **[H]** A small tilt towards the user—roughly enough to see both the underside of the hand and part of the finger silhouettes—may give a materially better conditioning of the pose problem while keeping the device unobtrusive. The correct angle is an empirical optimisation, not something the available literature establishes. The neural model should be trained or fine-tuned on exactly the chosen geometry; relying on a general-purpose model trained mostly on conventional camera viewpoints is an avoidable domain-shift risk.

Multiple rear cameras are available through `AVCaptureMultiCamSession` only in combinations the device reports as supported. Apple exposes supported device sets plus `hardwareCost` and `systemPressureCost`; there is no public guarantee that “all three rear cameras at the desired frame rate” is valid. **[V]** Consequently, the architecture must not assume a three-camera rig. citeturn654457search1turn654457search4

More importantly, two adjacent rear cameras are not obviously the best second view. Their small physical baseline gives relatively similar occlusions, and enabling MultiCam consumes ISP/camera resources that may force lower formats or raise system pressure. **[E/H]** If an additional viewpoint is justified, the MacBook camera is geometrically more valuable because its baseline relative to the phone is tens of centimetres rather than millimetres and it views the hands from the opposite side. The price is poorer synchronisation and likely lower usable frame rate, so it should be a **confidence/recovery sensor**, not something every pointer sample waits for.

### LiDAR is not the primary depth solution

Apple exposes camera-depth streams with `AVCaptureDepthDataOutput`, can synchronise depth and colour outputs using `AVCaptureDataOutputSynchronizer`, and allows the application to select an active depth format. **[V]** Apple also warns through its capture interfaces that depth operation can constrain video format/frame-rate choices and system pressure, which directly conflicts with a “maximum sustained RGB update rate first” strategy. citeturn654457search2turn654457search5turn429535search6

Published characterisation of the iPhone 13 Pro LiDAR found substantially more useful behaviour from roughly **0.30 m outward** than at very short distances; another experimental study describes approximately 0.30–2 m as the useful measurement region for its application. **[P]** That does not prove that every subsequent iPhone behaves identically, but it is a strong warning for a desk-hand tracker whose fingertips may sit 5–25 cm from the phone. LiDAR’s depth-map spatial resolution is also far below the RGB sensor’s, so even a clean palm-depth estimate does not imply reliable individual fingertip geometry. citeturn634534search0turn634534search1

The correct recommendation is therefore **RGB-first monocular 2.5D/3D pose with kinematic constraints**. LiDAR can be evaluated as an optional low-rate source for absolute scale, hand-plane distance or reacquisition when the hand is high enough, but it should never slow the primary camera. **[E]** If enabling depth drops the primary capture rate, raises sustained inference latency or increases thermal throttling, it loses.

TrueDepth is technically capable of synchronised depth and video through AVFoundation, but it is on the front side of the iPhone. **[V]** Using it would require a radically different phone orientation and would sacrifice the desired upward rear-camera geometry. It offers no compelling advantage when the MacBook camera/AirPods already cover head sensing. citeturn429535search3

### AirPods are useful; Watch and UWB mostly are not

`CMHeadphoneMotionManager` is publicly available on macOS and iOS and supplies device-motion information including attitude, user acceleration and rotation rate on supported headphones. Apple added Mac support and documents that the active earbud source can change according to wear state. **[V]** Third-party implementations and research report AirPods motion around 100 Hz, but that rate is **[P]**, not an Apple API guarantee. citeturn810898search1turn810898search4turn810898search6

That makes AirPods a good optional **head-orientation stream**. The MacBook camera can occasionally estimate face/head pose and correct long-term reference drift, while AirPods provide low-delay inter-frame rotation. The hand pointer should not depend on either signal, but head orientation can act as a contextual prior—for example, which display or broad region the user is attending to—without moving the cursor by itself.

Nearby Interaction/UWB is a poor finger-tracking primitive. Apple exposes distance and, on some iPhone-to-device configurations, direction information; Apple Watch support is more restricted and macOS is not a general Nearby Interaction endpoint. **[V]** UWB tells us where a *device* is, not where the index fingertip is, and Watch Connectivity has reachability/foreground semantics unsuited to a hard real-time control loop. citeturn163418search0turn163418search2turn163418search7

Watch inertial sensing likewise adds wrist dynamics but no finger configuration. Core Motion can provide high-rate samples, but Apple’s high-rate watch sensor facilities may use batching—for example, Apple has described higher-rate batched sensor delivery at one-second intervals for certain APIs—which defeats the latency objective. **[V]** A Watch could eventually be a specialised clutch or wrist-orientation input, but it should not be in the base architecture. citeturn163418search11turn810898search5

### Acoustic sensing should be deliberately excluded

macOS does expose audio capture through AVAudioEngine, and the physical speakers/microphones can in principle perform Doppler, FMCW/chirp or phase sensing. **[V]** The problem is not access; it is utility. SoundWave’s published results show coarse directional motion rather than hand skeletons, sensitivity to frequency response/environment, and robustness strategies with latency far outside the desired control loop. citeturn257627search4turn257627search5turn425480view0

Acoustics cannot improve a high-confidence optical sample quickly enough to justify the additional false-positive surface, audio interference and DSP complexity. Its one plausible role is detecting large movement when hands are outside the camera field of view, but a false “wake” is not worth emitting continuous near-ultrasound. The recommendation is therefore **no emitted acoustic sensing in the product baseline**.

Desk taps are a different case because an impact creates a strong transient. The phone’s accelerometer on the same table could provide an excellent impact timestamp while the Mac microphones provide a second observation. **[H]** That could be useful as *confirmation* of visually inferred fingertip/table contact; it is not a good standalone position sensor across arbitrary wooden, glass, stone and composite desks. UbiTap and TapSense demonstrate the signal’s existence, not material-independent reliability. citeturn319467search0turn319467search1

### Hand-tracking stack

| Approach | Strengths | Weaknesses | Recommended role |
|---|---|---|---|
| Apple Vision hand pose | Native, simple camera integration, confidence values, multiple hands. **[V]** citeturn705392search1turn705392search30 | Primarily 2D public result; little control over tracker architecture; no published target-device latency guarantee. | Benchmark and fallback |
| MediaPipe Hand Landmarker | Proven detector→ROI-landmark design; tracking mode and freshest-frame asynchronous semantics. **[V/P]** citeturn630266academia8turn630266search7 | Generic training distribution; runtime/backend may not be optimal for newest Apple silicon. | Best reference architecture |
| Custom Core ML tracker | Can be trained on bottom-up imagery, quantised/tuned, detector cadence controlled, model placement profiled. Core ML can permit CPU/GPU/Neural Engine execution. **[V]** citeturn705392search10turn705392search23turn705392search31 | Requires a high-quality training/evaluation corpus; ANE use is not automatic for every operation. | **Recommended production tracker** |
| OpenCV/classical CV | Excellent calibration, geometric transforms, optical flow, image preprocessing and kinematic support. | Not a competitive standalone articulated-hand estimator. | Geometry/recovery toolbox |
| HaMeR-class monocular 3D reconstruction | Rich hand mesh and strong 3D reconstruction research. **[P]** citeturn630266academia9 | Large transformer architecture is mismatched to a 120 Hz always-on phone loop. | Offline reference or low-rate recovery experiment |
| Ultraleap | Excellent near-field reference using dedicated stereo IR hardware. **[V]** citeturn755559search9 | Requires non-Apple dedicated sensor. | Benchmark only |

The production model should copy MediaPipe’s *architecture*, not necessarily its binary: a compact hand/palm detector at perhaps 15–30 Hz, with detector runs triggered immediately on tracking confidence loss, and a per-hand landmark network on propagated ROIs every captured frame. **[E]** A temporal ROI tracker or optical-flow component can keep the crop centred between detector runs. The landmark network should output at least 21 articulated points, handedness, confidence/visibility, a palm reference frame and relative depth. A lightweight kinematic fit then constrains impossible bone-length changes before transmission.

Core ML should be benchmarked with multiple compute-unit configurations rather than forced blindly onto the Neural Engine. Apple explicitly notes that Core ML considers execution time, ramp-up and the cost of moving data among compute units, and Xcode exposes median performance by compute-unit configuration. **[V]** The fastest *sustained pipeline* may therefore use an apparently counter-intuitive split. citeturn705392search31turn705392search37

## Distributed processing, transport and latency

### Architecture comparison

**Architecture A, phone-local tracking**, avoids the largest avoidable costs: raw-video transport, hardware encoding/decoding and remote-frame buffering. It also keeps inference physically adjacent to capture, allowing the model to consume a `CVPixelBuffer` immediately. Its disadvantages are phone thermal load and the possibility that the Mac has substantially more compute available.

**Architecture B, Mac-local tracking**, makes model experimentation easy and moves heat to the Mac, but it is structurally worse for latency unless a public low-latency wired sensor path exists. Uncompressed video is enormous; compressed video adds codec and queueing stages; and each dropped or delayed image creates both a network problem and a perception problem. A Mac-local design is defensible for quality experiments or recovery inference, not as the primary path.

**Architecture C, hybrid**, is best when “hybrid” means **phone perception + Mac interaction state**, not splitting a neural network across the network. Intermediate feature maps are usually larger, more architecture-dependent and harder to version than landmarks. The Mac should receive the smallest representation that preserves uncertainty and enough physical state to make its own predictions.

| Dimension | Phone-local | Mac-local video | Recommended hybrid |
|---|---:|---:|---:|
| Video encode/decode in critical loop | No | Usually yes | No |
| Steady-state bandwidth | Tiny | High | Tiny |
| Phone compute/thermal | High | Low | Moderate–high |
| Mac model flexibility | Lower | Highest | High for fusion/recovery |
| Network jitter affects perception input | Only compact state | Entire image stream | Only compact state |
| Easy latest-sample semantics | Yes | Harder with codec buffers | Yes |
| Best tail-latency potential | **High** | Low–medium | **Highest overall** |
| Recommended | Viable | No | **Yes** |

The exact hybrid packet should contain no recognised high-level “gesture command” from the phone. It should contain **sensor timestamp, sequence number, tracking ID/handedness, 2D landmark coordinates, relative 3D/depth estimate, confidence/visibility, ROI/palm pose, estimated landmark velocities and uncertainty**. **[E]** The Mac should own pinch/drag/scroll state so that intent policy, window context and recovery logic live in one deterministic state machine. An optional compressed hand crop can be sent **only on confidence loss** for a slower Mac-side recovery model; that path must never block fresh landmark packets.

### Transport choice

Apple’s current guidance strongly favours Network.framework for custom device networking. It directly supports Apple peer-to-peer Wi-Fi through `includePeerToPeer`, and Apple’s newer migration guidance directs developers away from Multipeer Connectivity towards Network.framework. **[V]** Bonjour can supply discovery while the actual data path uses Network.framework. citeturn705392search0turn705392search5turn705392search14

Apple’s networking technotes explicitly distinguish traffic where freshness matters from traffic that needs reliable ordered delivery, and Network.framework supports UDP, TCP and QUIC-style designs. **[V]** That maps cleanly to this problem: tracking updates should use an **unreliable datagram channel with monotonically increasing sequence numbers**, while calibration, session setup, capability negotiation and model/control messages use a reliable ordered channel. A lost pose should be skipped; retransmitting it after a newer pose has arrived is counterproductive. citeturn347272search0turn347272search1turn347272search2

The preferred implementation is therefore **QUIC with datagram semantics for live state plus a reliable QUIC stream for control**, where platform availability and behaviour validate well; otherwise use an NWConnection UDP state channel plus a small reliable control connection. **[E]** QUIC is attractive because authentication/encryption, reliable setup traffic and freshness-oriented datagrams can coexist in one transport design, but it must beat simple UDP in P95/P99 measurements before being declared the winner.

Wi-Fi Aware is now a public Apple technology that integrates with Network.framework for secure peer-to-peer links, and Apple documents device-to-device/app-to-app use cases. **[V]** However, the retrieved material establishes the current iPhone framework more clearly than it establishes a universally available target-Mac deployment matrix, so it should be treated as an **availability-dependent transport option**, not the sole architecture. Apple peer-to-peer Wi-Fi through Network.framework is the safer baseline. citeturn705392search13turn705392search19

TCP and WebSockets are poor choices for the continuous pose channel because ordered retransmission creates head-of-line delay after a loss. They remain perfectly suitable for low-rate control. WebRTC/RTP make sense if the design ever carries compressed recovery video, but provide little benefit for ~1 KB state datagrams. Bluetooth/BLE is unnecessary when direct Wi-Fi is available; compact landmarks could fit, but the extra scheduler and transport uncertainty buys nothing architecturally.

A direct generic **USB-C iPhone-app ↔ Mac-app byte channel is not documented by Apple as a normal public application transport**. External Accessory is designed around authorised accessories/MFi rather than turning a Mac into an arbitrary iPhone USB peer. **[V]** Private `usbmux`-style mechanisms or undocumented device services would therefore be a poor production foundation. A cable may theoretically reduce radio jitter, but the proposed architecture should not claim a supported wired advantage that the public API surface does not establish. citeturn347272search5

### Synchronisation and queue discipline

Each camera sample should retain its capture timestamp. Every iPhone packet should carry that original timestamp, not merely “send time”. The two devices then maintain a continuously estimated clock offset and drift using timestamped ping-pong exchanges; low-RTT samples should be weighted more heavily to reduce asymmetric-network bias. **[E]** Cross-device fusion is performed against the estimated *measurement time*, not packet-arrival time.

There must be no unbounded queues. The phone camera callback writes into a one- or two-slot latest-frame structure; if inference is still occupied, older work is discarded. The network receiver overwrites the latest state for each hand. The Mac predictor consumes whichever two or three most recent timestamped states are valid. This is the same broad real-time principle used by MediaPipe’s asynchronous live stream and visible in AuraMotion’s latest-frame architecture. citeturn630266search7turn677274search1

### Motion-to-photon budget

A 120 Hz sensor produces one frame every **8.33 ms**, so a movement occurring at a uniformly random time waits on average about **4.17 ms** merely to be sampled; at 60 Hz the average is **8.33 ms**. **[E: arithmetic]** Exposure duration and rolling-shutter readout then add device-, light- and format-dependent delay that must be measured; pretending that “120 fps = 8.3 ms total camera latency” would be wrong.

A realistic *target budget*, explicitly not a benchmark, is:

| Stage | Target P50 | Target P95 | Status / rationale |
|---|---:|---:|---|
| Movement → useful image sample/readout | 5–10 ms | 8–15 ms | **[E]** 120 Hz cadence plus exposure/readout; device-specific |
| ROI preprocessing + hand inference | ≤4 ms | ≤8 ms | **[E]** requirement for a specialised mobile model |
| State serialisation + P2P transfer | ≤2 ms | ≤5 ms | **[E]** requirement; must be measured |
| Mac fusion + kinematic state + intent | ≤0.5 ms | ≤1 ms | **[E]** CPU-local, allocation-free target |
| Event enqueue/injection | ≤1 ms | ≤2 ms | **[E]** software target; OS/application scheduling remains variable |
| Wait to next 120 Hz display opportunity | 0–8.33 ms | ≤8.33 ms nominal | **[E/arithmetic]** before panel/app-specific latency |
| **End-to-end product objective** | **20–30 ms** | **<40–45 ms** | **[E]** |
| **Tail objective** | — | **P99 <60 ms** | **[E]** |

Modern MacBook Pro displays support adaptive refresh up to 120 Hz, and macOS exposes `CADisplayLink` so applications can synchronise their own rendering work to a display and reason about a future target timestamp. **[V]** That can be exploited for any custom overlay or direct-rendered spatial UI. It cannot force arbitrary third-party applications to render immediately after a synthetic pointer event; system-wide motion-to-photon therefore includes WindowServer and destination-application behaviour outside the tracker’s control. citeturn833041search0turn833041search3turn833041search5

The predictor should extrapolate the hand state to the expected consumption time, not simply filter backwards-looking samples. A short constant-velocity/constant-acceleration horizon on the order of one to two display intervals is a reasonable **[E]** starting policy, with prediction reduced sharply when acceleration reverses or uncertainty rises. Vision Pro’s API is direct evidence that future prediction is a useful latency-compensation primitive, while Apple also cautions about the accuracy trade-off. citeturn755559search0

For jitter, the One Euro Filter is particularly appropriate because its cutoff rises with motion speed: at low speed it suppresses noise, and at high speed it sacrifices smoothing to reduce delay. **[P]** It should be applied to physically meaningful hand state—fingertip/palm position and perhaps velocity—not indiscriminately to final screen pixels. A Kalman or alpha-beta estimator is useful when explicit uncertainty/prediction is needed; it should not become an excuse for excessive temporal smoothing. citeturn685589view0turn492441view0

## Fusion, intent and macOS integration

### Fusion should be selective, not democratic

The primary RGB iPhone tracker should be the **authoritative hand-state source**. Sensor fusion should not average all available signals merely because they exist. Different streams enter at different semantic levels:

```text
                  optional / asynchronous
 MacBook camera ───── head/arm/occlusion ───────────┐
                                                    │
 AirPods ───────────── head orientation ────────────┤
                                                    ▼
 iPhone RGB → detector → ROI landmark tracker → hand-state estimator
      │                                      │
      │ optional low-rate                    │ 120-ish Hz target
      └── LiDAR scale/depth ─────────────────┤
                                             ▼
                             timestamped landmark packets
                                             │
                                    direct P2P Wi‑Fi
                                             │
                                             ▼
                              Mac temporal state estimator
                             /             |              \
                    uncertainty      short prediction    calibration
                             \             |              /
                              └──── physical hand state ──┘
                                             │
                                  gesture/intent state machine
                                             │
                          mouse / click / wheel / app actions
                                             │
                                    macOS event subsystem
```

The phone should fuse any LiDAR data locally because colour and depth can be synchronised there through AVFoundation. **[V]** Sending raw depth to the Mac would spend bandwidth and synchronisation complexity on a signal whose utility is already questionable. citeturn654457search5turn429535search6

The MacBook camera should be fused at the **state-estimation level**, not the raw-pixel level. Its strongest contributions are recovering the approximate hand/arm configuration when the phone view is occluded, maintaining head/upper-body context, and rejecting impossible hand hypotheses. **[E]** It need not be temporally aligned to the nearest millisecond for those tasks. When its timestamp is older than the primary phone state, the estimator should propagate it forward with uncertainty rather than delay the phone stream waiting for a match.

Coordinate calibration needs three frames: phone camera coordinates, the desk/display interaction frame and each Mac display’s coordinate space. Camera intrinsics are fixed per capture configuration; phone-to-display extrinsics should be calibrated explicitly and retained until the phone moves. **[E]** A quick recalibration can be triggered by a detected phone-motion event, but calibration must never run silently while the user is controlling the pointer.

### Pointer control is not gesture classification

The interaction engine should separate **continuous control variables** from **discrete state transitions**. Index/palm motion can update every valid sample; pinch-down is a threshold crossing plus hysteresis; dragging is the persistent state after pinch-down; pinch release uses a different threshold to prevent chatter. Scroll and zoom can be continuous variables gated by an explicit hand configuration rather than repeatedly recognised as individual gesture clips.

This avoids the central failure mode of many webcam “gesture mouse” projects: requiring a multi-frame recogniser to decide that a gesture happened before moving the UI. Open-source systems such as `gesture-mouse` demonstrate useful hysteresis, debounce and safety-gating patterns, but its more conservative hold/arm intervals should be shortened or replaced with spatial/kinematic evidence for this product. citeturn565031search0turn677274search0

A suitable state machine is:

```text
              confidence lost
        ┌──────────────────────────┐
        ▼                          │
   DISENGAGED ←────── CANCELLED    │
       │                           │
       │ hand present +            │
       │ intentional-zone entry    │
       ▼                           │
     HOVER ─── pinch-on ───────▶ PRESSED
       │                           │
       │ continuous motion         │ motion
       │                           ▼
       │                         DRAGGING
       │                           │
       └────── pinch-off ◀─────────┘
```

The system should solve “Midas touch” with **activation geometry and state**, not long delays. Useful evidence can include a defined interaction volume, stable hand presence, palm orientation, a pinch threshold, current application context and—optionally—head orientation. Head pose should be a prior, never a compulsory click condition: requiring two independent sensors before every event would increase latency and failure rate.

Confidence loss during a drag should not immediately generate mouse-up. **[E]** The estimator can coast for a very short bounded interval using prediction, freeze motion if uncertainty becomes too high, and cancel only after a stricter timeout. Reacquisition should preserve hand identity using palm pose, handedness and predicted location. A long coast is dangerous because it turns a tracking failure into phantom input; the correct duration must be set from measured occlusion statistics.

Two-handed interaction deserves separate state. Both hands should be tracked, but the system should establish an explicit “control hand” for pointer semantics so the second hand does not make cursor control unstable. Two-hand distance/orientation can then drive zoom/rotate only after an unambiguous bimanual activation state.

### macOS integration

Quartz Event Services can create and post synthetic mouse, keyboard and scroll events, and synthetic input requires the appropriate macOS privacy/Accessibility authorisation. **[V]** This is the most practical public compatibility path because conventional applications already understand those semantics. citeturn180264search1turn180264search9turn180264search10

CoreHID now includes `HIDVirtualDevice`, described by Apple as a virtual service that emulates a HID device. **[V]** A virtual mouse could make the stream look even more like conventional hardware at the operating-system layer. However, CoreHID/virtual-HID use is entitlement-sensitive and Apple separately documents virtual-HID DriverKit entitlements; therefore production availability cannot be assumed merely because the symbols exist. It is best considered the preferred lower-level backend **only if Apple’s required entitlement/distribution path is available to the product**. citeturn705392search26turn705392search33turn705392search40

The architecture should consequently abstract the event sink:

```text
Interaction state
      │
      ├── pointer/button/wheel ──► CoreHID virtual mouse, if entitled
      │
      └── fallback ──────────────► CGEvent / Quartz Event Services

Context/window semantics ───────► Accessibility APIs where needed
Custom product overlays ────────► AppKit/Metal + CADisplayLink
```

The system should present **mouse semantics for pointer/click/drag/wheel**, not pretend to be a public virtual Apple trackpad. Public APIs give us strong mouse/HID building blocks; relying on undocumented multitouch-trackpad packet semantics would violate the requirement to distinguish actual public capability from hardware possibility.

Swift is sufficient for the orchestration layer, Network.framework, Core Motion, permissions and macOS integration. Performance-critical image/model/geometry work should use Core ML, Accelerate/Metal and tightly controlled native buffers where profiling demonstrates value. `CVPixelBuffer` should stay in its native/IOSurface-backed representation as far into the inference pipeline as possible; repeated conversion to CPU bitmap objects is exactly the sort of hidden copy a latency-critical design must remove. The decision between Swift, C++, Objective-C++ or a Metal kernel should be made on measured copies and scheduling—not language mythology.

## Recommended architecture and trade-offs

The complete recommended physical/system architecture is:

```text
                      USER
        ┌─────────────────────────────┐
        │ hands        head           │
        └───┬────────────┬────────────┘
            │            │
            ▼            ▼
   iPhone Pro RGB     AirPods [optional]
  (rear camera up)       IMU
       60/120 fps          │
            │              │
            │         macOS Core Motion
            │              │
            ▼              ▼
     phone-local       head-state
      hand tracker         │
            │              │
       21-point pose       │
      + confidence         │
      + velocity           │
      + uncertainty        │
            │              │
            └──────┬───────┘
                   ▼
              MacBook Pro
     ┌─────────────────────────────┐
     │ clock alignment             │
     │ kinematic state estimator   │◀── Mac camera [optional, low-rate]
     │ short-horizon prediction    │
     │ adaptive jitter filtering   │
     │ intent/gesture state        │
     └──────────────┬──────────────┘
                    ▼
            CoreHID* / CGEvent
                    ▼
           WindowServer / app
                    ▼
              120 Hz display

 * CoreHID only where the required entitlement is available.
```

### Sensor and API compatibility matrix

| Component | Public capability | Value to this system | Baseline verdict |
|---|---|---|---|
| iPhone rear RGB | AVFoundation high-rate formats, runtime frame-rate enumeration. **[V]** citeturn429535search4turn429535search5 | Highest-resolution, highest-information hand source | **Required** |
| Rear MultiCam | Supported combinations exposed by `AVCaptureMultiCamSession`; constrained by hardware/system cost. **[V]** citeturn654457search1turn654457search4 | Possible stereo/recovery, but similar viewpoint and extra thermal load | **Off by default** |
| iPhone LiDAR | Synchronous depth APIs exist. **[V]** citeturn654457search2turn654457search5 | Coarse scale/depth only; close-range evidence is unfavourable. **[P]** citeturn634534search0 | **Exclude from critical loop** |
| TrueDepth | Synchronous front RGB/depth. **[V]** citeturn429535search3 | Wrong side of phone for proposed placement | **Exclude** |
| MacBook camera | Standard camera capture available | Wide-baseline occlusion/head/arm context | **Optional asynchronous helper** |
| AirPods motion | `CMHeadphoneMotionManager` on supported devices/macOS. **[V]** citeturn810898search1 | Fast head orientation/context | **Optional, recommended when present** |
| Apple Watch IMU | Core Motion / Watch facilities | Wrist but not finger state; transport/batching issues | **Exclude from baseline** |
| UWB/Nearby Interaction | Distance/direction capabilities vary by device; no generic Mac endpoint. **[V]** citeturn163418search0turn163418search2 | Coarse device position, not fingers | **Exclude** |
| Acoustic Doppler | Technically possible over speaker/mic; published coarse sensing. **[P]** citeturn425480view0 | Slow/noisy relative to vision | **Exclude** |
| Desk impact acoustics | Published localisation/classification possible in specialised setups. **[P]** citeturn319467search0turn319467search1 | Could confirm physical taps | **Optional experiment only** |

### Exact steady-state data flow

On the **iPhone**, capture a single RGB stream at the highest *sustainable* mode that preserves image quality—preferably 120 fps, otherwise 60 fps. The detector runs intermittently; the ROI tracker and landmark model run on every accepted frame. Exposure should be constrained so motion blur does not dominate the finger model; a noisy sharp fingertip is usually more useful for control than a beautifully exposed blurred one. **[E/H]** The implementation must monitor dropped frames and sustained thermal behaviour rather than treating an initial 120 fps success as sufficient.

The iPhone packet should be a fixed-layout, allocation-minimised binary structure rather than JSON. **[E]** At minimum:

```text
PosePacket
  version
  sequence
  captureTimestamp
  processingFinishedTimestamp
  handCount

  per hand:
    trackingID / handedness
    21 × {x, y, relativeZ, confidence}
    palm pose / ROI
    velocity estimate
    uncertainty summary

  camera configuration ID
  tracker health flags
```

No smoothing history, video queue or discrete `CLICK` message belongs in that packet. The Mac should be able to throw a packet away without losing protocol state.

Transport should be **Network.framework direct peer-to-peer Wi-Fi**, discovered through Bonjour/pairing. Apple explicitly supports peer-to-peer Wi-Fi opt-in through Network.framework. **[V]** Tracking packets use unreliable/freshness-oriented delivery; calibration/control uses reliable delivery. Multipeer Connectivity is not preferred because Apple’s current guidance is to migrate these use cases toward Network.framework. citeturn705392search0turn705392search5

On the **Mac**, a per-hand state estimator maps the phone pose into a calibrated interaction coordinate frame, imposes kinematic continuity, maintains velocity/acceleration and produces an uncertainty estimate. A One-Euro-like adaptive filter handles low-speed jitter; a bounded predictor projects continuous motion to the expected event/display consumption time. **[E/P]** Discrete pinch state uses raw/very lightly filtered inter-finger geometry plus hysteresis so filtering cannot delay button-down unnecessarily. The rationale for speed-adaptive filtering is supported by the One Euro work. citeturn685589view0turn492441view0

The **MacBook camera** runs separately. If its latest observation is fresh and confident, it can adjust coarse hand depth, detect a conflicting hand identity, assist reacquisition or provide head/arm context. It must never make the 120 Hz phone path wait. AirPods likewise feed a separate head-state filter.

### Why the alternatives lose

A Mac-only webcam tracker is the simplest system and can already be made useful, as AuraMotion and Tactyle Touch demonstrate. citeturn677274search1turn565031search1 It loses the quality contest because the bezel camera sees hands at a difficult distance, often near the lower image boundary, and experiences occlusion during desk-level interaction. **[H]** Its geometry is better for head/upper body than fingers.

Raw iPhone video streamed to the Mac gives the Mac more compute, but adds an entire media transport subsystem to the critical path. At 120 fps the uncompressed rates are extremely high; compression introduces temporal buffering and decode. **[E]** It is justified only if phone-local inference proves drastically slower than Mac inference by enough to overcome *all* added camera-to-Mac costs—which is measurable but unlikely for a small ROI model.

Phone-side gesture recognition followed by sending “click”, “scroll” or “drag” events gives the smallest packets but is also wrong. It prevents the Mac from using application context, head state, the Mac camera and continuity across packet loss; it also makes interaction policy harder to change without coupling both devices. Landmarks/state are the correct abstraction boundary.

Full multi-sensor fusion—rear RGB + LiDAR + two more rear cameras + Mac camera + AirPods + Watch + acoustics—looks sophisticated but is likely worse. Every additional synchronous dependency creates opportunities for blocking, timestamp error, failure and thermal pressure. The design should add a sensor only when an A/B evaluation shows a statistically meaningful improvement to either accuracy, tail latency or recovery without degrading the others.

## Performance evaluation and acceptance criteria

The evaluation must measure **movement-to-photon**, not “model inference time”, as the primary metric. An estimator that runs in 2 ms but consumes a frame already 40 ms old is a 40+ ms system. Similarly, mean latency is inadequate for an input device: a 20 ms median with periodic 150 ms stalls will feel unreliable.

For absolute movement-to-photon measurement, use an external ground-truth apparatus. One robust design is a mechanically repeatable moving finger/marker whose physical onset is detected by a photointerrupter or contact sensor, while a photodiode attached to a known screen region detects the resulting rendered transition. A high-speed camera observing both the physical hand/actuator and display is an independent cross-check. **[E]** These methods measure the system outside its own clocks and therefore include camera exposure, processing, OS injection, application rendering and panel response.

Internally, instrument every boundary with timestamps: camera exposure/sample timestamp; capture callback; inference start/finish; packet enqueue/send/receive; Mac fusion; gesture transition; event posting; and, for a controlled test application, render submission/display timestamp. **[E]** Cross-device timestamps must first be converted into a common estimated timebase. Logging should be lock-free/batched so measurement itself does not create the tails being measured.

The principal latency distribution should report **P50, P90, P95, P99 and maximum**, broken out by steady slow motion, fast reversals, first acquisition, reacquisition after occlusion, simultaneous two-hand tracking, normal CPU/GPU load and thermally saturated operation. **[E]** At least tens of thousands of continuous samples are preferable for a meaningful P99; the report should include confidence intervals or repeated-run variation rather than a single pooled number.

Tracking accuracy needs external spatial ground truth, ideally a calibrated high-speed stereo or motion-capture system. Report fingertip error in millimetres when true 3D reference is available; otherwise report screen-coordinate error after calibration. **[E]** Aggregate MPJPE alone is insufficient for HCI: index-tip and thumb-tip errors should be reported separately because those joints control pointing and pinch.

Static stability should be measured as **RMS and 95th-percentile landmark displacement while the physical hand is fixed**, plus any slow drift over tens of seconds. Dynamic lag can be measured through cross-correlation between ground-truth and estimated trajectories across sinusoidal sweeps at multiple frequencies. This directly quantifies the jitter-versus-delay trade-off that motivated adaptive filters such as One Euro. citeturn685589view0turn492441view0

Gesture evaluation should be event-based: precision, recall/F1, button-down latency, button-up latency, drag interruption rate and **false activations per hour**, rather than per-frame classification accuracy. **[E]** The negative corpus must include typing, trackpad use, drinking, scratching the face, resting hands on the desk, reaching for the phone and conversations with hand gesticulation. A spatial-input system that scores 99% on curated gestures but generates one accidental click every five minutes is unusable.

Occlusion testing should deliberately hide individual fingers, the whole hand, and one hand behind the other. Measure time to confidence loss, time to reacquire, identity-swap rate, jump distance after reacquisition and whether an active drag is incorrectly terminated or continued. **[E]** This test is where the Mac camera must earn its inclusion: if it does not materially improve reacquisition or identity continuity, remove it.

Networking should be characterised with packet sequence numbers and timestamped one-way data after clock alignment, plus RTT independently. Test infrastructure Wi-Fi versus direct peer-to-peer Wi-Fi, interference, heavy local network traffic and induced packet loss. **[E]** Report packet loss, reordering, P50/P95/P99 transfer delay and—most importantly—**pose age when consumed**. A 1 ms network packet carrying a 30 ms-old inference result is not a 1 ms tracking system.

Thermal testing is essential because Apple’s capture APIs expose real resource/system-pressure constraints and depth capture can restrict sustainable frame configurations. **[V]** Run the full pipeline for extended sessions under both battery and charging conditions while recording effective camera fps, inference latency, dropped samples, processor utilisation and device thermal state. Any 120 Hz configuration that falls to 60/30 Hz after heating should be reported by its sustained state, not its first-minute result. citeturn654457search4turn429535search6

The most important controlled comparisons are not “which demo looks best” but **single-variable ablations**: main versus ultra-wide camera; 60 versus 120 Hz; Apple Vision versus MediaPipe versus the custom Core ML tracker; LiDAR off/on; single camera versus supported MultiCam; phone-local versus compressed-video Mac-local; direct peer-to-peer versus infrastructure Wi-Fi; One Euro versus Kalman/alpha-beta filtering at matched jitter; predictor off/on; Mac camera off/on; and AirPods off/on. **[E]** Every additional feature must show improvement in its relevant metric without causing a worse P95/P99 or sustained thermal state.

The architecture passes only if three qualities hold simultaneously: continuous pointer state remains low-latency and stable; discrete actions have very low false-positive rates without long arming windows; and those properties survive realistic occlusion, network interference and thermal saturation. That is why the technically strongest design is not the one with the most sensors. It is the one with the **shortest authoritative path**:

**one high-rate iPhone RGB view → phone-local ROI hand tracker → timestamped compact state over freshness-oriented peer-to-peer transport → Mac-side kinematic estimation/prediction and intent → conventional macOS HID/event semantics → 120 Hz display.**

Everything else—LiDAR, extra cameras, AirPods, Mac camera, acoustics, Watch and UWB—should be judged against whether it measurably improves that path. On the available evidence, **the Mac camera and AirPods can improve context or recovery without becoming synchronous dependencies; the others should remain outside the baseline.** This architecture most closely reproduces the design principles evident in successful real-time hand systems: local high-rate perception, bounded/fresh queues, confidence-aware state estimation, late prediction and minimal abstraction between physical motion and OS input. citeturn630266academia8turn630266search7turn755559search0turn677274search1