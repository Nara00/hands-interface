# Air Control: Wild Ideas for Demos That Make People Ask "How?"

Build one demo first: a fluid that your bare hand pushes through. It should run 100,000 to 300,000 MLS-MPM particles in Metal, with a collider made of signed-distance capsules built from your 21 landmarks per hand at 240 Hz. A Vision Pro version of this exists only as a 65K-particle research prototype.\[1\] On a laptop, with no headset, it hits harder than any pointer demo. The second demo is an air instrument that predicts a strike before it lands, which gets around your roughly 20–30 ms pipeline.

**Resumen (español):** La demo más impactante y viable es un fluido de partículas (MLS-MPM en Metal) que la mano empuja en tiempo real; la segunda, un instrumento aéreo (theremin/MPE) con disparo predictivo para esconder la latencia. Varias ideas del brief chocan con la física del montaje: con las cámaras traseras hacia arriba, la pantalla del iPhone queda boca abajo y el LiDAR mira al techo, no a la mesa. El Mac no tiene chip UWB. Los sensores de ángulo de tapa e IMU del MacBook sí se pueden leer, pero solo mediante IOKit no documentado.

## TL;DR

- **Build first:** a "hand in water" MLS-MPM fluid, or smoke/ink, pushed by capsule colliders from your 240 Hz skeleton. Published work shows about 100K particles in real time on an integrated GPU (WebGPU) and 65K particles driven by Vision Pro hand capsules on an M2 Max. Feasibility is 4/5 and a prototype takes about a week.
- **The instrument works for continuous sound and not yet for drums.** The theremin's just-noticeable latency is about 20–30 ms, but percussive instruments need ≤10 ms with ≤1 ms jitter. Your 12 ms camera-to-packet median plus audio output puts continuous control in range only with wired headphones. AirPods are out for playing: Stephen Coyle measured 144 ms for AirPods Pro (2019), and 126 ms for AirPods Pro 2 in a later test reported by Notebookcheck (2022).
- **Some ideas are hardware-blocked:**
  - Mac–iPhone UWB does not work, because Macs have no UWB radio.
  - LiDAR sees hands and the ceiling, not the desk, and it runs at 30 Hz (AVFoundation) or 60 Hz (ARKit), not 240 Hz.
  - The phone's screen and front camera face the desk in your mounting.
  - The MacBook lid-angle and 800 Hz IMU streams are readable today, but only through undocumented IOKit HID.

## Key Findings

### Platform facts that decide what is possible

