# 02 - Real depth from the iPhone while tracking at 240 fps

(Paste `_context.md` above this.)

**Question.** Today the hand's distance comes from its apparent size in one camera. What is the best depth we
can actually get from an iPhone Pro lying on its back, at 20 to 45 cm, without giving up the 240 fps hand
tracking on the 0.5x camera?

Find primary sources (Apple documentation, WWDC sessions, developer forum answers from Apple engineers,
teardowns, measurements) for:
1. **LiDAR through AVFoundation** (`builtInLiDARDepthCamera`, depth data output): which colour camera it pairs
   with, supported frame rates and resolutions, minimum and maximum range, accuracy at 20 to 45 cm, behaviour
   on skin, latency, and whether it can run in the same `AVCaptureMultiCamSession` as a 240 fps 0.5x stream.
   Which formats are multi-cam capable, and what the hardware cost limits are.
2. **LiDAR through ARKit** (scene depth, smoothed depth): frame rate, latency, and whether ARKit can coexist
   with a separate high-frame-rate capture session.
3. **Stereo from two rear cameras** (0.5x + 1x dual or triple virtual devices, synchronised capture,
   `AVCaptureDepthDataOutput` disparity): baseline, usable range, frame rates, calibration data available.
4. **TrueDepth** if the phone were face up instead: range, rate, accuracy on hands, and what we would lose.
5. **Fusion.** Published ways to fuse sparse, slow, accurate depth (30 to 60 Hz) with fast monocular landmarks
   (240 Hz): per-hand scale calibration, Kalman fusion, learned scale. Expected accuracy of distance and of
   velocity along the camera axis.
6. **Monocular alternatives** that need no new sensor: metric hand models (MANO-based: HaMeR, WiLoR and
   successors), per-user hand size calibration, and their real-time cost on Apple silicon.

Deliver: a table of options (rate, range, accuracy, latency, coexists with 240 fps yes / no / unknown, source),
the one experiment per option that would settle the unknowns on a real device, and the ranked shortlist.
