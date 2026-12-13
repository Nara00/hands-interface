# 01 - Telling a real fingertip touch from a near-touch

(Paste `_context.md` above this.)

**Question.** With only the hardware listed, how can we know that thumb and index finger are actually
touching, to within a few millimetres and a few milliseconds, when a camera sees the hand from below at 20 to
45 cm and 240 frames per second?

Research and compare, with sources and numbers:
1. **Vision methods for contact.** Small classifiers on a crop around the fingertips (touch / no touch),
   contact from skin deformation or blanching, from the shadow or gap between the fingers, from the closing
   speed profile (fingers decelerate abruptly at contact), from optical flow at the fingertips. What accuracy
   and latency do published systems report (Meta Quest, Apple Vision Pro, Ultraleap, Google Soli-era camera
   work, academic work such as pinch or tap detection on bare hands)? What do Apple's and Meta's patents say
   about how a pinch is decided?
2. **Data.** Public datasets with frame-accurate contact labels for pinches or finger taps. Cheap ways to
   label our own 240 fps footage automatically (for example the sound of the fingers meeting, a conductive
   trick with the phone or trackpad, or a second view).
3. **Other sensors we own.** Can the iPhone's or Mac's microphones hear a fingertip touch at 20 to 40 cm?
   Active acoustic sensing (inaudible tones from the speaker, Doppler or channel response in the microphones:
   SoundWave, FingerIO, LLAP, Strata and later work) for micro-gestures or contact: resolution, range,
   robustness, and whether iOS and macOS expose audio with low enough latency. LiDAR or TrueDepth at this
   range: can either resolve a 5 mm gap between fingertips?
4. **Temporal models.** Small sequence models over landmark tracks that separate a touch from a near-touch,
   and how much data they need.

Deliver: a comparison table (method, evidence, expected accuracy, added latency, compute on an iPhone at 240
fps, data needed), then the ranked shortlist.
