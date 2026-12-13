# Air Control design playbook: what makes hand input feel magical, and what transfers to a laptop tracked from below

The things that make Vision Pro and Quest hand input feel precise are mostly not about tracking accuracy. They are about forgiveness: targets that hold on (hysteresis), a click that lands where you aimed rather than where your fingers moved while pinching, a sound at the moment of contact, and a system that reads only deliberate input. Almost all of this carries over to Air Control. The exception is gaze targeting, which has no good substitute on this hardware. Your first build priority should be the click itself, not the filter: anchor the pointer to the knuckle and rewind to pinch onset, use an intent-aware pinch state machine, and play a click sound from the iPhone under the hand.

## TL;DR

- **The magic is mostly forgiveness, and most of it transfers.** Meta publishes exact numbers: pinch starts at 1.6 cm and releases at 2 cm above the closest distance seen, or always above 3 cm; a target becomes a candidate inside a 10° cone after 100 ms and is dropped only outside a 20° cone; hover enters at 5 cm and exits at 8 cm.\[1\] Apple's pinch-centroid patent places the input point at an offset from the index knuckle and uses a dead zone that separates tap from drag. All of this can be copied into your Swift engine.
- **Gaze is the one headset-only pillar.** Apple targets need 60 pt because they are aimed by eye. Webcam gaze on a laptop has a typical error of about 1.4–4°. That is good enough for a coarse "jump the cursor to the window you are looking at" (Apple's Markup does this with real eye tracking) but not for pinch-to-click on a button. Treat FaceTime-camera gaze as an optional accelerator, not the targeting channel.
- **Build first:** (1) a knuckle-anchored pointer with pinch-onset rewind and a tap/drag dead zone, (2) a pinch intent machine with asymmetric hysteresis, closure-velocity onset and an occlusion hold, (3) sound at contact played locally from the iPhone plus a pinch-progress cursor. Your measured sway (0.5–2 px at 1–4 Hz) is not your main precision problem. Wolf et al. (CHI 2020) found that motion caused by the selection act itself accounted for 30.45% of errors in ballistic selections and 81.98% in stationary ones.

## Key Findings

### 1. The precision people feel comes from hysteresis and intent, not raw accuracy

- **Meta's shipped pinch is deliberately loose and sticky.** Meta's Grab specs document pinch detection with hysteresis:
  - Start distance is 0.016 m.
  - Stop maximum is 0.03 m ("Pinch always releases above 3 cm").
  - Stop offset is 0.02 m ("Pinch releases at 2 cm above the minimum detected distance").
  - Once a pinch has started, "sliding the finger tip along the thumb does not cause a release."\[1\]
  - This means Quest itself treats fingers 1.6 cm apart as pinching. Your 1 cm false positive is not a tracking failure that Meta has solved; it sits inside Meta's own start band.
  - **Inference:** the real problem to solve is *intent* (a hand idling with fingers close together), not landmark precision.
- **Targets are sticky too.** Meta's far-targeting cone works like this:
  - Aperture is 10°, and a target must stay inside it for 100 ms to become a candidate.
  - Untargeting needs a 20° cone.
  - The ray bends toward the nearest valid target on a quadratic Bézier curve.
  - Hover for direct pinch enters at 5 cm and exits at 8 cm. Hybrid hover enters at 1 cm and exits at 8 cm.
  - Palm grab starts at 0.9 curl strength and releases at 0.85.\[1\]
- **Apple's patent shows the same idea for indirect pinch.** Apple's application "Indirect motion mapping pipeline and pinch centroid" (US 2024/0402826):
  - Computes the input location from "a predefined offset" applied to the **index knuckle location**, not the fingertips.\[2\]
  - Applies a deadband "configured to mitigate jitter … or unintended user motion when attempting to perform the pinch."\[2\]
  - Treats a pinch that stays inside a dead zone as a tap and one that leaves it as a drag, with a dead zone that adapts to motion and shrinks when motion stops.\[2\]
  - Applies "sensitivity scaling" and an adaptive gain.\[2\]
  - This is a patent filing, so it shows Apple's intent, not confirmed shipped behaviour. It does, however, line up with how Vision Pro feels.

### 2. The Heisenberg effect is the biggest precision lever you have

- **What it is.** Bowman et al. (2001) named it: the act of confirming a selection disturbs the pointing pose.\[3\]\[4\]
- **How much it costs.** Wolf, Gugenheimer, Combosch & Rukzio (CHI 2020) attributed 30.45% of errors in ballistic selections and 81.98% in stationary selections to it, and reduced them by 25.4% with a correction function. A 2026 study by Zhou et al. at HKUST(GZ) (arXiv 2602.01061) of ballistic VR selection found it accounted for 80.57% of errors in one condition, 71.86% for direct hand selection and 46.86% for score-based hand selection.\[5\]
- **Why it hits you harder.** A thumb–index pinch moves the index fingertip, and your pointer presumably tracks the hand that pinches.\[6\]
- **Corroboration.** An open-source MediaPipe project (Stillpoint) takes the same approach: freeze the cursor at pinch onset and place the click where the cursor was before the fingers started to move.\[3\] It is a hobby repository, not peer-reviewed.

### 3. Feedback: sound at contact is the primary confirmation when there is no haptic

- **Meta's guidance.** Meta's "Hands UI best practices" says: "Hands have no haptics… every successful poke, pinch, or grab needs strong audiovisual feedback… Audio cues: pair every successful selection with a short, distinct sound. The sound is the primary confirmation that the action registered."\[7\] Meta's design principles call for SFX clicks, plus visible states for hover, grab, hold and fail, plus micro-animations such as glow, squash and pulse.\[8\]
- **Apple's keyboard (WWDC23 "Design for spatial input").**
  - Keys sit raised above the platter.\[9\]\[10\]
  - The hover highlight "gets brighter as you approach the button surface."\[9\]
  - At contact, the state change is quick and "accompanied by matching spatial sound effect."\[9\]
- **Apple's sound design (WWDC23 "Explore immersive sound design").**
  - Each key sound comes from that key's location.\[11\]
  - Frequent sounds should have pitch and amplitude "slightly randomize[d]".\[12\]
  - "A good UI sound has to be subtle and give just enough feedback to be helpful."\[13\]
- **Ultraleap's guidance.**
  - Separate audio effects for key-down and key-up.\[14\]
  - A distinct hover state.\[14\]
  - Buttons that scale down the further you press.\[15\]
- **Exact frequencies and durations are not published.** Neither Apple nor Meta gives frequencies, durations or latency budgets for these sounds. I could not find primary-source values, so any numbers you choose are your own design decisions.
- **Evidence on which cue matters most is thin.** In Cabreira & Hwang (SUI 2018), with older adults, mid-air selection took 6.2 s with visual plus audio feedback, against 7.4 s visual-only (p=0.02) and 7.2 s audio-only (p=0.03). Error counts did not differ significantly.\[16\]\[17\]
  - **Inference:** redundancy across channels helps more than picking the "right" single channel.

### 4. Gaze has no workable substitute for click targeting on this hardware

- **Apple's minimum target exists because of eye tracking.** WWDC23 says: "The minimum area that your element needs for eye target is 60 points."\[9\] That is about 3° of visual angle.\[18\]\[19\] The HIG adds that button centres should be at least 60 pt apart and that buttons of 60 pt or larger need 4 pt of padding.\[20\]
- **Webcam gaze is worse.**
  - The 2024 systematic review "Webcam Eye Tracking for Desktop and Mobile Devices" reports 1.4–1.9° for the eye-tracking software it covers (Heck et al. 2023; Falch and Lohan 2024).
  - Appearance-based methods are around 2–4°.\[21\]\[22\]
  - Noldus FaceReader, benchmarked against a Tobii Nano Pro, reports a 15-inch laptop error of 2.3 ± 2.0 cm (1.8 ± 1.5°), with 85–90% accuracy within a 4 cm tolerance and below 50% for 1–2 cm targets.
  - At a 50–60 cm viewing distance, 2° is about 2 cm on screen.
- **Conclusion:** FaceTime-camera gaze cannot pick a 44 pt macOS button reliably. It *can* support Apple's own coarse use. In Markup, Apple says that if you "look to the other side of the canvas and tap, the cursor jumps there", and the zoom origin is taken from where you are looking.\[9\]
- **Inference:** a coarse cross-display or cross-window warp, of the kind MAGIC pointing proposed, is the only gaze role worth testing.

### 5. Fatigue: your geometry is already the "comfortable" mode

- **Apple.** The comfort argument rests on hands "resting beside you" or on the lap while performing "minimal gestures".\[9\] Apple warns that "holding hands in the air will cause fatigue after a while."\[9\]
- **Meta.** "Keep hands relaxed at chest level." Meta also says not to use hands for distant objects; ray-based input works better there.\[23\]
- **Hincapié-Ramos et al. (CHI 2014).** Their Consumed Endurance metric showed that users consumed the least endurance with the arm bent and working on a plane midway between the shoulder and the waist; CE predicted 72% of the variance in Borg CR10 fatigue ratings. Go-Go-style reach amplification is known to drive users into gorilla-arm postures.
- **What this means for you.** A palm 20–45 cm above a desk with the elbow supported is the low-fatigue case. Design for elbow-on-desk, wrist-and-finger motion, and never ask for full-arm reach.

### 6. Trust behaviours: fade on low confidence, gate intent, release safely

- **Meta's confidence handling.**
  - It recommends using hand data "only… when the hands are visible and the confidence level is high."\[24\]
  - When confidence drops below a threshold, "the system will not display the hand." On occlusion, "an app should respond to this by fading the hands away."\[25\]\[26\]
  - Meta's ML pinch "always releases on tracking loss"; the ISDK pinch is the alternative.\[1\]
- **Ultraleap** fades hands as they approach the edges of the interaction zone.\[27\]
- **Apple's "adaptive engagement zone" patent** treats a gesture as intentional only once the hand crosses a height boundary. The patent explicitly covers Macs and iPhones as well as headsets.\[28\]
- **Meta restricts poke to the index finger**, because other fingers "cause accidental activations."\[7\]

## Details by topic

### Targeting

- **Indirect pinch with gaze (Vision Pro).** Eyes pick the target and the pinch commits. This is headset-only; see Finding 4.
- **Direct touch (poke).** Meta's numbers:
  - Minimum target about 22 mm (48 dp at panel scale) with 12 mm spacing.\[7\]
  - 7 mm button travel.
  - Angular collider about 2.5–3°.
  - UI placed 42–46 cm away to invite touch.\[7\]
  - Ultraleap TouchFree uses 20–30 mm buttons with 5 mm spacing; its keyboards use 4 × 4 cm keys with 0.5 cm gaps.\[14\]\[15\]
  - For you, the "surface" is a virtual plane above the phone, and depth comes from palm size with a 7–30% error. Poke depth is therefore the weakest signal you have.
  - **Inference:** do not use depth crossing as the click. Use pinch for clicks and depth only for coarse hover/engage bands.
- **Ray casting.** Meta treats rays as the fallback when eye tracking is unavailable\[7\] and makes them magnetic (the cone rules above).\[1\]\[7\]
  - **Inference:** for a laptop, ray casting reduces to a relative pointer. The magnetic-cone logic maps onto snapping to macOS accessibility elements.
- **Gain curves.**
  - **PRISM (Frees & Kessler 2005):** the controlled object barely follows the hand below MinV = 0.05 m/s (treated as tremor or noise). Between MinV and a scaling constant SC, motion is scaled down. Above SC, mapping is 1:1. Above MaxV = 0.25 m/s, accumulated offset is recovered.\[29\] Dewez et al. (2022) used 0.01 / 0.1 / 0.2 m/s for their task.\[30\]
  - **Go-Go:** linear within D = 2/3 of arm length, then nonlinear growth with k between 0 and 1 (the paper's figure uses 1/6).\[31\]\[32\]
  - Apple's patent describes "sensitivity scaling … based on one or more characteristics of the input motion."\[2\]
  - **Inference:** a PRISM-like velocity gain plus a deadband suits your 1–4 Hz sway better than a heavier low-pass. Sway at 1–4 Hz sits right in the band a 1€ filter with a 1 Hz minimum cutoff would only partly remove, and removing more costs lag.
- **1€ filter (Casiez et al., CHI 2012).** An adaptive low-pass: tune the minimum cutoff for slow-speed jitter and β for fast-speed lag. The common default is mincutoff 1 Hz.\[33\]\[34\] Your Kalman predictor can stay, but the adaptive principle of a low cutoff when slow and a high cutoff when fast should apply to *gain* as well as smoothing.

### Pinch and release

- **Thresholds and hysteresis:** Meta uses 1.6 cm to start, release at the closest distance plus 2 cm, and a 3 cm hard release.\[1\]
  - **Your constraint:** a quick pinch (0.15–0.20 hand sizes) overlaps a 1 cm gap (0.17–0.21), so a single distance threshold cannot separate them.
  - **Inference:** use *dynamics*. A real pinch has a fast closing velocity followed by a plateau at the minimum distance; an idle near-pinch drifts slowly. Also require release relative to the minimum distance seen (Meta's stop-offset idea), so a pinch that never truly closed releases readily.
- **Heisenberg:** knuckle anchor plus pinch-onset rewind, from Apple's patent and the HCI literature above.
- **Tap vs drag:** Apple's patent uses a dead zone; leaving it converts the pinch to a drag, and the zone shrinks when motion stops.\[2\]
- **Drag inertia and throw:**
  - iOS UIScrollView deceleration rates are 0.998 per ms (normal) and 0.99 per ms (fast).\[35\]
  - Apple's WWDC18 "Designing Fluid Interfaces" projection is: rest position = current position + (v/1000)·d/(1−d).\[36\]
  - **Inference:** estimate release velocity from a window that *ends before* release onset, so that finger-opening motion does not bend the throw. Your current 20° throw error is consistent with release-induced motion.

### Feedback without touch

- **Hover.** Use a subtle highlight on every interactive element (Apple).\[9\] Brightness should increase with proximity (the Apple keyboard).\[9\] Meta's ghost-target hover uses #BCBCBC at 25% opacity with a white outline.\[1\]
- **Press.** Apple uses a quick state change plus spatial sound at contact.\[9\] The SwiftUI example scales the pressed control to 0.95.\[37\] Ultraleap scales the button with press progress and uses separate down and up sounds.\[14\]\[15\]
- **Pinch progress.** In the Quest system gesture, "the pinching fingers turn light blue as they start to pinch."\[24\]
- **Sound variety.** Randomize pitch and amplitude slightly (Apple).\[12\] No ranges are published.
- **Channels available to you (inference).**
  - The iPhone lies directly under the hand and already detects the pinch, so a click played from the phone's speaker or Taptic Engine is co-located with the hand and avoids the Wi-Fi hop. This is the closest available analogue of Apple's "sound from the key's location."
  - Mac speakers suit screen-anchored events.
  - Do not trust AirPods for contact clicks until you have measured their Bluetooth output latency. I found no primary latency figure.
  - Taptic vibration through a desk will not be felt in an airborne hand. At most it is a faint audible tick, which is untested.

### Menus and commands

- **Palm-facing pinch (Quest system gesture).** Palm toward the face plus an index pinch opens the universal menu, with a hold to fill the button.\[24\]\[38\] For you, palm-up means the back of the hand faces the camera, which is your measured pinch-miss pose.
  - **Inference:** use the palm *flip* itself (detected from landmark orientation) as the mode trigger, and do not ask for a pinch while the hand is flipped.
- **Microgestures (Meta).**
  - Thumb taps and swipes on the side of the index finger.\[39\]\[40\]
  - Index pinch stays as selection ("Do NOT use Thumb-tap for selection").\[39\]
  - Swipes are discrete, D-pad-like commands.\[41\]
  - STMG (CHI 2024) reached 95.1% F1 over 7 classes.\[42\] Its guidance: swipes of at least 2 cm and a thumb lift of at least 5 mm. Swipes that are too slow or too jerky are missed.\[43\]
  - From below, the thumb–index-side contact is partly self-occluded. This needs testing before you rely on it.
- **Menu shapes.**
  - Marking menus were fast at 8 items but slowed significantly at 24 (Wentzel et al.).\[44\]
  - Radial and linear menus showed no significant time or error difference in VR (Graphics Interface 2020).\[45\]
  - Hand-attached menus were faster than arm-attached ones but more error-prone.\[45\]
  - **Inference:** use an 8-direction radial picker opened by pinch-and-hold and committed on release. A detent click plays as each sector is crossed.
- **Double pinch.** I found no measured speed or error data for double pinch in bare-hand tracking.

### Fatigue

- Support elbow-on-desk interaction.
- Cap the required hand travel. **Inference:** the full screen should be reachable within roughly ±10 cm of wrist-and-forearm motion.
- Add clutching: opening the hand or lifting out of the engagement band freezes the pointer so the hand can re-centre, like lifting a mouse.
- Avoid Go-Go-style amplification that pulls the arm toward full extension. Use PRISM-style acceleration instead.

### System-level trust

- **Low confidence.** Fade the cursor's hand glyph and freeze the pointer. Do not act on pinch data (Meta).\[24\]
- **Tracking loss during a drag.**
  - Meta's ML pinch releases on tracking loss.\[1\]
  - **Inference:** your occlusion artifacts last 25–800 ms, so hold the pinch through short low-confidence gaps of up to about 150–250 ms, with the pointer frozen. Then cancel (not commit) the drag if confidence does not return.
- **Typing and resting.**
  - Apple's engagement-zone patent gates gestures on hand height.\[28\]
  - Meta restricts poke to the index finger.\[7\]
  - **Inference:** use macOS keyboard and trackpad events to suppress Air Control for a few hundred milliseconds after each keystroke. Require an explicit "ready" posture to engage.

## Checklist: 42 testable rules

Tags: **As is** = applies to us as is; **Adapt** = needs adapting; **Headset** = headset only. "Limit" names which of your measured limits the rule interacts with.

| # | Rule | Number / source | Tag | Limit cross-ref |
|---|---|---|---|---|
| 1 | Use asymmetric pinch hysteresis: separate start and release thresholds | Start 1.6 cm, release at min + 2 cm, always above 3 cm (Meta Grab specs) | Adapt (convert to hand-size units) | 1 cm ambiguity: thresholds alone cannot fix it; add rule 2 |
| 2 | Start a pinch on closing velocity plus a plateau at minimum, not on distance alone | Inference; supported by Meta's "stop offset relative to minimum" | Adapt | 1 cm ambiguity |
| 3 | Release relative to the minimum distance seen during the pinch | Meta stop offset 0.02 m | As is | Prevents accidental release from landmark noise |
| 4 | Sliding the fingertip along the thumb must not release | Meta ISDK pinch | As is | Occlusion when the thumb covers the index |
| 5 | Anchor the pointer to the index knuckle or palm, not the fingertip | Apple pinch-centroid patent (offset from index knuckle) | As is | Occlusion (fingertip drawn straight) |
| 6 | Rewind the click position to pre-onset cursor position | Heisenberg effect: 30.45% of ballistic and 81.98% of stationary selection errors (Wolf et al. 2020); 46.9–80.6% (Zhou et al. 2026) | As is | Pinch-induced slip |
| 7 | Tap vs drag decided by a dead zone around the pinch centroid; shrink it when motion stops | Apple patent claims 5–8 (no size published) | As is | Sway 0.5–2 px: set the dead zone above sway amplitude |
| 8 | Hold pinch state through short low-confidence gaps; freeze the pointer during the gap | Inference; Meta: ML pinch always releases on loss | Adapt | Occlusion 25–800 ms |
| 9 | Cancel, don't commit, a drag whose tracking does not recover | Inference | As is | Occlusion |
| 10 | Act on hand data only at high confidence | Meta Interactions Setup | As is | All limits |
| 11 | Fade the hand/cursor glyph as confidence drops or the hand nears the edge of the field of view | Meta Limitations; Ultraleap design principles | As is | Palm-up misses, field-of-view edge |
| 12 | Make targeting sticky: enter a narrow cone, exit a wide one, with a dwell | 10° in, 20° out, 100 ms (Meta) | Adapt (map to screen-space radius around AX elements) | Sway |
| 13 | Bend or snap the pointer toward the nearest valid target | Meta quadratic Bézier ray | Adapt | Sway, depth error |
| 14 | Hover enter and exit distances differ | 5 cm / 8 cm pinch; 1 cm / 8 cm hybrid (Meta) | Adapt (depth only for coarse bands) | Depth error 7–30% |
| 15 | Show hover on every interactive element; keep it subtle | WWDC23 10073 | As is | — |
| 16 | Increase highlight brightness as the hand approaches | Apple keyboard (WWDC23 10073) | Adapt (use pinch aperture, not depth) | Depth error |
| 17 | Minimum effective target 60 pt with centres ≥ 60 pt apart | Apple HIG Buttons | Headset (eye-driven); keep only as a hint for custom Air Control UI | — |
| 18 | Physical hand target ≥ ~22 mm with 12 mm spacing | Meta Hands UI best practices | Adapt (as hand-space size after gain) | Sway |
| 19 | Velocity-dependent gain: scale down slow motion, 1:1 above a threshold, recover offset when fast | PRISM MinV 0.05, MaxV 0.25 m/s | As is | Sway 1–4 Hz |
| 20 | Speed-adaptive smoothing (low cutoff slow, high cutoff fast) | 1€ filter, mincutoff ≈ 1 Hz default | As is | Sway (partial help only) |
| 21 | Don't use nonlinear reach amplification (Go-Go) for a desk setup | D = 2/3 arm length; arm-extension fatigue | Headset | Fatigue |
| 22 | Don't use depth crossing as the click | Inference from Meta poke rules + your depth error | Adapt | Depth error 7–30% |
| 23 | Gaze picks targets; pinch commits | WWDC23 10073 | Headset | — |
| 24 | Optional: coarse gaze warp only (window or display jump) | Webcam ~1.4–4° error; Apple Markup jump | Adapt (experimental) | — |
| 25 | Play a short distinct sound on every successful selection | Meta Hands UI best practices | As is | Compensates for 1 cm ambiguity by making real clicks legible |
| 26 | Sound fires at contact (press), not at release | WWDC23 10073 keyboard | As is | — |
| 27 | Separate press and release sounds | Ultraleap keyboards | As is | Release hysteresis becomes audible |
| 28 | Slightly randomize pitch and amplitude of repeated sounds | WWDC23 10271 (no ranges published) | As is | — |
| 29 | Co-locate the sound with the interaction | WWDC23 10271 spatial key sounds | Adapt (iPhone speaker under hand) | Latency: phone-local avoids Wi-Fi |
| 30 | Show visible states for hover, grab, hold and fail, with micro-animations (glow, squash, pulse) | Meta Design Principles 15–16 | As is | — |
| 31 | Pressed control scales down slightly | SwiftUI example 0.95 (WWDC23 10109) | As is | — |
| 32 | Show pinch progress before contact | Quest: fingers turn light blue as pinch starts | As is | Makes the 1 cm zone visible |
| 33 | UI feedback continues the hand's motion | WWDC23 10073 | As is | — |
| 34 | Momentum: project rest position with exponential decay | 0.998/ms normal, 0.99/ms fast (UIScrollView) | As is | — |
| 35 | Estimate throw velocity from a window that ends before release onset | Inference from the Heisenberg literature | As is | 20° throw error |
| 36 | Index pinch is select; thumb tap is never select | Meta Microgestures | Adapt | Occlusion from below |
| 37 | Thumb swipes are discrete: ≥ 2 cm travel, ≥ 5 mm lift | STMG (95.1% F1) | Adapt (test visibility from below) | Occlusion |
| 38 | Radial menus: ≤ 8 items per level | Marking menus slow at 24 items (Wentzel) | As is | — |
| 39 | Palm-facing gesture opens system menu | Quest palm pinch | Adapt: use the palm flip itself as trigger, no pinch while flipped | Palm-up pinch misses |
| 40 | Design for hands resting with elbow support and minimal gestures | WWDC23 10073; CE (CHI 2014) | As is | Fatigue |
| 41 | Engage only inside a height band; ignore hands outside it | Apple engagement-zone patent | Adapt (wide bands) | Depth error 7–30% |
| 42 | Index finger only for any direct/poke action; suppress after keyboard activity | Meta Hands UI; inference for keystroke suppression | Adapt | Accidental input while typing |

## Recommendations: ranked shortlist

| Rank | Build | Expected effect | Effort | Main risk |
|---|---|---|---|---|
| 1 | **Click integrity.** Pointer from index knuckle/palm centroid; on detected pinch onset, freeze and rewind to pre-onset position; tap/drag dead zone that shrinks at rest | Largest precision gain available. Wolf et al. (CHI 2020) attribute 30.45% of ballistic and 81.98% of stationary selection errors to the selection act, and this removes the "click lands beside target" feel | Low (days, all on the Mac side) | Knuckle point feels less "fingertip-precise"; needs a gain retune |
| 2 | **Pinch intent machine.** Closing-velocity onset + plateau; release at min + offset; hard release ceiling; 150–250 ms occlusion hold with frozen pointer; confidence gating | Cuts the 1 cm false pinches and the occlusion-induced drops and accidental releases | Medium (1–2 weeks, needs labelled recordings) | Residual false positives from slow, deliberate pinches that look like drifts |
| 3 | **Feedback layer.** Click sound played *on the iPhone* at detected contact; separate release sound; pinch-progress ring on the cursor; hover highlight on the target | Biggest trust gain per hour; makes the remaining ambiguity legible | Low | Phone speaker latency and loudness are unmeasured; test against Mac speakers |
| 4 | **Velocity-dependent gain + target magnetism.** PRISM-style gain with offset recovery; snap to macOS accessibility elements with 10°/20°-style enter/exit hysteresis and 100 ms dwell | Precision on small macOS targets without adding lag | Medium–high (AX hit-testing) | Snapping to the wrong element feels worse than no snapping |
| 5 | **Engagement and trust.** Height band with wide hysteresis + ready pose; suppress for a few hundred ms after keystrokes; fade/freeze on low confidence | Eliminates accidental input while typing or resting | Low–medium | Depth error makes the band noisy; depend on pose, not depth alone |
| 6 | **Momentum.** Release-velocity window that ends before opening; 0.998 projection for scroll and throw | Throws feel physical; fixes part of the 20° error | Low | Over-long flings in documents |
| 7 | **Radial picker with detents** on pinch-hold, ≤ 8 sectors, detent tick per sector | Fast command access without menus | Medium | Hold detection under occlusion |
| 8 | **Experimental:** FaceTime-camera gaze warp; thumb-swipe microgestures | Uncertain | High | 2–4° gaze error; thumb occlusion from below |

## Caveats

- **Patents are not products.** The Apple pinch-centroid and engagement-zone documents are applications and grants. They show design intent, not confirmed visionOS behaviour, and they publish no dead-zone sizes.
- **No primary sources give sound frequencies, durations or latency budgets** for Vision Pro or Quest UI sounds. Any such numbers you adopt are your own and should be validated with users.
- **PRISM's SC constant** could not be extracted from the 2005 paper. MinV 0.05 m/s and MaxV 0.25 m/s come from its Figure 1 caption.\[29\] Tune all of them for a desk-height hand.
- **Evidence on audio vs visual feedback is thin.** The best study found (Cabreira & Hwang 2018) tested older adults on a slow selection task.
- **Webcam gaze figures come from controlled studies.** Real laptop use, with head motion and varied lighting, is typically worse.
- **Several rules here are my inference** and are marked as such: closing-velocity onset, occlusion hold duration, iPhone-local click sound, keystroke suppression, palm-flip trigger. The Stillpoint repository is a hobby project and is used only as corroboration.

## Sources

1. [Grab specs](https://developers.meta.com/vr/design/grab_specs/)
2. [Apple Patent | Indirect motion mapping pipeline and pinch centroid - Nweon Patent](https://patent.nweon.com/38959)
3. [GitHub - Zero-State-Logic/Stillpoint: Mid-air hand control for your laptop that clicks where you meant. Pinch-onset rewind + One Euro filtering, evaluated with an ISO 9241-411 Fitts task (Python, MediaPipe). · GitHub](https://github.com/Zero-State-Logic/Stillpoint)
4. [1 ViewfinderVR: Configurable Viewfinder for Selection of Distant Objects in VR](https://www.cs.ucf.edu/courses/cap6121/spr2026/readings/Kim2021.pdf)
5. [Direct vs. Score-based Selection: Understanding the Heisenberg ...](https://cislab.hkust-gz.edu.cn/media/documents/Direct_vs__Score_based_crc.pdf)
6. [Direct vs. Score-based Selection: Understanding the Heisenberg Effect in Target Acquisition Across Input Modalities in Virtual Reality](https://arxiv.org/pdf/2602.01061)
7. [Hands UI best practices](https://developers.meta.com/vr/design/hands-ui-best-practices/)
8. [Design Principles](https://developers.meta.com/vr/design/hands-plain-language-principles/)
9. [Design for spatial input - WWDC23 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2023/10073/)
10. [Design for spatial input - WWDC23 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2023/10073/?time=949)
11. [Explore immersive sound design - WWDC23 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2023/10271/?time=16)
12. [Explore immersive sound design - WWDC23 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2023/10271/)
13. [View in English](https://developer.apple.com/videos/play/wwdc2023-10271)
14. [Keyboards and text entry - Ultraleap documentation](https://docs.ultraleap.com/xr-guidelines/Components/keyboards-text.html)
15. [UI Components - Ultraleap documentation](https://docs.ultraleap.com/TouchFree/touchless-interfaces/ui-components.html)
16. [Evaluating the effects of feedback type on older adults’ performance in mid-air](https://centaur.reading.ac.uk/78994/2/sui2018_targets_CAMERAREADY.pdf)
17. [(PDF) Evaluating the Effects of Feedback Type on Older Adults' Performance in Mid-Air Pointing and Target Selection](https://www.researchgate.net/publication/328176361_Evaluating_the_Effects_of_Feedback_Type_on_Older_Adults'_Performance_in_Mid-Air_Pointing_and_Target_Selection)
18. [Eye gaze & the next wave of user interfaces](https://www.shapesxr.com/articles/eye-gaze-the-next-wave-of-user-interfaces-led-by-the-apple-vision-pro)
19. [WWDC 2023 Viewing Guide - Use Your Loaf](https://useyourloaf.com/blog/wwdc-2023-viewing-guide/)
20. [Buttons](https://developer.apple.com/design/human-interface-guidelines/buttons)
21. [GaVe: A Webcam-Based Gaze Vending Interface Using One-Point Calibration](https://arxiv.org/pdf/2201.05533)
22. [Evaluation of Appearance-Based Methods and Implications for Gaze-Based Applications](https://arxiv.org/pdf/1901.10906)
23. [Best Practices](https://developers.meta.com/horizon/design/hands-best-practices/)
24. [Interactions Setup](https://developers.meta.com/vr/documentation/unity/unity-handtracking-interactions/)
25. [Troubleshooting and Limitations](https://developers.meta.com/vr/documentation/unity/unity-handtracking-troubleshooting-limitations/)
26. [Limitations & Mitigations](https://developers.meta.com/vr/design/hands-limitations-mitigations/)
27. [Design principles - Ultraleap documentation](https://docs.ultraleap.com/xr-guidelines/Getting%20started/design-principles.html)
28. [Patently Apple on X: "https://t.co/uQ3XsQWa33" / X](https://x.com/PatentlyApple/status/2051656462913724724)
29. [Precise and Rapid Interaction through Scaled Manipulation in Immersive](http://lsc.univ-evry.fr/~davesne/ens/ens_efrei_m1/td/prismVR05.pdf)
30. [Do You Need Another Hand? Investigating Dual Body ...](https://people.rennes.inria.fr/Ludovic.Hoyet/Documents/Articles/2022_VR_DewezDualRepresentation.pdf)
31. [(PDF) The Go-Go Interaction Technique: Non-linear Mapping for Direct Manipulation in VR](https://www.researchgate.net/publication/2817497_The_Go-Go_Interaction_Technique_Non-linear_Mapping_for_Direct_Manipulation_in_VR)
32. [The Go-Go Interaction Technique: Non-linear Mapping for Direct Manipulation](https://dl.acm.org/doi/pdf/10.1145/237091.237102)
33. [OneEuroFilter/python at main · casiez/OneEuroFilter · GitHub](https://github.com/casiez/OneEuroFilter/tree/main/python)
34. [Noise Filtering Using 1€ Filter](https://jaantollander.com/post/noise-filtering-using-one-euro-filter/)
35. [控制UIScrollView的减速速度](http://sharonhu1990.github.io/%E6%8E%A7%E5%88%B6ScrollView%E7%9A%84%E5%87%8F%E9%80%9F%E9%80%9F%E5%BA%A6.html)
36. [apple-design Skill - emilkowalski](https://www.ui-skills.com/skills/emilkowalski/apple-design)
37. [Meet SwiftUI for spatial computing - WWDC23 - Videos - Apple Developer](https://developer.apple.com/videos/play/wwdc2023/10109/)
38. [Learn about Hand and Body Tracking on Meta Quest](https://www.meta.com/help/quest/articles/headsets-and-accessories/controllers-and-hand-tracking/hand-tracking/)
39. [Microgestures](https://developers.meta.com/vr/design/design-microgestures/)
40. [Hand tracking microgestures OpenXR extension](https://developers.meta.com/vr/documentation/unity/unity-microgestures/)
41. [Hand tracking Microgestures in Unreal Engine](https://developers.meta.com/horizon/documentation/unreal/unreal-microgestures/)
42. [STMG: A Machine Learning Microgesture Recognition System for Supporting Thumb-Based VR/AR Input](https://openreview.net/forum?id=5p2ISZYdos)
43. [stmg/README.md at main · facebookresearch/stmg · GitHub](https://github.com/facebookresearch/stmg/blob/main/README.md)
44. [A Comparison of Virtual Reality Menu Archetypes: Raycasting, Direct Input, and Marking Menus](https://johannwentzel.ca/projects/vrmm/index.html)
45. [Evaluation of Body-Referenced Graphical Menus in Virtual Environments Irina](https://www.cs.ucf.edu/~jjl/pubs/GI2020-1.pdf)