| Fact | Status | Source type | Consequence for Air Control |
|---|---|---|---|
| MacBook lid angle sensor | Readable via IOKit HID: Apple vendor 0x05AC, product 0x8104, usage page 0x20, usage 0x8A, feature report 1, UInt16 degrees. It works without sudo in `gyro-mac`. It is present since the 2019 16-inch MacBook Pro.\[2\] | Community reverse-engineering (samhenrigold/LidAngleSensor, gyro-mac, lidder, lid-angle-rs)\[3\]\[4\]\[5\] | Usable for demos. It is **not** a public API, so it is not safe for the App Store. |
| MacBook accelerometer and gyroscope | Bosch BMI286 behind the Sensor Processing Unit (AppleSPUHIDDevice), read through IOKit HID at about 800 Hz. Needs root. Projects report it on M2 and later plus the M1 Pro, but not on the base M1.\[6\]\[7\]\[8\] | olvvier/apple-silicon-accelerometer, taigrr/spank, MacSlapApp\[9\] | You can detect knocks and slaps on the chassis or desk (the "Knock" and "SlapMac" apps already do this).\[6\] It is undocumented and needs root. |
| Nearby Interaction / UWB | The framework covers "devices with an Ultra Wideband (UWB) chip, such as iPhone 11 or later, Apple Watch, and third-party accessories".\[10\] The docs list Mac Catalyst availability, but no Mac is described as having a UWB chip.\[11\] | Apple documentation | **Mac↔iPhone UWB ranging is not possible** on this hardware (inference from Apple's device list). Use acoustic or camera localisation instead. |
| LiDAR depth | ARKit `sceneDepth` gives 256×192 at 60 Hz with a confidence map. AVFoundation `builtInLiDARDepthCamera` gives 320×240 at 30 fps maximum ("all of the formats have a 'Depth Max FPS' of 30 fps", Apple DTS). Community sources put the nominal range at about 0.3–5 m.\[12\]\[13\]\[14\]\[15\] | WWDC20 "Explore ARKit 4", Apple Developer Forums | It cannot run at 240 Hz. Hands at 20 cm sit below the comfortable range. In your flat, rear-cameras-up mounting it looks at hands and the ceiling, **not at the desk**. |
| Desk View | `AVCaptureDevice.DeviceType.deskViewCamera` has been public since macOS 13. "Desk View device currently supports one streaming format in 420v pixel format." It works with a mounted iPhone and, per community projects, with certain recent Macs' own cameras.\[16\]\[17\]\[18\] | WWDC22 "Bring Continuity Camera to your macOS app" | Your iPhone is busy as the hand sensor. A desk-surface view must come from the Mac's own camera, where the model supports it (verify on your Mac). |
| Core Haptics | Event-based audio-haptic synthesizer on iPhone 8 and later. It supports synchronised audio and haptics plus transient and continuous events.\[19\]\[20\] | WWDC19 sessions 520, 223 and 810\[21\]\[22\] | The phone can be a "thump" generator on the desk. No source measures how well desk propagation reaches a hand. |
| Vision Pro reference | The visionOS 2 `HandTrackingProvider` "will now deliver this data at display rate", and ARKit can "predict HandAnchors that are expected to exist at a given time in the near future". UploadVR: "On visionOS 1 the system provided developers with hand tracking poses at 30Hz. On visionOS 2 hand tracking poses are provided at the display refresh rate, typically 90Hz." Its visionOS 26 coverage adds that "Apple says the underlying hand tracking algorithm actually samples the sensors at 90Hz." | WWDC24 session 10100; UploadVR | Your 240 Hz stream is a higher update rate than Vision Pro's 90 Hz developer hand data (the fair comparison is against 90 Hz, not 30 Hz). That is a genuine "nobody has seen this" talking point (inference). Copy Apple's predicted-anchor idea for anything glued to the hand. |

### Latency tolerance for instruments (measured by others)

- **Wessel & Wright guideline:** ≤10 ms latency with ≤1 ms jitter. Jack, McPherson et al. tested a percussive instrument. Players rated a constant 20 ms, and 10 ms ± 3 ms of jitter, significantly worse than 0 ms. A stable 10 ms was acceptable.\[23\]\[24\] For comparison, Mäki-Patola & Hämäläinen (2004) cite Dahl & Bresin (2001), who tested 4 professional musicians: "latencies of over 55ms degrade the performance of playing a percussion instrument without tactile feedback".
- **McPherson, Jack & Moro (NIME 2016):** "even under a reductive best-case scenario, a microcontroller connected to a computer by USB fails to meet the 10ms action-to-sound latency standard". Jitter followed the audio block size.\[25\]
- **Continuous-sound gestural instruments are far more forgiving.** Mäki-Patola & Hämäläinen (ICMC 2004, Helsinki University of Technology) put an analog Enkelaar theremin through a Boss GX-700 delay and collected 624 comparisons from 16 subjects: "the just noticeable difference (JND) is between 20 and 30 milliseconds. After that, the probability of detecting latency increases linearly… When playing slow passages with vibrato, even high latencies were not noticed." In a pitch-matching task, the time to match a pitch degraded by roughly five times the added latency.
- **Mac audio output path (community measurements, not Apple figures):**
  - A 32-frame buffer is 0.67 ms at 48 kHz.\[26\]
  - Ableton Live on a Mac reported about 19.8 ms of *output* latency at a 32-frame buffer on the built-in path.\[27\]
  - One Max user saw round-trip latency drop by about 15 ms when switching to the headphone jack.\[27\]
  - Another user measured 33.8 ms round trip with built-in mic and speakers at 32 samples.\[28\]
- **AirPods:** Stephen Coyle (stephencoyle.net, December 2019) measured AirPods Pro at 144 ms from trigger to sound, the average of 19 measurements, against 274 ms for AirPods 1 and 178 ms for AirPods 2. He later measured 126 ms for AirPods Pro 2 (reported by Notebookcheck, November 2022). An Apple forum developer measured 180–220 ms in practice, with `outputLatency` reporting about 160 ms.

**What this means for you (inference):**

| Output path | Estimated latency | Verdict |
|---|---|---|
| Wired headphones from the Mac | 12 ms (camera to packet) + a few ms transport over cable + a few ms audio ≈ 15–25 ms | Inside the theremin JND |
| Built-in speakers | ≈ 35 ms | Noticeable |
| AirPods | ≥ 150 ms | Unplayable for performance; fine for ambient sonification |

Hitting 10 ms for percussion requires **prediction**: your Kalman look-ahead already exists, so fire the strike sound at the predicted lowest point.

### Physics you can feel (measured by others)

- **MLS-MPM:** Hu et al., SIGGRAPH 2018, "allows all MPM simulations to run two times faster than before"; "MLS-MPM halves the number of FLOPs needed for each particle". It needs no neighbour search, which is why it suits GPUs.\[1\]\[29\]\[30\]
- **Browser-scale results:** matsuoka-601's WebGPU-Ocean reports "~100,000 particles on integrated graphics and ~300,000 particles on decent GPUs". Its Splash repository has a "million" branch with up to 1.6M particles.\[31\]\[32\]
- **Closest prior art to your idea (DELUGE, arXiv 2609.19750):**
  - A Vision Pro user "manipulates 65K fluid particles with bare-hand tracking".\[1\]
  - Hand joints become sphere colliders and bones become capsule colliders (r = 8 mm), uploaded to the MLS-MPM kernel every frame.\[1\]
  - The kernel evaluates the signed distance from each particle to the nearest collider.\[1\]
  - It runs on an Apple M2 Max with Metal kernels, with the sim at 60 fps and hand joints sent at 90 Hz.\[1\]
  - Its median end-to-end latency is 71.5 ms over a LAN, because the simulation is remote.\[1\] A local Mac sim avoids that.
- **Position Based Dynamics** (Müller et al. 2007) is unconditionally stable. Kinematic attachment works by setting the inverse mass to zero. It ran cloth with 1,364 vertices at 30 fps including self-collision on a 2007 Pentium 4.\[33\]
- **Höll et al. (IEEE VR 2018)** used "three capsules per finger and one cuboid for the palm" with Leap Motion and ran at more than 60 fps.\[34\]\[35\] They note that Leap's Interaction Engine grasps in "a non-physics-based way".\[36\]

### Sensing nobody expects (measured by others)

- **SoundWave (Gupta et al., CHI 2012)** plays 18–22 kHz tones from laptop speakers and reads the Doppler shift at the microphone. Its stated limit: "The Doppler Effect only senses motion… if you simply keep your hand in front of it… we simply cannot detect."\[37\]\[38\]
- **FingerIO (Nandakumar et al., CHI 2016)** is OFDM active sonar on a phone's own speaker and microphones. It reaches 8 mm average 2D accuracy at 169 frames/s on a Galaxy S4, and 1.2 cm on a smartwatch.\[39\]\[40\]
- **LLAP** reports 3.5 mm accuracy in 1D, 4.57 mm in 2D, and under 15 ms latency, per an arXiv survey.\[39\]
- **Unverified on your hardware:** no source confirms the high-frequency (>18 kHz) response of MacBook or iPhone speakers and microphones, or whether macOS voice processing filters it. Treat this as a measurement to do on day one.

### Hands as content (measured by others)

- **HaMeR (CVPR 2024)** is the state-of-the-art monocular hand mesh model, with 671M parameters. It runs at 27 FPS on a GPU according to the Fast-HaMeR paper.\[41\]\[42\]
- **`fasthamer`** runs the whole HaMeR model as one Core ML program on the Neural Engine, at about 30 FPS end-to-end with two hands at 640 px on a fanless M4 MacBook Air, and about 26 FPS from a webcam.\[43\]
- **Gaussian-splat hand avatars** are an active area: GaussianHand (TVCG 2024, "real-time"), JGHand, HandSCS (2025), and InstantHand (single-image feed-forward). Most are initialised from the 778-vertex MANO mesh. For full bodies, Human Gaussian Splatting (HuGS, Moreau et al., CVPR 2024) reports: "We render an image of size 512x512 in ≈12 ms or 80 fps on a single Tesla V100."

### AI and accessibility (measured by others)

- **GestureGPT (ISS 2024 Best Paper)** turns hand landmarks into natural-language finger-state descriptions. Three LLM agents (description, inference, context) then map free-form gestures to interface functions zero-shot.\[44\]
- **1€ filter (Casiez et al., CHI 2012)** is a speed-adaptive low-pass filter that "has less lag using a reference amount of jitter reduction" than a moving average. The authors note that with "40-50 ms of inherent system lag… that leaves less than 10-20 ms for the filter". They also cite results that 75 ms of lag raised mouse movement times by 16%.\[45\]\[46\]

## Details: 30 ideas

Feasibility runs from 1 (not possible on this hardware) to 5 (straightforward). Effort is in days for a demo-grade prototype by one engineer who already owns your engine.

| # | Idea | Why it amazes | Sensors and APIs | Closest prior art | Feas. | Days |
|---|---|---|---|---|---|---|
| 1 | **Hand in water**: MLS-MPM fluid pushed by capsule and sphere SDF colliders from both 21-landmark skeletons | Liquid parts around each finger with no headset or glove | 240 Hz landmarks; Metal compute (P2G/G2P with atomics); screen-space fluid rendering | Hu et al. 2018 MLS-MPM; WebGPU-Ocean; DELUGE (Vision Pro, 65K particles) | 4 | 6–8 |
| 2 | **Smoke and ink from the fingertips**: 2D or 2.5D grid fluid with fingertip velocity as the force | Cheapest "alive" effect; 240 Hz velocity makes swirls crisp | Landmarks; Metal compute | Stable-fluids family; WebGPU fluid demos | 5 | 2–3 |
| 3 | **Curtain or cloth you part with your fingers** (PBD, fingers as kinematic capsules) | Fabric folds around individual fingers | Landmarks; Metal PBD | Müller et al. 2007 PBD; Höll et al. 2018 capsule hands | 5 | 3–4 |
| 4 | **Clay**: elastoplastic MLS-MPM you pinch and pull | Sculpting in the air with material memory | Landmarks; pinch state; Metal | Hu et al. 2018 (elastoplastic MPM) | 3 | 8–12 |
| 5 | **Magnetic field lines**: each fingertip is a pole, and the lines re-route live | Shows the invisible; reads as "physics lab" | Landmarks; GPU line integration | Classic field-line visualisations | 5 | 2 |
| 6 | **Air theremin** with per-finger timbre: height sets pitch, spread sets brightness, curl sets vibrato | A real instrument from thin air | Landmarks; AVAudioEngine `AVAudioSourceNode`; 32–64 frame buffer; wired headphones | Theremin (1919); Mäki-Patola & Hämäläinen 2004 | 5 | 3 |
| 7 | **10-finger MPE controller**: each finger is a voice with pitch, pressure-by-depth and timbre into any DAW | Plays Logic or Ableton with no hardware | Landmarks; CoreMIDI virtual source | MPE controllers (Roli-style); Mäki-Patola VR instruments | 5 | 4 |
| 8 | **Predictive air drums**: fire the hit at the Kalman-predicted trajectory minimum | Beats the 10 ms rule with a camera | Kalman look-ahead; AVAudioEngine scheduled buffers | Wessel & Wright 10 ms; Jack et al. 2016 | 3 | 5 |
| 9 | **Conductor**: beat and tempo from baton-like hand arcs drive an orchestra MIDI file | Ingenious, and continuous control tolerates latency | Landmarks; beat tracking; AVAudioSequencer | VR conducting systems (Mäki-Patola et al. 2005 VR instruments) | 4 | 5 |
| 10 | **Air scratching**: palm velocity scrubs a record at sample-accurate rate | DJ gesture with no deck | Landmarks; varispeed `AVAudioSourceNode` | Turntablism controllers | 4 | 3 |
| 11 | **Window into the Mac**: head-coupled off-axis perspective from the MacBook camera, with your hands rendered in the same frustum and reaching "into" the screen | The screen becomes a box your hand enters | MacBook camera + Vision face landmarks; off-axis (Kooima) projection; landmarks | Johnny Lee Wii head tracking 2007 (100 Hz); True3D "Window Mode" 2025; wondershot\[47\]\[48\] | 4 | 5–7 |
| 12 | **Your hand casts a shadow into the scene** from a virtual top light | A strong depth cue; hides the 7–30% palm-size depth error | Landmarks; shadow map from a hand proxy | Shadow cues in VR and tabletop AR | 5 | 2 |
| 13 | **Lid-aware scene**: content stays upright in the world as you tilt the lid | The laptop itself becomes a window frame | Lid angle via IOKit HID (undocumented) | macbookduo "lid-aware login screen"; jh3y/lid-plane\[49\]\[50\] | 5 | 1–2 |
| 14 | **Lid as a giant dial**: closing the lid by 10° zooms or scrubs | An absurd but delightful physical control | Lid angle HID | lidder browser game\[4\] | 5 | 1 |
| 15 | **Knock to confirm**: the MacBook IMU detects a palm-rest or desk tap at about 800 Hz to commit a selection | Fixes your 1 cm false-pinch problem with a second modality | SPU accelerometer (root, undocumented) | Knock app; taigrr/spank | 4 | 2–3 |
| 16 | **Skinned hand mesh with correct occlusion**: fit a MANO-like rig to the 21 landmarks by IK and depth-test it against scene objects | Fingers pass in front of and behind virtual objects | Landmarks; Metal skinning; depth buffer | MANO; Höll et al. capsule proxies | 4 | 5–6 |
| 17 | **HaMeR "beauty pass"**: 30 FPS full mesh on the Mac Neural Engine, fused with 240 Hz landmarks for timing | A true 3D hand shape in the scene; also repairs the "straight index" glitch | `fasthamer` (Core ML, ANE); 0.5x frames streamed or cropped | HaMeR (CVPR 2024); fasthamer | 3 | 6–10 |
| 18 | **Your real skin in the scene**: project the 0.5x camera crop onto the hand mesh | Looks like your actual hand inside the 3D world | Camera frames over cable; texture projection | Live-hand and neural hand rendering work | 3 | 6 |
| 19 | **Gaussian-splat avatar of your hand**, captured once and driven live | Photoreal hand that can be relit | Offline training; MANO-driven splats; Metal splat renderer | GaussianHand (TVCG 2024); HandSCS; InstantHand | 2 | 15–25 |
| 20 | **Phone as a hover puck** (screen-up mode): hover over the phone to get a magnifier or radial menu on its screen | A second surface that "knows" your finger | Phone flipped; front camera or TrueDepth for hands; Core Haptics | Cross-device interaction literature | 3 | 5 |
| 21 | **Throw to phone**: fling a window off the Mac and it lands on the phone with a haptic thump | Objects cross devices physically | Throw direction (±20°); Multipeer or Network.framework; Core Haptics | Tracko (Jin, Holz, Hornbæk, UIST 2015) cross-device | 3 | 4 |
| 22 | **Haptic detents through the desk**: the phone ticks on scroll steps and the resting wrist or hand feels it | Air input with "texture" | Core Haptics transient events | None found that measures desk propagation | 2 | 2 |
| 23 | **Acoustic Mac↔phone localisation**: chirps from the Mac speakers, timestamped by the iPhone microphones | Auto-calibrates where the phone sits; replaces the UWB you don't have | AVAudioEngine both ends; clock sync | Tracko (BLE + inaudible signals) | 3 | 5 |
| 24 | **UWB Mac↔iPhone spatial anchoring** | — | Not possible: no UWB in Mac | Apple Nearby Interaction docs | 1 | — |
| 25 | **Ultrasonic Doppler pinch confirmation**: an 18–22 kHz tone from the iPhone speaker, with the mic reading finger-closing velocity | A camera-independent second opinion on pinch | AVAudioEngine; FFT; Accelerate | SoundWave (CHI 2012) | 2 | 6–8 |
| 26 | **Sonar fingertip when occluded**: FingerIO-style OFDM echo ranging under the hand | Tracks the index when the thumb hides it | Speaker and mics at high sample rate | FingerIO (8 mm, 169 fps); LLAP | 1–2 | 15+ |
| 27 | **LiDAR true depth for the palm** (fix the 7–30% palm-size error) at 30–60 Hz as a slow correction | Metric depth without guessing from palm size | ARKit `sceneDepth` or AVFoundation LiDAR; must coexist with the 240 fps session | ARKit 4 depth API | 2 | 5–8 |
| 28 | **Any held object becomes a tool**: a pen in the hand becomes a stylus, a mug becomes a knob (tracked from below) | "Turn anything into a controller" | 0.5x camera; Vision object or contour tracking; landmarks | Tangible and ad-hoc controller research | 3 | 6 |
| 29 | **Paper becomes a touchpad**: the Mac's Desk View sees a finger on a sheet of paper | A sheet of paper turns into a trackpad | `deskViewCamera` on a supported Mac camera; fingertip detection | DeskInk (Desk View pen tracking)\[17\] | 2–3 | 6 |
| 30 | **Say-a-gesture**: describe a gesture in words, an LLM writes a predicate over finger states, and it runs live | "Make a 'rock on' sign mute Slack" works in 30 s | LLM API; your landmark feature vocabulary; Swift rule engine | GestureGPT (ISS 2024) | 4 | 4–5 |
| 31 | **Air sketch to geometry**: draw a stroke in air, and a model returns primitives or a mesh | Draw a circle and a cylinder appears | Landmarks; LLM or vision model; SceneKit | Surface Drawing (CHI 2001); Shape-It-Up | 4 | 5 |
| 32 | **LLM watching the hand stream** (2 Hz summaries) as a coach or debugger | It explains your false pinches in English | Landmark summariser; LLM | GestureGPT description agent | 3 | 4 |
| 33 | **Tremor- and range-adaptive pointer**: 1€ filter + intent dwell + gain remap for a small reach | Usable for users mice exclude | Landmarks; 1€ filter | Casiez et al. 2012 | 5 | 3–4 |
| 34 | **Sterile kitchen or clinic mode**: wake gesture, huge targets, no-touch recipe or DICOM scroll | A clear real-world value story | Landmarks; voice (Speech framework) | Touchless OR-image browsing systems | 4 | 4 |

## Five favourites: how the first prototype would work

**1. Hand in Water (MLS-MPM + SDF hand).**

- **Collider:** each frame, build 2 × (21 spheres + 20 capsules) from the landmarks. Use the published DELUGE radius of 8 mm, scaled to your hand-size estimate.\[1\]
- **Upload:** send the capsules as a small uniform buffer to a Metal compute pipeline. The steps are clear grid, P2G with atomic adds, grid update (gravity, walls, collider velocity), and G2P.
- **Collision:** in grid update, evaluate the signed distance from each grid node to the nearest capsule. Inside it, project out and set the node velocity to the finger velocity. Your 240 Hz stream gives clean finger velocities, which makes splashes crisp.
- **Particle budget:** start at 65K particles, the published Vision Pro number, and scale toward 300K, the "decent GPU" number from WebGPU-Ocean.\[1\] Render with screen-space fluid rendering (depth splat, bilateral blur, normal reconstruction, refraction).
- **Sim rate:** run the sim at 120 Hz with 2–4 substeps and interpolate the hand between packets.
- **Effect and risk:** in a viewer's eyes this is the "how?" moment, because water flows between individual fingers with no glove or headset. The main risk is depth error. Palm-size depth wobbles 7–30%, so the hand "breathes" in and out of the water. Mitigate by constraining the interaction to a slab that is thin in depth, and by adding the shadow from favourite 3.

**2. Air instrument with predictive strikes.**

- **Audio path:** run an `AVAudioSourceNode` synth at 48 kHz with a 32–64 frame buffer through wired headphones on the Mac.
- **Continuous voices:** each fingertip feeds one MPE voice:
  - height above the phone sets pitch (quantise-optional);
  - fingertip-to-palm distance sets timbre;
  - depth velocity sets amplitude.
  This continuous layer works now, because it sits inside the 20–30 ms theremin JND.
- **Percussion:** use your Kalman look-ahead to predict the time of the downward velocity zero-crossing. Schedule the sample with `AVAudioTime` at that host time minus the measured output latency. If the strike aborts, cancel within one buffer.
- **Demo moment:** a drum fill that sounds on time, played on nothing.
- **Main risk:** Wi-Fi jitter breaks the ≤1 ms jitter guideline. Use the cable and timestamp every packet with the camera's capture time, not its arrival time.

**3. The window you reach into.**

- **Head tracking:** run Vision face landmarks on the MacBook camera, estimate eye position, and build an off-axis frustum (Kooima's generalised perspective) through the physical screen corners.
- **Shared space:** transform the hand skeleton, measured in the phone's frame, into the same screen-centred frame. Calibrate once by touching the four screen corners in air.
- **Rendering:** draw a box room behind the glass, cast your hand's shadow from a virtual top light onto the room floor, and let objects in the room react to the hand (favourite 1 or 3).
- **Why the shadow matters:** it carries the depth story and hides absolute-depth error.
- **Risk:** the MacBook camera's frame rate (Lee's Wiimote ran at 100 Hz, while webcams give 30–60 Hz) makes head parallax lag.\[47\] Predict head pose and keep parallax gentle.

**4. Say-a-gesture.**

- **Vocabulary:** write a feature extractor that emits GestureGPT-style discrete states every frame:
  - per-finger curl (extended / half / curled);
  - pairwise fingertip contact;
  - palm facing;
  - hand height band;
  - motion direction.
- **Generation:** the user types "two fingers like scissors, snip twice = cut". The LLM gets the schema and returns a small JSON state machine, which is never free-form code. Your engine compiles and runs it, and shows a live true/false light while the user tries it.
- **Effect:** custom commands in under a minute, plus an honest demo of AI in the loop.
- **Risk:** your known failure modes (the 1 cm false pinch, palm-up misses) poison predicates that depend on contact. The generator should prefer curl and motion states, and warn when a request depends on fingertip contact.

**5. The laptop body as a sensor: knock-to-commit plus lid dial.**

- **Knock-to-commit:** read the SPU accelerometer at about 800 Hz through IOKit HID (as root, as the open-source projects do). Detect a sharp transient from a tap on the palm rest or desk with a short-term/long-term average detector, as spank does.\[6\]\[7\] Use the knock as "commit" while the other hand hovers, which removes the ambiguity between a 1 cm gap and a pinch.
- **Lid dial:** read the lid angle (no root needed in gyro-mac) as a continuous zoom or scrub, and as a correction term for favourite 3's screen pose.\[3\]
- **Effect:** it feels like magic because nobody knows the laptop has these sensors.
- **Risk:** the interfaces are undocumented and need root. They could break with any macOS update and cannot ship through the Mac App Store. Keep them in a separate helper.

## Recommendations: ranked shortlist

| Rank | Build | Expected effect | Effort | Main risk |
|---|---|---|---|---|
| 1 | Hand in Water (MLS-MPM + capsule SDF) | Headline demo; proves 240 Hz matters | 6–8 days | Depth wobble makes contact feel mushy; constrain to a slab |
| 2 | Hand shadow + skinned hand with occlusion (#12 + #16) | Makes every other demo readable in depth | 5–7 days | IK fit glitches during index-finger occlusion; hold the last good pose for up to 800 ms |
| 3 | Air theremin / MPE with predictive drums | "Instrument from nothing"; strong video | 4–6 days | Network jitter; must use cable and capture timestamps |
| 4 | Knock-to-commit + lid dial | Fixes the false pinch practically; surprise factor | 2–3 days | Undocumented IOKit, root, no App Store |
| 5 | Say-a-gesture (LLM → state machine) | Shows AI in the loop with a real product use | 4–5 days | Predicates built on unreliable contact states |
| 6 | Window into the Mac (head-coupled) | Wow on camera, less so live for a second viewer | 5–7 days | Head-tracking lag; single-viewer illusion |
| 7 | Doppler ultrasonic pinch check | Possibly fixes the pinch ambiguity with no camera | 6–8 days | Speaker and mic response above 18 kHz unverified; could be dead on arrival |

## Caveats

- **Physical mounting conflicts with several brief items.**
  - With the rear cameras facing up, the iPhone's screen and TrueDepth camera face the desk. Any "phone screen as a surface" idea requires a mode switch (flip the phone), and that loses the 0.5x 240 fps tracking.
  - LiDAR looks upward, so "LiDAR sees objects on the desk" is not possible in this pose. Only held objects are visible.
- **LiDAR runs at 30 or 60 Hz, not 240 Hz.** Whether it can run alongside your 240 fps 0.5x capture session is unverified. Expect to have to choose one.
- **UWB between Mac and iPhone is not possible:** Macs have no UWB radio. This is inferred from Apple's device list for Nearby Interaction.
- **The MacBook lid-angle and IMU access is reverse-engineered.** It works on Apple-silicon MacBooks per several independent projects, with model gaps (no base M1 for the IMU). It is not a public API.\[6\]\[9\]
- **Some numbers are community measurements, not vendor specs:**
  - Mac audio output latency;
  - LiDAR's 0.3 m minimum range;
  - fasthamer's ~30 FPS;
  - WebGPU particle counts.
  The DELUGE and Desk-View-on-Mac details are recent and should be re-checked on your exact Mac model.
- **The 90 Hz Vision Pro figure comes from UploadVR and the DELUGE paper.** Apple's own WWDC24 wording is "display rate".\[1\]\[51\]\[52\]
- **Licensing:** MANO and many hand-avatar models are released for research. Check the licences before anything ships.
- **No source found** for haptic propagation through a desk to a hand, for barometer or magnetometer hand sensing without a magnet or marker, or for ultrasonic performance of MacBook or iPhone transducers. Treat these as experiments, not plans.

## Sources

1. [DELUGE: Decomposed Entropy-coded Live Unstructured Geometry Exchange for Real-time Particle Streaming](https://arxiv.org/pdf/2609.19750)
2. [GitHub - andrewcharlesmoss/lid-angle: A small macOS app that shows your MacBook lid angle. · GitHub](https://github.com/andrewcharlesmoss/lid-angle)
3. [GitHub - nathanielnoyd/gyro-mac: Read the accelerometer, gyroscope and lid angle sensor hidden inside Apple Silicon MacBooks · GitHub](https://github.com/nathanielnoyd/gyro-mac)
4. [GitHub - mhjort/lidder: Read your MacBook's lid angle sensor from the terminal, or stream it to browser games over a local HTTP server · GitHub](https://github.com/mhjort/lidder)
5. [GitHub - wangfu91/lid-angle-rs: A Rust command-line tool to read and display your MacBook's hidden lid angle sensor in real-time. · GitHub](https://github.com/wangfu91/lid-angle-rs)
6. [GitHub - olvvier/apple-silicon-accelerometer: reading the undocumented mems accelerometer + gyroscope on apple silicon macbooks via iokit hid · GitHub](https://github.com/olvvier/apple-silicon-accelerometer)
7. [GitHub - taigrr/spank: Slap your MacBook, it yells back. Uses Apple Silicon accelerometer via IOKit HID. · GitHub](https://github.com/taigrr/spank)
8. [GitHub - taigrr/apple-silicon-accelerometer: Go library for Apple Silicon accelerometer, gyroscope, ALS, and lid angle via IOKit HID (Bosch BMI286). Zero CGO. · GitHub](https://github.com/taigrr/apple-silicon-accelerometer)
9. [GitHub - AbdullahFID/MacSlapApp: Slap your MacBook and it screams back. Free, open-source menu bar app for Apple Silicon MacBooks, updated for macOS 27: accelerometer impact detection, voice packs incl. a built-in Robot Voice, combo announcer, Taptic trackpad haptics, screen shake, brightness flash and a USB moaner. Built with Swift and IOKit. · GitHub](https://github.com/AbdullahFID/MacSlapApp)
10. [\<!-- { "availability" : \[ "Mac Catalyst: 14.0.0 -", "iOS: 14.0.0 -",](https://developer.apple.com/documentation/nearbyinteraction.md)
11. [Apple announces the framework 'Nearby Interaction' that uses the 'U1 chip' of iPhone 11 that can grasp the coordinates with a few centimeters error - GIGAZINE](https://gigazine.net/gsc_news/en/20200624-iphone-u1-nearby-interaction/)
12. [LiDAR (AVFoundation) gives low fra…](https://developer.apple.com/forums/thread/712943)
13. [Explore ARKit 4 - WWDC20 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2020/10611/?time=427)
14. [LiDAR RGB-D: tracking degrades close to objects - sensor range, depth path, this host's depth weighting, or the images (compare mono)? · Issue #63 · alejandrofontan/AllFeature-VSLAM · GitHub](https://github.com/alejandrofontan/AllFeature-VSLAM/issues/63)
15. [Explore ARKit 4](https://wwdcnotes.com/documentation/wwdc20-10611-explore-arkit-4/)
16. [Bring Continuity Camera to your macOS app - WWDC22 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2022/10018/)
17. [GitHub - raghavadeiva/DeskInk · GitHub](https://github.com/raghavadeiva/DeskInk)
18. [GitHub - Belweave/deskView: deskView() — a native SwiftUI and Liquid Glass camera studio for Apple Silicon. Record iPhone Continuity Camera and Desk View together. · GitHub](https://github.com/Belweave/deskView)
19. [WWDC-Summaries/WWDC2019/13-system-frameworks-and-design/520-introducing-core-haptics.md at main · JoshHrach/WWDC-Summaries · GitHub](https://github.com/JoshHrach/WWDC-Summaries/blob/main/WWDC2019/13-system-frameworks-and-design/520-introducing-core-haptics.md)
20. [Introducing Core Haptics](https://wwdcnotes.com/documentation/wwdc19-520-introducing-core-haptics/)
21. [View in English](https://developer.apple.com/videos/play/wwdc2019/223)
22. [View in English](https://developer.apple.com/videos/play/wwdc2019/810)
23. [(PDF) Technology and Community in Toolkits for Musical Interface Design](https://www.researchgate.net/publication/317044482_Technology_and_Community_in_Toolkits_for_Musical_Interface_Design)
24. [Effect of latency on performer interaction and subjective quality assessment of](https://andrewmcpherson.org/instrumentslab-data/data/andrew/jack_am2016.pdf)
25. [Action-Sound Latency: Are Our Tools Fast Enough? Andrew P. McPherson Centre for](https://nime.org/proceedings/2016/nime2016_paper0005.pdf)
26. [Audio Buffer Management for Low Latency, in depth: periods, callback deadlines, lock-free rings and xrun-driven tuning — Belgavi.AI Lab](https://aicassindra.com/blogs/audio/audio_buffer_management_for_low_latency.html)
27. [Max / CoreAudio round trip latency - MaxMSP Forum](https://cycling74.com/forums/max-coreaudio-round-trip-latency)
28. [Crazy high latency only on apple silicon … - Apple Community](https://discussions.apple.com/thread/255596993)
29. [A Moving Least Squares Material Point Method with Displacement Discontinuity and Two-Way Rigid Body Coupling](https://yuanming.taichi.graphics/publication/2018-mlsmpm/mls-mpm-cpic.pdf)
30. [\[SIGGRAPH18\] A Moving Least Squares Material Point Method with Displacement Discontinuity and Two-Way Rigid Body Coupling](https://yzhu.io/publication/mpmmls2018siggraph/)
31. [GitHub - matsuoka-601/WebGPU-Ocean: A real-time 3D fluid simulation implemented in WebGPU · GitHub](https://github.com/matsuoka-601/webgpu-ocean)
32. [GitHub - matsuoka-601/Splash: Another interactive 3D fluid simulation in WebGPU · GitHub](https://github.com/matsuoka-601/Splash)
33. <https://www.cs.toronto.edu/~jacobson/seminar/mueller-et-al-2007.pdf>
34. [ICG - Physics-Based Hand Object Interaction](https://www.tugraz.at/institute/icg/research/team-lepetit/research-projects/physics-based-hand-object-interaction/)
35. [(PDF) Efficient Physics-Based Implementation for Realistic Hand-Object Interaction in Virtual Reality](https://www.researchgate.net/publication/324417558_Efficient_Physics-Based_Implementation_for_Realistic_Hand-Object_Interaction_in_Virtual_Reality)
36. <https://www.tugraz.at/fileadmin/user_upload/Institute/ICG/Images/team_lepetit/publications/hoell_vr18.pdf>
37. [Gesture Sensing Alternatives Use Radio Interference, Doppler Effect](https://www.pcworld.com/article/464396/gesture_sensing_alternatives_use_radio_interference_doppler_effect.html)
38. [Computer student on gesture control: Start experimenting](https://techxplore.com/news/2015-03-student-gesture.html)
39. [Ubiquitous Acoustic Sensing on Commodity IoT Devices: A Survey](https://arxiv.org/pdf/1901.03450)
40. [Smartwatches can now track your finger in mid-air using sonar](https://www.sciencedaily.com/releases/2016/03/160315132132.htm)
41. [Fast-HaMeR: Boosting Hand Mesh Reconstruction using Knowledge Distillation](https://arxiv.org/pdf/2603.16444)
42. [Reconstructing Hands in 3D with Transformers Georgios Pavlakos1, Dandan Shan2,](https://arxiv.org/pdf/2312.05251)
43. [fasthamer · PyPI](https://pypi.org/project/fasthamer/0.8.1/)
44. [GitHub - studyzx/GestureGPT\_ISS · GitHub](https://github.com/studyzx/GestureGPT_ISS)
45. [1e Filter: A Simple Speed-based Low-pass Filter for Noisy Input in Interactive Systems](https://direction.bordeaux.inria.fr/~roussel/publications/2012-CHI-one-euro-filter.pdf)
46. [1e Filter: A Simple Speed-based Low-pass Filter](https://inria.hal.science/hal-00670496/PDF/CHI2012-casiez.pdf)
47. [GitHub - flubstep/wondershot: Johnny Lee's Wii head-tracking desktop VR demo, redone with an in-browser iris tracking model · GitHub](https://github.com/flubstep/wondershot)
48. [Your Screen, Now a Window: Former Meta Engineer Revives Head-Coupled 3D](https://digitalproduction.com/2025/10/02/your-screen-now-a-window-former-meta-engineer-revives-head-coupled-3d/)
49. [GitHub - jh3y/lid-plane: Your MacBook has the folding animation at home. A lid-angle-driven progressive blur for macOS. · GitHub](https://github.com/jh3y/lid-plane)
50. [GitHub - wassgha/macbookduo · GitHub](https://github.com/wassgha/macbookduo)
51. [visionOS 2 Also Improves Apple Vision Pro's Hand Tracking](https://www.uploadvr.com/visionos-2-improves-apple-vision-pro-hand-tracking/)
52. [Create enhanced spatial computing experiences with ARKit - WWDC24 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2024/10100/)
