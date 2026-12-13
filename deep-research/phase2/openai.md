# Phase II Deep Research: Resolving Critical Engineering Unknowns for Ultra-Low-Latency Spatial Input on macOS

## Executive technical judgement

The uploaded Phase II brief is available and has been read in full. It asks for an audit of “three independent research reports”, but those three reports are **not available in the present conversation or accessible file set**; only the Phase II brief is present. I therefore cannot legitimately cross-audit the reports, attribute claims to them, or treat any supposed agreement between them as evidence. Where the brief identifies specific prior claims, I audit those claims directly against primary or near-primary sources. The missing reports remain necessary for a literal claim-by-claim audit. fileciteturn0file0

The strongest conclusion of this research is that the proposed system should **not** be architected around three assumptions that appear to have been treated too confidently: that an iPhone Ultra Wide camera will necessarily deliver 120/240 Hz through AVFoundation; that monocular “world landmarks” are equivalent to accurate absolute metric fingertip coordinates; and that a normal App Store-style iPhone/Mac application can simply obtain a direct custom CDC-NCM USB connection. None of those propositions is established by the available evidence. Apple exposes high-frame-rate formats programmatically, but support is per-camera/per-format and must be enumerated at runtime; current Apple specifications frequently associate the highest frame rates with the main/Fusion camera rather than guaranteeing them for Ultra Wide. citeturn424314search0turn372642search21turn372642search24

A technically defensible first-choice hand tracker is instead a **MediaPipe Hand Landmarker-derived detector/tracker**, with a native or Core ML implementation benchmarked on the target iPhone, and with a separate slower 3D/mesh process only where it adds measurable value. Google's current Hand Landmarker packages a palm detector plus 21-landmark regressor, supports multiple hands, outputs image-relative landmarks and nominal “world” landmarks, and avoids rerunning the palm detector every frame while tracking remains confident. Google's published whole-pipeline benchmark is 17.12 ms CPU / 12.27 ms GPU on a Pixel 6; it is not an Apple benchmark. citeturn734829search3turn561842search1 A third-party Core ML port has measured much lower latency on an M4 Mac—about 0.55 ms for tracked-landmark inference and 1.65 ms for detect-plus-track in a single-hand test—but that is **not evidence for two-hand iPhone ANE latency** and should be treated only as proof that the graph can be made ANE-friendly. citeturn734829search4

For 3D, the system should distinguish three fundamentally different quantities: **articulated hand shape**, **root-relative 3D pose**, and **absolute camera-space metric position**. MediaPipe calls its hand-centred outputs “world landmarks” in metres, but its model card says these are estimates derived using a learned articulated model and synthetic supervision; this does not remove monocular projective ambiguity or guarantee centimetre- or millimetre-accurate absolute fingertip distance to the desk. citeturn561842search0turn561842search12 Metric absolute placement is much stronger when anchored by known hand geometry plus calibrated camera intrinsics, occasional depth, a desk-plane constraint, or a second viewpoint.

The best current product architecture is therefore **high-rate 2D/2.5D optical tracking plus calibrated geometric constraints**, with asynchronous absolute-depth correction where available; **not full monocular mesh reconstruction in the critical interaction loop**. LiDAR, stereo, or multiview should be treated as low-frequency state-correction sensors rather than required 120 Hz sources. Apple explicitly permits AVFoundation depth delivery at a lower rate than video, making asynchronous depth fusion a supported architecture rather than a theoretical workaround. citeturn561842search7

For desk interaction, the evidence strongly favours **optical XY plus vibration/acoustic contact timing** over acoustic-only continuous localisation. Single-sensor acoustic classifiers can learn coarse zones in fixed configurations, but real implementations themselves report sensitivity to desk position, force, finger, background transients, and calibration. Holo deliberately limits itself to four broad zones and makes no unconditional physical accuracy claim; ghost_pad explicitly reports that its single-microphone position classifier failed to generalise reliably. citeturn430087search0turn430087search1 Research systems such as UbiTap demonstrate that structural-wave dispersion can support sub-centimetre localisation, but that result depends on a specific calibrated acoustic model and multiple sensing paths; it should not be transferred to a stock MacBook microphone configuration without replication. citeturn430087search3turn430087search4

For Vision-Pro-style pointing, webcam gaze is useful as **probabilistic target narrowing**, but present RGB-camera gaze estimation evidence does not justify using it as the sole pointer for individual macOS controls. Commodity-camera models report errors in degrees or centimetres that are enormous relative to typical UI targets. Accessibility geometry is therefore potentially more important than another 0.5° improvement in raw gaze: macOS exposes screen-space accessibility elements and hit testing, allowing gaze, head pose and hand trajectory to generate a candidate distribution over semantic targets rather than an unconstrained pixel cursor. citeturn700508search4turn700508search6

