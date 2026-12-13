# 09 - Keeping an iPhone cool while it tracks hands at 240 fps

(Paste `_context.md` above this.)

**Measured problem.** In a 700 second session (0.5x camera, 1920x1080 binned, 240 fps, two small Core ML
models on the Neural Engine for every frame, a JPEG preview 14 times per second, UDP over Wi-Fi, screen on,
phone lying on a desk) the phone's thermal state went from nominal to fair after 100 s and to serious after
400 s. In the serious state it skipped 2.5 times as many frames. Battery fell 5% in those 700 s.

**Question.** What are the proven ways to run high-frame-rate capture plus on-device inference on an iPhone
for an hour without leaving the nominal or fair thermal states, and how much does each save?

Research with primary sources (Apple documentation and WWDC sessions on thermal state, system pressure and
sustained performance; developer forum answers from Apple engineers; measurements published by camera,
AR and computer-vision app developers; teardown and power-measurement write-ups):
1. **Where the heat comes from** in this kind of workload: sensor read-out at 240 fps, the image signal
   processor, the Neural Engine, the CPU threads that copy and crop, JPEG encoding, Wi-Fi transmission at
   240 packets per second, the display. Any published per-component power figures for recent iPhones.
2. **Capture settings that change power**: binned against full read-out formats, resolution, pixel format,
   frame rate (120 against 240), exposure duration and ISO, disabling stabilisation, HDR, geometric
   distortion correction, auto-focus and other automatic adjustments, session presets, multi-cam cost.
3. **Adaptive strategies**: dropping to a low frame rate while no hand is in view and switching back fast
   enough (how long does an `activeFormat` or frame-duration change take?), running the detector less often,
   skipping inference on frames that did not change, duty-cycling, reacting to
   `ProcessInfo.thermalState` and `AVCaptureDevice.systemPressureState` before the system throttles.
4. **Neural Engine specifics**: power of the Neural Engine against GPU or CPU for small models, batch
   against sequential calls, model size against power, what quantisation saves.
5. **Transport**: power cost of UDP over Wi-Fi at 240 packets per second against a USB cable (and which
   wired transports third-party apps may use), packet batching, Wi-Fi power-save interactions.
6. **Physical and system factors**: screen brightness or a black screen, charging while running (MagSafe
   heat), cases, lying on a desk against a stand, Low Power Mode effects on capture and on the Neural Engine.

Deliver: a table (measure, expected saving, evidence, cost to the experience), the order in which to try
them, and the measurement protocol you would use to compare them fairly.
