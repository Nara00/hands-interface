# 03 - AirPods as part of the input: head pose, spatial sound, and a screen that looks like a window

(Paste `_context.md` above this.)

**Question.** What can a pair of AirPods add to a hands-in-the-air interface on a Mac, both as a sensor and as
feedback, that would make people say "how is it doing that"?

Research with sources and numbers:
1. **Head tracking as a sensor.** `CMHeadphoneMotionManager` on macOS and iOS: which AirPods models, update
   rate, latency, drift in yaw, what is and is not exposed (attitude, rotation rate, acceleration; no
   position). Can it stand in for gaze: "look at a window, pinch to act on it"? Published accuracy of head
   pose as a pointing or targeting signal, and how products combine head or gaze with pinch (Vision Pro,
   HoloLens, Quest).
2. **Head-coupled perspective ("fish tank VR")** on a laptop screen: off-axis projection driven by the
   viewer's head position so that 3D content appears to sit behind or in front of the glass. What tracks the
   head best on our hardware: the Mac's camera (face landmarks, ARKit-style face tracking is not on macOS:
   what is?), AirPods motion, or both fused? Required latency and accuracy for the illusion to hold, known
   failure modes, and the best public demos (Johnny Lee's Wii demo and its descendants, recent webcam
   versions, Looking Glass style comparisons).
3. **Spatial audio as feedback.** Sounds anchored to virtual objects with head-tracked binaural rendering
   (PHASE, AVAudioEngine environment node, personalised spatial audio): latency, API limits on macOS,
   whether a hand-held virtual object can audibly move with the hand. Research on audio-only or audio-first
   feedback replacing missing haptics in mid-air interaction.
4. **Other AirPods inputs**: stem presses and swipes, head nods and shakes (as in recent iOS), in-ear
   detection, microphones (voice, non-speech sounds), and what third-party apps may read.

Deliver: for each idea, feasibility on this hardware (yes / partly / no, with the API that makes it so), the
expected "wow", effort, and the ranked shortlist.
