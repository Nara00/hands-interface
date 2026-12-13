# ADR-0003 — Surface Mode: the desk as a programmable interface

* **Status** Working design, 2026-12-09. Built in one evening without a phone: the engine, the wire format,
  the phone's probe, the Mac's hub, the editor, the canvas, the action dispatcher, the knock detector.
  **Nothing in it has been tried on hardware.** Every threshold is a first value; every "works" below means
  "passes its scripted or synthetic check".
* **Decider** Principal engineer (Claude Fable 5.2), on the owner's brief of the same day ("Air Control: a
  programmable physical interface for macOS") and their answers: a demo in 4 to 7 days; two iPhones; no stand
  yet; on stage: a trackpad on the desk, knocks by place, things and paper buttons, drawing.
* **Evidence** 32 engine tests on scripted frames and synthetic cameras
  (`swift/ACTrackingCore/Tests/ACSurfaceTests`), 2 of the wire format, 12 of the knock detector on synthetic
  sounds, six
  checks in the app's self-test (`surfaceHub`, `actionDispatcher`, `deskGestures`, `canvas`, `surfaceEditor`,
  `deskMicrophone`), one bounded external challenge (`docs/reviews/2026-12-09-review-11-*`). No measurement.

## D1. What it is

Air Control so far is hands in the air over a phone lying on the desk. Surface Mode is the desk itself: a
phone on a stand, away from the Mac, looks down at the desk at an angle, and any part of the desk, and any
ordinary thing put on it, can be given a meaning:

    trigger + physical target + conditions = action

A rectangle of bare desk is a trackpad. A corner knocked twice plays music. A bottle cap turned is the
volume. A hand-written note tapped runs a workflow, and still does after it is moved. Drawing on the desk
with a finger draws on the Mac. These are not five features: they are five workspaces over one set of
contracts, and the person makes their own in an editor.

## D2. The layers, and who owns what

| Layer | Where | It knows about |
|---|---|---|
| Sensing | the phone: `apps/ACProbe/Sources/SurfaceProbe.swift` | ARKit, the camera, the depth sensor, the hand tracker. It decides nothing. |
| Wire | `ACWire/SurfacePackets.swift`: "ACS1" | One datagram per picture: the hands, the camera's pinhole and place, the desk's plane, a depth per landmark. |
| Perception | `ACSurface/Geometry.swift`, `Contact.swift`, `KnockDetector.swift` | Pixels to desk metres; touch or hover; what was heard. |
| Interaction | `ACSurface/Trackpad.swift`, `Interactor.swift` | Fingers, things and sounds on the desk as events of regions and things. |
| Mapping | `ACSurface/MappingEngine.swift`, `Workspace.swift`, `Actions.swift` | Which mapping an event chooses, and what it asks for. Data and decisions only. |
| Action | the app: `Surface/ActionDispatcher.swift`, `Desk/DeskGestures.swift`, `Surface/SurfaceHub.swift` | The one place that touches macOS, behind effects that a check replaces with a recorder. |
| Feedback | the app's sounds, the canvas, the editor's live desk | |
| Configuration | `Surface/Editor/`, `SurfaceModel` (workspaces as JSON files), `SurfaceTrust` | |

`ACSurface` is pure: no camera, no microphone, no UI, nothing posted. Everything above the wire is written
against `SurfaceFrame` (touches, hands, things and sounds, in metres on the desk and seconds on the host's
clock), so a phone, a recording or a script feed it alike. The phone is kept dumb on purpose: the Mac does
the geometry, so a recorded session (`data/captures/surface-*/surface.acsrec`) can be worked through again
with better rules.

A phone in Surface Mode sends "ACS1" and never "ACH1", so the two modes need no rule about whose hands are
whose: a phone lying on the desk (Air Mode) and one looking at it (Surface Mode) can be connected together.
This is the multi-iPhone design, and it is untested.

## D3. Perspective: from an oblique picture to the desk

The phone looks at the desk from the side and above, so nothing can be read off the picture: a centimetre
near the phone and one at the far edge are very different numbers of pixels. Each packet therefore carries
the camera's pinhole, the camera's place in the phone's own world tracking, and the desk as a plane, and the
Mac puts everything on the desk in metres first:

