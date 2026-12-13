# Review 11 — request (2026-12-09): Surface Mode, one bounded challenge

You are an independent reviewer. You did not write this. This is ONE pass on ONE decision: there will be no
second round on this material, so say what matters most and stop. Be adversarial about the DESIGN and the
PLAN; do not hunt rare event sequences in code that no hand has touched yet.

## What this is

Air Control turns an iPhone into a hand sensor for a Mac (hands in the air over a phone lying on the desk:
that part exists and runs). In the last hours a second mode was started, for a hackathon demo in 4 to 7 days:
**Surface Mode**. An iPhone on a stand, away from the Mac, looks down at the desk obliquely (40–60 cm up,
35–60° below the horizon), and the desk becomes a programmable interface:

- a rectangle of bare desk is a trackpad that should feel like a Mac's (pointer, tap, two-finger scroll with
  momentum, zoom, rotate, three- and four-finger swipes);
- regions of the desk answer knocks and taps ("a double knock here plays music");
- ordinary things put on the desk become controls (a bottle cap turned is the volume; a hand-written paper
  note is a button and still is after it is moved);
- a creative canvas: draw on the desk with a finger or a pencil, touch a coloured paper to change colour.

Everything is "trigger + physical target + conditions = action" over one set of contracts.

**Nothing of Surface Mode has run on a phone.** There is no footage of a hand on a desk from above. Every
threshold is a first value. The tests are scripted frames and synthetic cameras. Hardware available for the
first session: an iPhone 17 Pro Max (LiDAR) and a second iPhone of unknown model; no stand yet; a MacBook
Pro 14" (its microphones; its camera).

## Where to look (commit in MANIFEST.txt)

- `swift/ACTrackingCore/Sources/ACSurface/`: `Surface.swift` (what a surface sensor reports),
  `Workspace.swift` and `Actions.swift` (regions, things, triggers, mappings, actions, as a JSON file),
  `Geometry.swift` (camera pinhole + pose + desk plane → desk metres; the frame hangs from the phone),
  `Contact.swift` (touch or hover: height with hysteresis, a resting height learnt per finger, a sound that
  puts the finger down early), `Trackpad.swift`, `Interactor.swift` (regions and things → events),
  `MappingEngine.swift`, `KnockDetector.swift` (delegated; synthetic audio only).
- `swift/ACTrackingCore/Sources/ACWire/SurfacePackets.swift`: the datagram a phone in Surface Mode sends
  (hands + camera + plane + a depth per landmark).
- `apps/AirControlLab/Sources/Surface/`: the app's doors (`SurfacePorts.swift`), `ActionDispatcher.swift`
  (delegated), `DeskMicrophone.swift` (delegated), `Canvas/` (delegated).
- `apps/AirControlLab/Sources/Desk/DeskGestures.swift` and `docs/research/notes/macos-gesture-synthesis.md`
  (delegated): what of a trackpad's gestures can be synthesised with public means and what cannot.
- Tests: `swift/ACTrackingCore/Tests/ACSurfaceTests/`.

Not written yet (so do not review their absence as a bug, but do say if the plan for them is wrong): the
phone-side probe (planned: ARKit world tracking with horizontal plane detection and LiDAR `sceneDepth` at
60 fps, feeding the existing hand tracker with `capturedImage`, sending "ACS1"); the Mac-side hub that
turns packets into frames and carries out commands; the workspace editor; object discovery (planned: a
model of the empty desk seen from straight above, differencing, Vision for text and feature prints).

## The questions (answer these; nothing else is asked)

1. **Sensing plan.** ARKit + LiDAR depth sampled at the fingertip landmarks is plan A for "does the finger
   touch". Is that the fastest route to a trackpad that works on stage in under a week, given what LiDAR
   `sceneDepth` actually resolves at 40–70 cm on a fingertip (256×192, its noise, its temporal filtering,
   its behaviour at depth edges) and that ARKit runs the wide camera at 60 fps? What would you do instead or
   in addition with exactly this hardware (second iPhone as a low side view; the Mac's microphones; the
   phone's own microphone; a fingertip's shadow; anything else)? Be concrete about the order to try things
   in the first two hours with the phone, and what measurement decides each fork.
2. **Contact estimator** (`Contact.swift`). Given the above, what is wrong in principle with: one resting
   height per finger, down/up margins of 5 and 13 mm, upward learning only on sound-confirmed touches, a
   sound allowed to put down "the finger coming down fastest within 30 mm"? What will the first real session
   show that this design cannot absorb by changing numbers?
3. **Geometry** (`Geometry.swift`, `SurfacePackets.swift`). Any error in the arithmetic or the conventions
   (ARKit camera axes, intrinsics against `capturedImage`, the plane, landmark coordinates) that scripted
   tests with a self-consistent synthetic camera cannot catch? Is "the desk frame hangs from the phone" the
   right default for regions that must stay put, and what breaks it?
4. **The contracts** (`Surface.swift`, `Workspace.swift`, `Actions.swift`, `MappingEngine.swift`). What is
   missing or mis-shaped that will hurt within the week: for the trackpad, for knocks placed by region, for
   things as dials and buttons, for the canvas? What is there that should be cut?
5. **Trackpad feel.** From `Trackpad.swift` and the gesture note: the three things most likely to make it
   NOT feel like a Mac's trackpad, in order, and the cheapest fix for each.
6. **Security.** The rule is that text read from the desk never chooses or changes an action, and anything
   that runs code needs the person's explicit yes on that mapping, whoever wrote the workspace file. Where
   does the code as written let that slip?
7. **What to cut.** If only three days of work fit before the demo, what would you drop from the list at
   the top, and what would you never drop?

## Form of the answer

At most 12 findings, most important first. For each: what, why it matters for the demo, the concrete
evidence (file and line, or the physics), and the cheapest thing to do about it. Mark each as BLOCKER (the
demo cannot work without it), MAJOR, or NOTE. Do not pad; "nothing to add" is an acceptable answer to a
question. Do not propose process (more reviews, more tests of the same kind).
