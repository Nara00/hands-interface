# 05 - What makes hand input feel magical: the design playbook

(Paste `_context.md` above this.)

**Question.** Beyond low latency, which concrete design decisions make Apple Vision Pro, Meta Quest and the
best mid-air interfaces feel precise, alive and trustworthy, and which of them transfer to a laptop screen
with hands tracked from below and no headset?

Collect, with sources (Apple Human Interface Guidelines for visionOS, WWDC sessions, patents, Meta
Interaction SDK documentation, Ultraleap guidelines, HCI papers, credible teardown write-ups):
1. **Targeting**: indirect pinch with gaze, direct touch, ray casting, hover states, target expansion,
   snapping, gain curves (pointer acceleration, PRISM and its successors, Go-Go and non-linear reach), and
   how each handles hand tremor.
2. **Pinch and release**: thresholds, hysteresis, how products avoid accidental release and the "Heisenberg
   effect" (the pointer moving as the fingers close), drag inertia, throw velocity estimation.
3. **Feedback without touch**: the exact sound design used for hover, press, release, detents and scrolling
   (frequencies, durations, when they play), visual micro-interactions (highlights, depth, parallax, squash
   and stretch, shadows), and evidence for which cues matter most when there is no haptic.
4. **Menus and commands in the air**: palm-up menus, wrist or hand-attached palettes, marking menus, radial
   pickers with detents, microgestures (thumb sliding along the index finger, double pinch), and measured
   speed and error rates.
5. **Fatigue**: gorilla arm research, resting-hand interaction (elbows on the desk), how much motion to ask
   for, clutching.
6. **System-level behaviours** that earn trust: what happens when tracking is lost, how confidence is shown,
   how accidental input is prevented while typing or resting.

Deliver: a checklist of 30 to 50 specific, testable rules (each with its source and a number where one
exists), marked "applies to us as is / needs adapting / headset only", and the ranked shortlist.
