# Research synthesis: what the six reports say, where they disagree, and what we have since measured

Sources: `deep-research/general/{claude,gemini,openai}.md` (Phase I) and
`deep-research/phase2/{claude,openai}.md` plus `macOS Spatial Input Engineering Audit.pdf` (Phase II, Gemini).
All six were read in full, including the Gemini figures and the PDF tables. This document is the
working interpretation of them; it is not a specification. Where a claim has since been checked on
our own hardware, the measurement wins and the experiment is cited (`docs/experiments/LEDGER.md`).

Status labels: **MEASURED** (by us, on our hardware), **VERIFIED** (primary source read),
**REFUTED**, **OPEN** (needs an experiment), **ESTIMATE** (nobody has measured it).

## 1. How the conclusions moved between Phase I and Phase II

Phase I converged on one picture: iPhone Pro lying flat on the desk with the rear Ultra Wide camera
looking up at 120 fps, a MediaPipe-style detector + ROI landmark network on the phone's Neural
Engine, ~0.5 KB landmark packets to the Mac, a Mac-side estimator (One Euro / Kalman + short
prediction), pinch with hysteresis, relative pointing with clutching, and `CGEvent` (or CoreHID)
injection. LiDAR, acoustic sensing, multi-camera, Watch and UWB were excluded. The three reports
disagreed mainly on transport (usbmuxd vs peer-to-peer Wi-Fi/QUIC vs "USB-C CDC-NCM") and on how
confidently to quote latency (Gemini: 11.8 ms sensor-to-HID; the others refused a number).

Phase II was commissioned as an audit and removed four load-bearing assumptions:

1. *Flat placement is geometrically bad.* A lens lying in the desk plane cannot see a fingertip on
   the desk at all, and sees nothing of a resting hand until it is well above the desk.
2. *Ultra Wide at 120/240 fps was never verified* for third-party apps.
3. *"USB-C CDC-NCM" is not an app-accessible transport*; usbmuxd (PeerTalk) is the real wired path,
   and Wi-Fi Aware does not exist on macOS.
4. *Virtual HID is entitlement-gated*; `CGEvent` + Accessibility under Developer ID is the
   realistic baseline, and Mac App Store distribution is effectively excluded.

It also added things Phase I missed: MANO licensing blocks HaMeR/WiLoR-class models commercially;
NVIDIA EgoHand is a possible commercially usable teacher; the undocumented MacBook IMU exists but is
a liability; webcam gaze is good for regions, not UI elements; desk taps should be "optics say
where, vibration/audio says when".

None of the Phase II authors had the Phase I texts (they say so), so Phase II audits the *brief's
description* of Phase I. That is why a few Phase II "refutations" overshoot — see item C1.

## 2. Contradictions and how each currently stands