## Audit of the critical platform and latency claims

### Camera frame rate

**Verified capability.** AVFoundation exposes every capture device's formats and each format's `videoSupportedFrameRateRanges`; Apple documents high-frame-rate capture by selecting a format whose range includes 120 Hz or more and explicitly setting frame duration. citeturn424314search0turn372642search0

**Not verified.** There is no stable Apple API contract saying “the Ultra Wide rear camera on every relevant iPhone Pro exposes 120 or 240 fps through `AVCaptureVideoDataOutput`.” Modern hardware marketing specifications are not an adequate substitute for enumerating `AVCaptureDevice.formats`. Apple's current specifications distinguish camera modules: for example, recent Pro models advertise 4K/120 on the Fusion Main camera while Ultra Wide recording capabilities differ. citeturn372642search21turn372642search24 Older iPhone specifications often list “1080p 120/240 fps” globally without saying which physical camera AVFoundation will expose at those rates, which is precisely why the runtime enumeration test is mandatory. citeturn372642search4

**Required experiment.** On each supported iPhone model, enumerate `.builtInUltraWideCamera`, `.builtInWideAngleCamera`, and relevant virtual devices; record each `CMFormatDescription`, dimensions, pixel format, `videoSupportedFrameRateRanges`, stabilisation support, binning, FOV, autofocus capability and minimum exposure duration. Then run `AVCaptureVideoDataOutput` continuously for at least 30 minutes at each candidate HFR mode while logging sample PTS, callback host time, dropped-frame callbacks, thermal state and actual inter-frame intervals. This is the only reliable way to distinguish “advertised slow motion”, “enumerated AVFoundation capability”, and “sustained low-latency data-output capability”.

For a product whose dominant requirement is hand tracking rather than aesthetic video, the **wide/main camera should not be rejected merely because its FOV is narrower**. A 60–120 Hz main-camera configuration with better light gathering, autofocus and lower distortion may outperform a nominally wider lens whose hand crops become too small or whose HFR mode is unavailable.

### Wired iPhone-to-Mac transport

The proposed “direct custom USB-C CDC-NCM” path requires substantial correction. Apple confirms that modern Mac-to-iPhone development connectivity over USB uses an IP network path and link-local IPv6, but that describes Apple's device connectivity stack, not a public API granting arbitrary applications ownership of a CDC-NCM interface. citeturn628553search8

PeerTalk is real and demonstrates Mac/iOS communication through Apple's `usbmuxd` path, exposing TCP-like services over the USB transport. However, its own macOS sandbox guidance relies on a temporary sandbox exception for `/private/var/run/usbmuxd`, which is a serious distribution warning rather than evidence for a clean public App Store interface. citeturn628553search6 `libusbmuxd` likewise describes itself as a client of the device multiplexing daemon rather than a direct USB network API. citeturn628553search7

Therefore:

**Verified capability:** Apple devices connected by cable do have an Apple-managed network/multiplexing transport. citeturn628553search8

**Published implementation evidence:** PeerTalk can tunnel app communication through usbmuxd. citeturn628553search6

**Unverified product assumption:** a sandboxed, notarised, normally distributed pair of third-party iOS/macOS apps can create and control their own direct CDC-NCM channel without unsupported entitlement or daemon access.

The strongest **supported wireless** baseline is Network.framework. Apple explicitly supports UDP, QUIC and QUIC datagrams, and now supports both Apple peer-to-peer Wi-Fi and Wi-Fi Aware paths. citeturn424314search3turn628553search3 Wi-Fi Aware arrived on iPhone in iOS 26 and is supported on iPhone 12 and later; Apple describes it as secure, peer-to-peer, high-bandwidth and low-latency. citeturn628553search0turn628553search1 In aligned 2026 OS releases, Apple also notes that Wi-Fi Aware plus QUIC is supported where earlier versions had restrictions. citeturn628553search3

Apple peer-to-peer Wi-Fi/AWDL remains attractive for compatibility but cannot be assumed to have tight tails. Apple's own networking engineer has warned of potentially large peer-to-peer latency, and a recent third-party Network.framework transport measured a long p99 tail of roughly 150–250 ms in some peer-to-peer cases. That repository is useful evidence of tail behaviour, but it is not a formal benchmark for this product. citeturn628553search9turn628553search10

The transport experiment therefore needs to log **application-produced timestamp → application-consumed timestamp**, not ping alone, under infrastructure Wi-Fi, Apple P2P Wi-Fi, Wi-Fi Aware, usbmuxd/PeerTalk and any usable tethered-IP path. Report median/P95/P99 one-way age, RTT, losses, reordering and maximum burst age at 60/120/240 messages s⁻¹. Synchronise clocks using repeated bidirectional timestamp exchanges and fit offset plus drift; do not interpret half-RTT as one-way latency unless path symmetry is validated.