* with a depth for a landmark: the point in space; its place on the desk is straight below it, and its
  height above the desk is known;
* without: where its ray meets the desk, which is right for a finger that touches and too far from the
  phone for one that hovers (2.6 cm for 3 cm of hover from 45°: `GeometryTests`).

The desk's own frame (x to the person's right, y away from them) hangs from the phone: its origin is the
point of the desk straight below the camera, y the way the camera looks, turned by quarter turns for where
the person sits. A phone left on its stand gives the same frame every day with nothing to line up; within a
session the frame is fixed in the world, so a nudge does not move the regions while the tracking holds.

**The challenge's second blocker: move the stand and every region moves with it.** Answered with two marks
(`DeskFrame.registered`, in the Sensing menu): with the regions where they should be, touch two marks on the
desk (two dots of tape) and they are kept in the workspace; after the phone was moved, touch the same two in
the same order and the frame is turned and slid so that they are where they were. A plane has three ways to
move and two points give four numbers: the spare one, the distance between the marks, is the check (more
than 8 % off and the touches are refused). It rests on a fingertip being placed to a centimetre, which is
step 2 of the first session and unmeasured; marks far apart forgive more. Checked on a synthetic camera that
is moved and turned (`twoMarksBringTheDeskBack` in the app, `testTwoMarksPutTheRegionsBackAfterThePhoneWasMoved`
for the arithmetic).

Two cases found by running the Mac side from the socket on (a session made from a synthetic camera, sent
over the loopback by `acwire-send` to a copy of the app: the Desk screen showed the desk, the phone's height
and angle and the hand, which is the first time the listener, the hub and the screen ran together):

* **The phone goes quiet.** Nothing noticed: a finger that was down stayed down for good, and with it a
  held mouse button. Now half a second without a packet lets go of everything (frames with no fingers, as
  late as they really are, so that a finger which vanished is not a tap; `aQuietPhoneLetsGo`, seen failing
  without the fix, and `aFingerThatVanishesIsNotATap`). The frame is kept: after a gap in the network the
  phone's world is the same one.
* **The phone's app starts again.** Its camera is then placed in a new world, and a frame kept from the run
  before (one found by the marks was kept on purpose) would put every region somewhere else. A packet
  number that starts over lays the frame under the phone again and says so (`aPhoneStartedAgainGetsAFreshDesk`);
  so does a new connection, which is what another phone or a restarted app is to the listener.
* **Two phones send their desk at once** (the owner has two; tried with two senders on the loopback): their
  frames were taken for one phone's, 121 "pictures a second", every finger flickering into taps (the list
  counted "Tap ×56"), and the card on the desk no longer found because the desk was forgotten at every
  jump of the packet numbers. The listener now uses one phone's desk at a time: a second one is ignored and
  the person is told; it takes over when the first has been quiet for two seconds. Seen on the same run
  afterwards: 60 a second, the card found, no taps, one line saying a second phone was ignored. The second
  phone's planned role (a side view of the gap under a finger) is another stream and is not built.

Weighed against it:

| Alternative | Why not (now) |
|---|---|
| A homography from four touched corners or a sheet of paper, the existing 240 fps camera pipeline | Needs a calibration step before anything works, and gives no height. It is the fallback if ARKit's 60 fps or its tracking disappoint, and the registration step above is half of it. |
| Gravity plus a known camera height, no world tracking | Works on any phone, but a bumped phone silently moves everything and the scale needs a known length. Kept as an idea for a phone without a depth sensor. |
| Doing the geometry on the phone | Recordings could not be re-run with better geometry. |

## D4. Touch or hover: the decision everything stands on

**First measurement (2026-12-09, ledger S-2):** on a dark wooden desk, the phone 32 cm up looking 56° down,
the index fingertip read 4 to 8 mm while it touched and 40 to 70 mm lifted, with nothing in between but the
way down and up; the other fingers stayed at 39 to 70 mm. The numbers in use are now a resting height of
7 mm, down below 13, up above 20. A hover of 5 to 10 mm, the case this section is about, has not been tried.

From one colour camera a finger on the desk and one a centimetre over it look almost alike. What decides,
in the order it is believed (`Contact.swift`):

