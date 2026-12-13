# Shared context (paste at the top of every prompt)

We are building **Air Control**: a spatial input layer for macOS. A recent iPhone Pro lies flat on the desk
in front of the keyboard, rear cameras facing up, and watches the user's hands from below (palms 20 to 45 cm
above it). The Mac reacts as if the air above the desk were a touch surface with depth. The feel we are
aiming for is Apple Vision Pro's hand input, without a headset.

**Hardware we may use, and nothing else:** one Apple-silicon MacBook (display, camera, microphones, speakers,
trackpad, motion sensors), one recent iPhone Pro (0.5x / 1x / tele rear cameras, LiDAR, TrueDepth front
camera, microphones, speaker, Taptic Engine, IMU, magnetometer, barometer, UWB, Wi-Fi, Bluetooth), one pair
of AirPods. No extra cameras, markers, gloves, rings or wearables.

**What already works (measured, not planned):**
- iPhone: 0.5x camera at 1920x1080, 240 frames per second; hand landmarks on device (MediaPipe Hand
  Landmarker converted to Core ML, on the Neural Engine): 21 landmarks per hand, two hands. Camera frame to
  network packet: 12 ms median, 18 ms at the 99th percentile. 240 packets per second to the Mac over Wi-Fi
  or cable.
- Mac: Swift engine with a Kalman-filtered pointer read ahead in time, a pinch state machine, hand position
  in 3D from one camera (distance from the apparent palm size), throw direction within about 20 degrees.
  Demos in SceneKit and Metal at 120 Hz.

**Known limits (measured):**
- Fingertips brought within about 1 cm without touching are read as a pinch. The landmark distance at a real
  quick pinch (0.15 to 0.20 hand sizes) is the same as at a 1 cm gap (0.17 to 0.21).
- When the thumb hides the index fingertip, the landmark model sometimes draws the index finger straight,
  on top of the middle finger, for 25 to 800 ms.
- Pinches with the palm turned up (back of the hand to the camera) are mostly missed.
- Distance from palm size shifts 7 to 30 percent when the hand turns or closes without moving.
- A still hand's pointer jitter is mostly 1 to 4 Hz sway of 0.5 to 2 pixels, not fast noise.

**How to answer:** separate what is documented or measured by others (with a link to the primary source:
paper, patent, Apple documentation, WWDC session, repository) from what is your inference. Give numbers
(latency, accuracy, range, frame rate, model size) wherever a source has them. Say plainly when something is
not possible on this hardware or when you could not find evidence. Prefer sources from 2022 onward, but keep
older work when it is the origin of an idea. End with a ranked shortlist: what to build first, expected
effect, effort, and the main risk.