### macOS input injection

A virtual HID driver is technically possible on modern macOS through HIDDriverKit, and Apple documents a virtual HID entitlement. However, DriverKit features require explicit entitlements and a System Extension packaging/distribution model. citeturn424314search6turn424314search7turn424314search8 It is consequently wrong to equate “API exists” with “any signed app can silently instantiate a distributable virtual mouse”.

For pointer and gesture injection, Core Graphics has a much simpler public path: `CGEventPost` inserts events into the system event stream. citeturn700508search1 Posting synthetic input requires user-granted Accessibility/device-control permission; Apple documents this security model explicitly. citeturn700508search2turn700508search3

**Architecture judgement:** use CGEvent-based pointer/button injection unless a true HID device abstraction has a measured compatibility benefit that justifies DriverKit entitlement and system-extension complexity. A virtual HID layer is not needed merely to move a cursor or generate clicks.

### Latency accounting

Any prior latency figure that begins at “camera frame callback” rather than physical motion is incomplete. A complete budget must include:

camera phase/sampling wait → exposure integration → sensor readout → ISP → buffer delivery → crop/preprocess → detector/landmarker → temporal estimator/prediction → serialisation → transport queue and medium → receive scheduling → Mac-side state update → gesture decision → event injection → target application's event processing → application/layout/render scheduling → compositor → display scanout.

AVFoundation sample buffers expose presentation timestamps, and callbacks provide the corresponding frame data, enabling measurement of at least the post-capture portion rather than guessing it. citeturn700508search8turn700508search9

At 60/120/240 Hz, mean **sampling-phase delay alone** is approximately 8.33/4.17/2.08 ms before exposure/readout; worst-case phase delay is one full 16.67/8.33/4.17 ms frame interval. On a 60 Hz screen another full refresh interval can be incurred between a state update and visible scanout; on a 120 Hz MacBook Pro the interval is about 8.33 ms. Current MacBook Pro displays support adaptive ProMotion up to 120 Hz plus fixed ~60 Hz modes. citeturn700508search10 These are timing bounds derived from rates, not measurements of Apple's display pipeline.

Prediction can make continuous motion **appear** closer to zero phase lag, but cannot retroactively remove onset latency for pinch, tap or unexpected direction changes. Those events must be reported separately.

## Hand tracking, model stack and training-data evidence

The practical model candidates divide into two classes: small landmark pipelines suitable for the real-time control loop, and substantially larger mesh-recovery models suitable for occasional 3D correction or teacher supervision.

| Candidate | What it actually provides | Evidence relevant to Apple deployment | Decision |
|---|---|---|---|
| **MediaPipe Hand Landmarker Full** | Palm detector + 21 landmarks/hand, handedness, relative screen depth and model-derived world landmarks; configurable multiple hands | Official iOS package/sample exists; 7.8 MB FP16 bundle is available; Google gives Pixel 6 whole-pipeline CPU/GPU measurements, not iPhone ANE measurements. citeturn321225search32turn734829search3turn734829search5 | **Primary baseline** |
| **MediaPipe Hands Core ML port** | Same basic detector/landmarker graph converted to Core ML | Third-party port reports ANE execution and very low M4-Mac latency, showing conversion viability, but single-hand Mac results cannot be transferred to iPhone/two-hand workloads. citeturn734829search4 | **High-priority benchmark candidate** |
| **Apple Vision `VNDetectHumanHandPoseRequest`** | Native Apple 2D recognised hand joints, configurable maximum hand count | Fully public Vision API; no Apple-published latency/accuracy guarantee for this unusual bottom-up viewpoint. citeturn424314search5 | **Control baseline**, especially for integration simplicity |
| **HaMeR** | Image → MANO hand mesh/pose/camera using large transformer architecture | Official code/models released; full checkpoint is very large and not designed as a 120 Hz mobile tracker. citeturn321225academia60turn321225search21 | **Teacher/offline or low-rate correction**, not critical loop |
| **WiLoR** | End-to-end hand localisation and MANO reconstruction with ViT-Large backbone | Official implementation and weights exist; CVPR work uses a ViT-Large backbone, making it a poor default for high-rate iPhone inference without compression. citeturn321225search4turn321225search58 | **Accuracy/reference model** |
| **WiLoR-mini / MLX port** | Simplified WiLoR inference; Apple-Silicon MLX implementation exists | Useful Mac-side experimental path, but not an iOS production runtime and its published performance claims are repository-specific. citeturn734829search1turn734829search2 | **Mac-side experimental 3D** |
| **Fast-HaMeR-family work** | Distilled/optimised HaMeR variants | The academic Fast-HaMeR paper shows smaller backbones approaching HaMeR accuracy with substantially better speed; separate `fasthamer` software reports ANE Core ML execution on M4 Mac. These are distinct pieces of evidence and must not be conflated. citeturn734829search6turn734829search0 | **Promising slow-path model; needs iPhone validation** |