1. **A height**, from the phone's depth sensor read a little way back along the finger: down at the finger's
   resting height plus 5 mm, up at plus 13 mm. Where a finger rests is set by laying the hand flat (learning
   it from use is off: a finger rolling from pad to tip shows several heights while it stays down). A depth
   that puts a fingertip on the desk itself is the desk seen past the finger, and is "unknown", not "low".
2. **A sound.** A tap is heard to the millisecond and arrives before the picture of the same moment. It
   belongs to the finger just seen to land; otherwise it puts down a finger that is coming down near the
   desk; it never puts down a finger at rest, and an ambiguous sound creates no touch.
3. **The sensor's own belief**, where there is no height.

With neither height nor belief a sound can say a finger landed but nothing says when it lifts: taps and
knocks work, a trackpad does not, and the code does not pretend otherwise.

**This is the highest risk in the whole design and it is unmeasured.** The depth map is 256×192: at 40 to
70 cm a fingertip is a few samples wide. Whether it separates a touch from a 5 to 10 mm hover on this phone
is the first thing the first session must find out (D9). If it does not: the second phone as a low side
view of the gap under one finger; if that does not either: an explicit clutch for pointing, and sounds for
discrete actions only.

## D5. The trackpad

`TrackpadRecognizer` says what fingers on a region did, in a trackpad's own units; the hub posts what a
trackpad's driver would: pointer moves with acceleration and a little play, click, double click, tap and
drag, secondary click, two-finger scroll with its phases and momentum (through the existing `DeskEvents`),
zoom, rotate, and three- and four-finger swipes and taps as events a mapping can take.

What macOS allows (`docs/research/notes/macos-gesture-synthesis.md`, delegated): Mission Control, App
Exposé, the Spaces and the rest go out as the person's own keyboard shortcuts, which is public and instant
but does not follow the fingers. Zoom has a public fallback in steps (Command-plus and -minus); rotation has
none. The events a real trackpad sends for zoom, rotate and the Dock's swipes exist only as undocumented
CGEvent types: they are built, read back, never posted, and kept behind a switch that is off
(`DeskGestures.allowUndocumentedEvents`), with their sources and risks written down. It will not feel
identical to a Mac's trackpad, and the differences are known in advance: discrete swipes, stepped zoom, and
whatever the contact decision does to fine pointing.

## D6. Regions, things, knocks

A touch belongs to what it lands on until it lifts: a region that travels with a thing, then the thing
itself (its outline is a region nobody had to draw), then a place on the desk; the higher priority first,
then the smaller. Buttons count taps and knocks; a single tap waits for a possible double only where a
double means something. Sliders and pads report where a finger is; a canvas gives a stroke per finger.