| # | Question | Who said what | Status |
|---|---|---|---|
| C1 | Does the rear Ultra Wide expose 120/240 fps to a third-party app? | P1 Claude/Gemini assumed yes. P2 Claude: "unverified; treat as false for design" and moved to the main camera. P2 OpenAI: unverified. P2 Gemini: "unverified / high risk" yet still recommended a 4:3 Ultra Wide 120 Hz mode. | **MEASURED (format table)**, E-0003: iPhone 17 Pro Max / iOS 27.0.1 exposes Ultra Wide 1920x1080 at up to 120 fps un-binned and up to 240 fps binned, 106.2 deg horizontal FOV, 20 mm minimum focus, custom exposure and lens lock supported. **16:9 only**: the best 4:3 Ultra Wide mode is 1440x1080 at 60 fps. So P2 Claude's rejection is wrong for this device, and P2 Gemini's "4:3 at 120 Hz" does not exist. Sustained delivery is still **OPEN** (needs camera permission). |
| C2 | Where should the phone go? | P1: flat, lens up. P2: low and oblique. P2 Gemini quantifies a "25-30 deg low-profile wedge". | **OPEN**, and the Gemini number is ambiguous in exactly the way the brief warns about. Its visibility maths (lower ray at -20 deg, desk visible from 9.6 cm) only works if 25 deg is the elevation of the *optical axis* above horizontal, which means the phone body stands about 65 deg from the desk — nearly upright — not a low wedge. A phone body tilted 25 deg has its optical axis at 65 deg and never sees the desk. Its numbers also assume the 4:3 mode (89.9 deg vertical FOV) that C1 shows is 60 fps only; in the 16:9 modes that reach 120 fps the short-axis FOV is 73.7 deg, so in landscape the desk only becomes visible from ~16.7 cm (the PDF's own 16:9 figure). Portrait orientation swaps the trade: 106 deg vertically (desk visible from ~6.6 cm with the same axis elevation and a 35 mm lens height) but only 73.7 deg horizontally. This has to be settled with footage, not geometry alone. |
| C3 | Wired transport | P1 Claude: usbmuxd. P1 OpenAI: no supported wired path, use Network.framework P2P. P1 Gemini: CDC-NCM over Network.framework ("100% public"). P2 (all three): CDC-NCM refuted; usbmuxd for wired; infrastructure Wi-Fi UDP for wireless; AWDL has periodic 50-100+ ms stalls. | Platform facts **VERIFIED** by the Phase II sources; our own latency/jitter numbers are **OPEN**. Note usbmuxd is itself an undocumented protocol and needs a non-sandboxed Mac app. |
| C4 | Input injection | P1 Gemini: CoreHID `HIDVirtualDevice` as primary. Everyone else: `CGEvent`. | CoreHID entitlement is discretionary (**VERIFIED**). `CGEvent` is the baseline; latency and coalescing behaviour **OPEN**. |
| C5 | How fast is the tracker? | fasthands: 0.55 ms tracking / 1.65 ms detect+track, one hand, M4. P1 Gemini: 2-4 ms for two hands on iPhone (estimate). P2: none of this is an iPhone number. | **MEASURED** on the development Mac (E-0002) and on the iPhone 17 Pro Max (E-0004); see the ledger. The reports were right that nothing published transferred. |
| C6 | Is MediaPipe's "world landmarks" output a usable metric 3D skeleton? | P1 treated it as 3D. P2: scale-ambiguous, model-derived. | **MEASURED** (E-0002): bone lengths in that output vary by ~18% (mean coefficient of variation over the E-0002 corpus; an earlier draft quoted 13% from a smoke run) within a single tracked hand, so it is not a rigid skeleton. Any 3D use needs a kinematic fit with calibrated bone lengths. |
| C7 | MediaPipe handedness convention | MediaPipe docs: labels assume a mirrored image. | **MEASURED** (E-0001, small sample): the raw label was correct on an un-mirrored photo of a known left hand and agreed with Apple Vision. No swap is applied; identity must come from spatial continuity, not from this classifier. *Update 2026-12-04 (model survey, reported from the current MediaPipe documentation, not re-read here):* the documentation now states that the labels are the subject's own hands and that a mirrored image inverts them, which agrees with the measurement. A source that mirrors the picture (the Mac-camera mode of the lab app) therefore sees inverted labels. |
| C8 | Licences | P2 Gemini: "InterHand2.6M is CC BY 4.0 (Kaggle mirror)"; "WiLoR ViT-H ~610M"; "EgoHand explicitly cleared". P2 Claude: InterHand CC-BY-NC; WiLoR ViT-L. | **VERIFIED** in `licensing.md`: InterHand2.6M is CC BY-NC 4.0; WiLoR is ViT-H/16 and CC BY-NC-ND; MANO forbids commercial use and commercial training; EgoHand is commercially usable only subject to Meta's DINOv3 / SAM 3D Body terms. New finding: the `fasthands` wheel's *default* detector is fine-tuned on WHIM (CC BY-NC-ND); we use the original Google palm detector instead. |
| C9 | LiDAR | P1: exclude (15 Hz true rate, 256x192, >25 cm). P2: keep for one-shot / asynchronous scale calibration. | **OPEN**. Format table (E-0003) confirms the LiDAR depth camera device tops out at 60 fps video and rides on the main camera. |
| C10 | AirPods motion rate on macOS | 25 Hz, 50 Hz and 100 Hz are all quoted. | **OPEN**; trivial to measure once we get to head input. |
| C11 | MacBook SPU accelerometer | P2 Gemini: usable without root with Input Monitoring. P2 Claude: Apple acknowledged it as a leak (BRUTUS) and is mitigating. | Experimental only, never a dependency (also a brief requirement). **OPEN**. |
| C12 | End-to-end latency | 11.8 ms to HID (P1 Gemini) ... 26-73 ms motion-to-photon (P2 Claude) ... 29-45 ms modelled (P2 Gemini). | All **ESTIMATE**. Camera delivery latency, transport and display are unmeasured. |

## 3. Assumptions that nobody supported

* "A <2 MB FP16 model stays resident in ANE SRAM and runs in 1.5-2 ms per hand" (P1 Gemini) — an
  extrapolation from an unrelated upscaler benchmark and a reverse-engineering preprint.
* Rolling-shutter readout of 4.7-5.6 ms for the Ultra Wide — taken from cinema-mode lab tests, not
  from the binned high-frame-rate modes we would use.
* "ISP + delivery is 1-2 ms / 3.5-5 ms / 3-15 ms" — three different guesses; Apple publishes nothing.
* "The macOS cursor is on a hardware plane, ~1 refresh from event to photon."
* That EgoHand, an *egocentric* model trained on head-mounted views of the backs of hands, is a good
  teacher for a camera that looks up at palms from the desk. Plausible, unproven.
* That a general landmark model needs fine-tuning for the desk viewpoint. Equally unproven in the
  other direction; this is exactly what the benchmark environment exists to decide.

## 4. What the reports agree on and we accept as the starting hypothesis

* Perception on the phone, compact timestamped landmark state to the Mac, interaction state on the Mac.
* Two-stage tracking (detector only when needed, ROI landmark network every frame).
* Latest-frame-only everywhere; no queues deeper than one; capture timestamps carried end to end.
* 2D / 2.5D scale-invariant features for pinch and pointing; metric depth only where an interaction
  truly needs it; contact from a vibration/audio event, position from optics.
* Relative pointing with clutching; pinch as the discrete event; hysteresis; no long gesture windows.
* Report P50/P95/P99 and physical motion-to-photon separately from prediction effects.

These are hypotheses to validate, in the order the brief sets: perception first.