The official MediaPipe task can be downloaded as:

`https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task`

Google's model card specifies a 192×192 detector and 224×224 landmark crop, RGB normalised to `[0,1]`; the landmark network produces hand-presence, handedness, 21 screen-space 3D coordinates and 21 model-derived metric-scale coordinates. citeturn734829search7 The bundle is Apache-2.0 licensed according to the official model card. citeturn734829search7

HaMeR official project/code: `https://geopavlakos.github.io/hamer/` and `https://github.com/geopavlakos/hamer`. citeturn321225search1turn321225search5 WiLoR: `https://github.com/rolpotamias/WiLoR`. citeturn321225search4 Fast-HaMeR paper/code lineage: the 2026 paper reports a knowledge-distillation approach and links a public implementation. citeturn321225academia59

The biggest unresolved inference question is not “can an ANE run a hand model?” but **what is the two-hand steady-state cost on the target iPhone, including crop generation, detector refreshes, Core Video/Metal conversions, postprocessing and thermals?** The available M4 Mac Core ML numbers are encouraging but cannot answer that. citeturn734829search4 The benchmark must alternate one-hand/two-hand, tracking-only and reacquisition frames, use actual camera `CVPixelBuffer`s, record Core ML compute-device instrumentation, and report median/P95/P99 for at least 30 minutes.

### Dataset audit and bottom-up viewpoint

FreiHAND contains 32,560 unique captured training poses expanded to 130,240 background variants, with 21 keypoints, segmentation, camera intrinsics, hand scale and shape annotations; its terms prohibit commercial use. Its authors explicitly document poor cross-dataset generalisation as a motivation for the dataset. citeturn549223search0turn549223search6 That last point is directly relevant: good performance on standard front/oblique hand benchmarks is not evidence for a desk-level upward camera.

InterHand2.6M is far larger and includes single and interacting hands—about 2.59 million frames in the official release—and provides multi-camera capture-derived 3D annotations and MANO fits. Its dataset licence is CC BY-NC 4.0, so it is not straightforward commercial-product training material. citeturn549223search1turn549223search2

HO-3D is particularly useful for occlusion and hand-object interaction but is dominated by right-hand manipulation sequences and carries non-commercial/research restrictions. citeturn549223search5turn549223search8 DexYCB similarly offers multiview RGB-D hand-object captures with ten subjects and is CC BY-NC 4.0. citeturn549223search4 These are valuable **evaluation/teacher datasets**, but their licences prevent simply mixing them into a proprietary training corpus without legal review or separate permission.

None of those datasets establishes robust coverage of the exact production geometry: phone on a desk, camera below the palm, fingers foreshortened upward, desk-edge occlusion and two hands entering from the user's side. Consequently:

**Verified:** existing datasets contain strong 3D, multiview, interaction and occlusion supervision. citeturn549223search0turn549223search2turn549223search4

**Reasonable engineering conclusion:** conventional augmentation—rotation, perspective, exposure, blur and synthetic background—should be applied before retraining anything, but rotation alone cannot synthesize the visibility and self-occlusion statistics of a genuinely low camera.

**Unverified hypothesis:** stock MediaPipe or Vision may nevertheless be adequate because the landmark crop model has broad synthetic training. MediaPipe reports training on about 30,000 real images plus rendered synthetic hand data, but does not publish a bottom-up desk-view benchmark. citeturn561842search1

The correct dataset experiment is therefore a **production-view challenge set first**, not immediate custom training: at least 20–30 users, both hands, representative skin tones, sleeves/jewellery, one- and two-hand interactions, contact poses, fast motion, daylight/night light, and each candidate phone placement. Ground truth can be obtained with a calibrated second camera or a research-grade optical tracker. Run stock MediaPipe, Apple Vision and a mesh model blindly against it. Only if the failure distribution is material should fine-tuning begin.

For adaptation, the strongest route is teacher-student supervision: use multiview calibrated cameras or a high-quality HaMeR/WiLoR-style teacher plus geometric consistency to create pseudo-labels, then train/distil the lightweight crop model on production-view imagery. This separates **annotation equipment** from **shipping sensors**, exactly as the brief requests.

## Metric 3D, optical geometry and physical placement

MediaPipe's “world landmarks” should not be interpreted as a measured depth camera. Google describes them as hand-centred metric-scale coordinates predicted from an articulated model; its model card says the depth/world estimate is learned using synthetic GHUM-model supervision. citeturn561842search0turn561842search12 A monocular image still permits multiple combinations of hand scale, camera distance and pose that project similarly, especially under foreshortening and occlusion.