A knock is a sound; where it fell is where the hand that made it was **when it was made** (the detector
reports some 50 ms and a buffer later, so each hand's knuckle is remembered for 0.8 s). The detector
(delegated) tells taps from knocks from everything else by a handful of features whose thresholds have only
met synthetic sounds; the app's own feedback sounds are announced to it so that they are not heard as knocks.

Things: put down, taken away, turned, slid, tapped. A thing under a hand keeps its last seen pose and is not
"removed"; one uncovered more than a quarter turn away is rebased and not carried out, so a volume cannot
jump because a hand left.

Finding things (`ACSurfaceVision`, delegated): each picture the phone sends (four a second, 480 pixels wide)
is warped to the desk seen from straight above with the same geometry as the fingers (`DeskFrame
.pictureFromDesk`), at 2 mm a pixel; the finder keeps what the empty desk looks like per pixel (learnt over
the first second, corrected for a change of light, blind under and around hands, shadows near a hand
ignored) and reports what differs as blobs; the tracker gives them stable numbers through being covered,
slid and turned, and a thing the person named is known again by size, colour, a feature print and its text,
only when exactly one known thing fits. "The desk is empty now" in the Sensing menu learns it again. Checked
on painted desks only (18 tests; in the app `aCardPutOnTheDeskIsFound`: a card drawn into a synthetic
oblique picture is found where it was drawn, to the millimetre, which says that the two halves agree about
the geometry and nothing about a real picture). **No real picture has been through it.** Known before
trying: 480 pixels over a desk seen at an angle is some 2 to 4 mm a pixel at the far side, too coarse to read
handwriting (text on a thing is stored for display and never acted on, D7); a thing the colour of the desk
is not seen; a thing left on the desk while it is learnt is part of the desk until it is taken away.

## D7. Security

* Text read from the desk is untrusted input: it is stored for display and offered as a name, and nothing
  in the engine or the app reads it to choose or change an action.
* Anything that runs code somebody wrote (a shortcut, AppleScript, a shell command, a link that is not a web
  page, text with a line break in it) needs the person's yes on that mapping, given in the editor after
  seeing exactly what will run. The yes is a mark kept on this Mac (`SurfaceTrust`), bound to the mapping's
  target, trigger, conditions, action, drive and curve: an edit needs a fresh yes.
* A workspace file's word is not taken for anything. A mapping from a file this Mac has not accepted is
  shown and not carried out; accepting the file frees the mappings that run no code, and the ones that do
  still need their own yes.
* Nothing reaches the system unless the person armed it ("Actions: carried out"); an automated run has no
  live effects at all, and the microphone starts only from a button.

## D8. What was delegated, and what one challenge changed

To Opus agents, each in its own worktree with its own checks: the action dispatcher, the knock detector and
microphone, the gesture event builders and their research note, the canvas, the editor, the object finder
(`ACSurfaceVision`). Their live effects were compiled and never run.

One bounded challenge by GPT Astra 6.2 (review 11; request, answer and triage in `docs/reviews/`): nine
findings, three of them blockers (prove the depth before trusting it; register regions to the desk; a file
must not supply its own consent). The triage says what was done for each; the second was answered after it
with the two marks of D3. There is no second round.

## D9. First session with the phone, in this order

Each step decides the next; nothing later is worth trying before the one before it holds.

1. **Does it run at all** (10 min): `apps/ACProbe/surface.sh`; the Desk screen says "Desk found", how high
   the phone is and how far down it looks; the hand tracker finds the back of a hand from above (it was
   tuned on palms from below). If it does not: Apple's own hand pose on the Mac from the pictures is the
   fallback to try.
2. **Is a finger where the desk says it is** (10 min): touch four marks at known places, near and far; read
   the error. Check that right is right and away is away. (The line of numbers under the Desk screen's strip
   gives each fingertip's place in centimetres, its height in millimetres and whether it counts as touching.)
3. **Touch or hover, by depth** (45 min, recorded): flat and steep touches, slides, lifts, hovers at 5 to
   10 mm, at both ends of the pad; the second phone filming the gap from the side as the truth. The gate
   proposed by the challenge and taken as the target: 19 of 20 clean contact cycles, no false down in a
   minute of near-hover, transitions within two frames. If it fails: the side phone as the contact sensor
   for one finger; if that fails: a clutch. The session is kept by the Mac as it arrives; `acsurface-dump`
   works through it again off line (heights per fingertip, holes in the depth, landings and lifts for any
   three contact numbers), so the thresholds are set from the recording and not by feel. The tool has only
   seen a session made from a synthetic camera (`SurfaceRecordingTests`).
4. **Sounds** (20 min, recorded): double knocks, quiet taps, typing, music at stage volume, on the Mac's
   microphones; then whether the detector's thresholds separate them at all.
5. Only then: the pointer against the MacBook's own trackpad (gain, play), a click, a scroll; a region with
   a double knock; the two marks (set them, move the stand a hand's width, find them, touch a region). "Lay
   out a starter desk" in the editor puts a trackpad, a knock button, a volume slider and a canvas within
   40 cm of the phone, so that the session does not begin with drawing.
6. After those: a sheet of paper and a mug on the desk (is each found, does it keep its number under a
   hand, does it come back when taken away and returned), then the canvas.

## D10. Not established

Everything on hardware. In particular: whether the tracker sees hands from above; what ARKit's depth gives
on a fingertip; the latency end to end (the target is under 50 ms median, under 80 ms at the 95th
percentile, and nothing has been timed); how hot the phone runs with ARKit, the tracker and the depth
sensor together; whether the undocumented gesture events do anything on macOS 27; whether the knock detector
separates real taps from real knocks; the editor and the canvas under a person's hands (nobody has seen
either screen); the object finder on a real desk under real light (it has seen painted ones); the two marks
with a real fingertip. A pencil's tip is not sensed at all: drawing is with a finger.