MANO is a useful anatomical prior because it is a compact articulated hand model learned from high-resolution 3D scans, but fitting a plausible MANO hand does not by itself establish the absolute camera-space location of that hand. citeturn561842search3 Individual hand-scale calibration is therefore important if PnP or model fitting is used to infer camera distance from known bone lengths.

The most defensible metric pipeline is:

camera calibration and distortion model → robust 2D keypoints → calibrated personal bone-length prior → pose/mesh fit or PnP-like optimisation → desk-plane/contact constraints → temporal filtering → occasional absolute-depth or multiview correction.

For fingertip control, full mesh recovery is usually unnecessary. Pointer direction, pinch state, palm orientation and desk intersection can often be represented by 2D keypoints plus a small number of relative-depth variables. This is **2.5D**, and it should be preferred where the interaction has no semantic need for absolute fingertip depth.

LiDAR is useful precisely because it can provide absolute distance. Apple describes ARKit `sceneDepth` as metric distance from the camera plane and supports it on LiDAR-capable devices. citeturn561842search5turn561842search6 AVFoundation also explicitly supports depth at a lower rate than video through `activeDepthDataMinFrameDuration`, and warns that depth delivery can increase load and reduce sustainable video rate. citeturn561842search7 That strongly supports an asynchronous fusion design: e.g. high-rate RGB landmarks with low-rate depth anchoring of palm/root scale, without blocking each RGB update.

TrueDepth is metrically stronger than dual-camera disparity because Apple characterises its depth accuracy as absolute, but its physical placement on the front of an iPhone is awkward for a phone lying beside a MacBook and therefore is not automatically the best production geometry. citeturn561842search9

### Placement

A phone lying perfectly flat, rear camera up, maximises mechanical simplicity but creates three geometric problems: heavy finger-on-finger occlusion, strong foreshortening, and an invisible region at/below the camera's optical plane. A physical fingertip contacting the same desk plane as the phone body can indeed be outside direct visibility near the device because the sensor is elevated inside the camera bump while the contact point lies essentially on the desk plane.

The strongest default placement is therefore **low oblique rather than exactly vertical**: immediately in front of or slightly to one side of the MacBook, tilted towards the user's hands enough that the desk plane is visible behind and around the fingertips. That sacrifices some symmetry but produces parallax between fingertip height and desk position and makes contact trajectories observable before contact. This is an engineering conclusion that must be validated experimentally, not a published Apple recommendation.

For each placement, measure four quantities rather than subjective “coverage”: percentage of interaction volume visible by both hands; median fingertip pixel diameter; per-joint occlusion rate; and geometric conditioning of desk-plane intersection. A second camera—Mac webcam or a second iPhone camera mode if synchronisation permits—has disproportionately high value near contact because even a weak second view can resolve which side of the desk plane the fingertip trajectory occupies.

A production contact estimator should never depend on the final contact frame being visible. Extrapolate the last 20–50 ms of fingertip trajectory to the calibrated desk plane and fuse that predicted intersection with a vibration/contact timestamp. The vibration event identifies **when**; optical geometry identifies **where**.

## Desk taps and surface localisation

The four problems in the brief must remain separate.

**Tap existence** is relatively easy: microphones and accelerometers detect impulsive transients well.

**Contact time** is harder but still tractable; a high-rate accelerometer can produce a sharper onset than video.

**Region classification** can work after desk-specific calibration.

**Continuous XY** is a wave-propagation localisation problem and must not be inferred from success on region classification.

Holo is instructive because it is unusually careful about its own limits. It uses the Mac microphone, a 90 ms multichannel analysis window, spectral/temporal features and a regularised classifier; it deliberately uses four broad zones, requires configuration-specific calibration, and explicitly states that useful physical accuracy still has to be measured on each machine/desk/room. citeturn430087search0 DeskTap is substantially the same design family: four-zone microphone classification, calibration and held-out evaluation, not physics-based continuous XY localisation. citeturn430087search2

ghost_pad is an important negative result: its author found that single-microphone spectral fingerprints were dominated by tap force, exact tap mechanics and device/desk geometry; coarse distant zones sometimes separated, but finer location classification collapsed. citeturn430087search1 That is consistent with the identifiability problem: one acoustic waveform contains rich location-dependent information, but force, finger, coupling, multipath and structural resonances are confounders.

UbiTap shows that continuous localisation is not physically impossible. It exploits **frequency-dependent flexural-wave dispersion**, estimating distance from frequency-specific arrival times rather than relying primarily on a memorised spectrum. Its prototype reported sub-centimetre localisation on several surfaces; on one wooden-table experiment, the paper reports a 98th-percentile error of 0.76 cm after calibration. citeturn430087search3turn430087search4 Crucially, UbiTap's method estimates propagation distance separately for microphones and then combines them, which avoids requiring tightly synchronised clocks between devices. citeturn430087search4 That is much more promising than naïve cross-device TDOA.

### MacBook SPU accelerometer

The newly exposed Apple-Silicon SPU path is technically important but product-risky. Multiple open-source projects identify an undocumented `AppleSPUHIDDevice`, typically vendor page `0xFF00`, with accelerometer and gyro reports accessed through IOKit/HID. citeturn308555search0turn308555search5

The repos disagree superficially about rate because they use different report-interval/decimation settings. One implementation defaults around 100 Hz and states that this is decimated from a roughly 800 Hz source; another supports `decimation=1` to request approximately 800 Hz. citeturn308555search0turn308555search4 Tunk reports a measured sustained 796 Hz on one M4 Max MacBook, with sensor-to-callback p95 of 0.34 ms, but explicitly limits those measurements to that one machine. citeturn308555search3

Model support is not yet sufficiently established for a shipping requirement. MacTap says it expects M2 and later plus several M1 Pro/Max/Ultra machines; the section9 library similarly claims M2–M5 families, but individual projects have tested only a narrow subset. citeturn308555search2turn308555search6 There is no primary Apple documentation promising the sensor, report descriptor or report interval, and the interface is explicitly undocumented. Some implementations require `sudo`; Tunk reports that it runs unsandboxed and needs Input Monitoring/Accessibility. citeturn308555search4turn308555search3

Therefore the SPU accelerometer is an excellent **experimental fusion sensor**, but not yet a safe mandatory production dependency.

The M4 Air question specifically remains unresolved in published controlled testing. It should be tested directly on every M4 Air SKU by enumerating `AppleSPUHIDDevice`, requesting intervals from 1.25 ms upward, recording actual report intervals, timestamp quantisation, dropped reports and signal spectra from controlled impulses at known desk locations. No repository result should be promoted to “M4 Air supported” until that matrix exists.

### Best multimodal design

For product-quality desk input, the strongest architecture is **optical XY + vibration onset**, optionally enriched with audio. The phone tracker already estimates fingertip trajectory and desk-plane crossing; the Mac or iPhone accelerometer supplies a high-SNR physical contact timestamp. Audio can then improve false-positive rejection or desk-specific zone confidence rather than carrying the full inverse-localisation burden.

Four to eight regions are plausibly learnable on favourable rigid surfaces after per-desk calibration, but the literature and available prototypes do not establish a universal number. Continuous XY from stock sensors is an **unverified hypothesis** unless the system implements a dispersion-aware or similarly physics-grounded method and is validated across wood, laminate, glass, metal, mats, repositioning and different tap mechanics. UbiTap proves possibility in a controlled design, not commodity-Mac universality. citeturn430087search4

An especially strong experiment is self-labelling: use optical tracking to obtain desk-coordinate labels for hundreds of natural taps, then train a per-desk classifier/regressor on synchronised microphone/SPU/iPhone-IMU windows. Evaluate on held-out locations and on a later session after the laptop has been deliberately moved 2, 5 and 10 cm. If performance collapses after repositioning, the acoustic model is an environmental fingerprint, not a stable spatial sensor.

## Gaze, semantic targeting and interaction architecture

RGB webcam gaze should be treated as an intent sensor rather than an eye tracker comparable with Vision Pro hardware.

GazeCapture/iTracker remains an instructive commodity-camera baseline: its dataset contains roughly 2.5 million frames from more than 1,450 users; the original model ran at about 10–15 fps on contemporary mobile hardware and reported smartphone screen errors around 1.7 cm without personal calibration and 1.3 cm with calibration. citeturn617858search0turn617858search2 Its released code, model and dataset are research-only, so it is not a drop-in commercial component. citeturn617858search1

MPIIGaze was collected during natural laptop use from 15 people over months and therefore matches the laptop-viewing context better, but its older cross-person results are much too inaccurate for individual-control targeting without newer modelling and calibration. citeturn617858search5 ETH-XGaze gives more extreme head-pose coverage and more than a million high-resolution images, with official baseline code and pretrained model. citeturn617858search3turn617858search4 Gaze360 provides unconstrained head/gaze coverage and official code/weights, while L2CS-Net provides released pretrained Gaze360 weights and reports materially lower angular error than the original Gaze360 model on that benchmark. citeturn617858search7turn617858search8turn617858search9

Even a seemingly small angular error is large on a laptop display. At a 600 mm viewing distance, a 3° angular error corresponds geometrically to about 31 mm, 5° to about 52 mm and 10° to roughly 106 mm. On a ~254 ppi MacBook Pro panel, 31 mm is around 310 pixels. The panel density figure is from Apple's hardware specification; the angle-to-mm numbers are geometric calculations, not measured gaze performance. citeturn700508search10

That makes the realistic hierarchy:

**Monitor identification:** readily plausible.

**Window identification:** plausible with calibration/head pose and semantic context.

**Broad region:** plausible.

**Individual UI element from raw gaze coordinates:** unreliable unless targets are large or heavily snapped.

**Pixel-precise pointing:** not credible from normal webcam gaze alone.

macOS Accessibility substantially changes the calculus because an application can query UI element positions in screen coordinates and can hit-test the element under a candidate coordinate. citeturn700508search4turn700508search5turn700508search6 The correct model is therefore probabilistic: estimate gaze distribution + head pose + recent hand direction + window z-order + accessibility element geometry; compute candidate target probabilities; use pinch to confirm. This copies the **division of labour** of Vision Pro—targeting separate from confirmation—without pretending the underlying sensor accuracy is equivalent.

AirPods IMU/head orientation can improve the prior over screen/monitor and compensate for large head rotations, but it cannot substitute for eye direction. Head pose should narrow the candidate area; gaze should rank targets inside it; hand direction should override or refine ambiguous cases.

The most robust interaction architecture is likely **gaze-assisted relative hand pointing**, not pure gaze-plus-pinch or pure free-space hand pointing. Gaze selects a semantic neighbourhood quickly, hand motion supplies high-frequency fine adjustment, and pinch supplies confirmation. This also reduces clutching because the hand need not traverse the whole display coordinate range.

## Corrected responsiveness model and revised architecture

The architecture should maintain separate latency paths because a single “motion-to-photon” number conceals the interactions that users actually notice.

| Interaction | Dominant irreducible terms | Prediction helps? | Required measurement |
|---|---|---|---|
| Continuous cursor | camera phase + capture/ISP + landmarks + transport + event/render/display | **Yes, strongly**, for smooth predictable motion | LED/photodiode or high-speed-camera motion-to-visible-pixel test plus internal timestamps |
| Pinch onset | camera phase + exposure/ISP + landmark/gesture confidence + transport + event/render | Limited; premature prediction causes false clicks | instrumented physical pinch reference + visible response |
| Pinch release | same plus hysteresis/debounce | Limited | same, with drag-release separately |
| Drag | continuous pointer path plus onset/release boundaries | Yes during motion | path lag and release endpoint |
| Desk tap | sensor sampling + vibration onset detector + optical XY fusion + action/render | Little need for position prediction if contact timestamp is fast | piezo/reference contact trigger + app event timestamp |
| Gaze selection | webcam exposure + gaze/head inference + semantic target resolution + pinch confirmation | Gaze may be temporally smoothed; pinch remains event-bound | eye-target ground truth plus confirmation timing |
| Reacquisition | detector invocation + crop acquisition + identity/handedness stabilisation | No | forced occlusion-duration sweep |

At 60 Hz tracking, excellent **steady-state** cursor feel is possible if the motion model is predictable and the Mac renders at a higher cadence using extrapolated state; the raw observation age can nevertheless be tens of milliseconds. 120 Hz halves the average and worst sampling-phase terms, which matters particularly for onset, direction reversal and fast small hand motion. 240 Hz halves them again, but only gives a useful system benefit if exposure, ISP, inference and transport do not dominate. These are sampling-rate consequences, not measured product performance.

For a 60 Hz MacBook Air display, there is a hard visual quantisation interval of about 16.7 ms; for a 120 Hz ProMotion path it can be about 8.3 ms. Consequently, spending major engineering effort to reduce hand inference from, say, 2 ms to 1 ms cannot compensate for a stale 20 ms transport queue or missed display refresh. The system must optimise **packet/frame age**, not merely component throughput.

### Revised reference architecture

**Camera and placement.** Use the iPhone rear camera whose *measured* HFR format, exposure behaviour, optics and hand pixel density are best—not automatically Ultra Wide. Start evaluation with the main/wide camera at 60 and 120 Hz and compare against Ultra Wide where the latter actually exposes suitable formats. Place the phone low-oblique in front of or beside the MacBook with the desk plane visible, rather than perfectly flat as the default.

**iPhone real-time optical path.** Use MediaPipe Hand Landmarker Full as the reference model and benchmark a Core ML conversion against MediaPipe/LiteRT on the actual target iPhones. Track two hands with persistent ROIs so palm detection is occasional rather than per-frame. Transmit timestamp, sequence number, hand identity, confidence, 21 image landmarks, relative depth/world outputs, ROI and optional covariance/state flags—not video. MediaPipe's own pipeline already embodies detector-on-reacquisition rather than detector-every-frame operation. citeturn734829search3

**3D path.** Calibrate camera intrinsics/distortion and desk plane. Calibrate user hand scale once using known pose or measured bone length. Treat learned 3D landmarks as priors. Estimate interaction-specific 2.5D state continuously and apply asynchronous absolute-depth corrections when LiDAR/depth is available. Use HaMeR/WiLoR/Fast-HaMeR-like mesh inference only at a slower cadence, during calibration, or as a teacher/reference unless target-device benchmarking demonstrates that it adds enough accuracy at acceptable energy/latency. Apple's own API supports lower-rate depth delivery, so this multirate architecture is native to the platform. citeturn561842search7

**Transport.** Default supported path: Network.framework datagrams with sequence numbers, capture timestamps and latest-state semantics. Benchmark infrastructure Wi-Fi, Wi-Fi Aware and Apple peer-to-peer separately. Prefer Wi-Fi Aware on supported OS/hardware if its measured tails are better; do not assume marketing “low latency” settles the question. citeturn628553search0turn628553search3 A wired path should be added only after proving a distributable mechanism. usbmuxd/PeerTalk is a valid laboratory benchmark candidate, but its sandbox history makes it inappropriate to declare the production solution without entitlement/distribution verification. citeturn628553search6

**Mac estimator.** Maintain a timestamped state estimator that consumes the latest optical state, predicts continuous pointer state to display time, handles confidence decay and reacquisition, and never queues obsolete packets. Pinch onset/release uses a separate low-hysteresis state machine from pointer smoothing.

**Desk interaction.** Calibrate the desk plane optically. Estimate tap XY from fingertip trajectory/plane intersection. Detect contact time from whichever local vibration path proves lowest-latency and most distributable—initially iPhone IMU, with Mac SPU as an experimental enhancement rather than required dependency. Use microphone/structural features for validation or region confidence, not as the sole XY source. SPU sensing remains undocumented and model-dependent despite compelling ~800 Hz experimental results. citeturn308555search3turn308555search5

**Gaze/head path.** Run Mac webcam head/gaze inference at its native useful rate, not in the 120 Hz hand loop. Treat it as a probability distribution over monitors/windows/elements. Fuse it with accessibility-element rectangles and hand direction. Use pinch as confirmation. Accessibility provides both element screen geometry and point-based element lookup. citeturn700508search4turn700508search6

**Input integration.** Use public Core Graphics event posting with the required Accessibility authorisation unless a measured compatibility problem genuinely requires HIDDriverKit. Virtual HID is technically available but entitlement/system-extension constrained. citeturn700508search1turn424314search6

### Evidence classification and unresolved experiments

**Verified capabilities:** AVFoundation exposes format-specific frame-rate ranges; MediaPipe/Apple Vision support multi-hand landmarks; Network.framework supports UDP/QUIC and Apple peer-to-peer networking; Wi-Fi Aware is available on modern iPhones; macOS Accessibility exposes UI geometry; CGEvent injection exists; LiDAR/TrueDepth provide metric depth paths; DriverKit exposes virtual-HID facilities under entitlement. citeturn424314search0turn424314search5turn628553search0turn700508search4turn561842search5turn424314search6

**Published measurements:** MediaPipe's Pixel-6 latency benchmark; Fast-HaMeR-family accuracy/speed trade-offs; GazeCapture error; UbiTap localisation; Tunk's one-machine SPU sampling figures. They are valuable but must remain attached to their original hardware and workload rather than being extrapolated to an iPhone Pro/MacBook product. citeturn734829search3turn734829search6turn617858search0turn430087search4turn308555search3

**Reasonable engineering conclusions:** high-rate 2D/2.5D landmarks plus asynchronous metric correction are safer than putting dense mesh recovery in the critical loop; a tilted/oblique desk camera is geometrically better conditioned for contact than a perfectly flat upward camera; optical XY plus vibration timing is more robust than attempting stock single-microphone continuous localisation; gaze is most useful as semantic target narrowing; stale-packet suppression and display-time prediction matter more than headline model FPS.

**Unverified hypotheses:** sustained 120/240 Hz Ultra Wide capture on every target iPhone; sub-5 ms two-hand ANE processing on iPhone; robust centimetre-level monocular fingertip depth from a bottom-up view; stable M4 Air SPU access at ~800 Hz in a distributable app; continuously accurate desk XY from stock Mac/iPhone acoustic sensors; webcam gaze accurate enough for unsnapped individual controls; usbmuxd or CDC-NCM as a clean consumer-distribution transport.

**Experiments required before those hypotheses become architecture facts:** enumerate and thermally stress every camera format; profile two-hand inference with real camera buffers and compute-device traces; create a ground-truthed bottom-up hand dataset; measure fingertip and pinch 3D error against calibrated multiview/depth reference; perform held-out desk localisation across materials and repositioning; test SPU presence/rate/permissions on M4 Air and recent Pro SKUs; measure Network.framework and wired paths using application-level one-way packet age and p99 tails; and measure true physical-motion/contact-to-visible-response latency with an independent high-speed or electronic reference. Until those measurements exist, attaching a single “Vision Pro-like latency” or “Ultraleap-like accuracy” number to this architecture would not be technically justified.