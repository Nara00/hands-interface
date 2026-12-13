# ADR-0002 — Air Control as a control layer for the Mac: the gestures, how they reach macOS, and what AirPods add

* **Status** Accepted as the working design, 2026-12-09. First slice built and checked on recordings
  (ledger C-1). **Nothing in it has been tried on a real desktop or with a live hand.**
* **Decider** Principal engineer (Claude Fable 5.2), on the owner's question of the same day: what the
  gestures are, how this fits into macOS, and whether AirPods add anything.
* **Evidence** Desk research `docs/research/results/` ("Driving All of macOS From the Air", "Design
  Playbook", "AirPods in Air Control", digest in `DIGEST.md`: none of it measured here); the four recorded
  takes read as a desktop would have received them (ledger C-1); the event checks in the app's self-test.

## D1. What it is: a third input device that speaks the trackpad's language

Air Control does not replace the mouse or the keyboard, and it does not ask apps to learn anything. macOS
already has a complete vocabulary for a hand on a surface, and every app understands it: pointer, click, drag,
scroll with phases and momentum, zoom, rotate, swipe between pages, switch desktop, Mission Control. The layer
turns what a hand does in the air into exactly those events. Whatever works with a trackpad works with a hand,
with no integration per app.

Weighed against it:

| Alternative | Why not (now) |
|---|---|
| A pointer first, the hand as an air mouse | The weakest product by the research (mid-air pointing about 2.7 bits/s against about 4.2 for a mouse, three times the errors; it is what Leap Motion died on). Kept, as one switch among several, not as the centre. |
| Our own overlay interface over the desktop (a launcher, our own windows) | Invents a second desktop nobody asked for. The palm-up menu stays as the one thing that is ours. |
| Per-app protocols (MIDI, OSC, AppleScript, plug-ins) | Right for showpieces (an instrument, a 3D tool), wrong as the base: each covers one app. Later, per demo. |
| A virtual HID touch screen (macOS 27 direct touch) | Would be the truest form. Needs an entitlement Apple is reported to grant for development signing only; undocumented. A research branch, not the base. |
| Accessibility actions (press the button under the pointer without events) | Useful additions later (move the window under the hand); as a base they bypass what apps expect from input. |

## D2. The grammar: a touch screen's, by the size of what the hand does

Everybody already knows it from a phone, and it needs only what the tracker gives reliably (palm position,
thumb-index pinch with its commit, fist, palm up, two hands).

| The hand | Means | macOS receives | Built |
|---|---|---|---|
| open, moving | point (optional: the mouse can keep the pointer) | pointer moves | yes |
| quick pinch | click | left button down and up, where the pointer was before the fingers closed | yes |
| pinch, then rise or sink | scroll | trackpad scroll: phases, points, up and down only (the hand rises, the page rises); momentum made by us on release. Until 2026-12-09 it was "pinch and move", over the desk and either way: the first person to try it asked for up and down in the air (ledger C-2) | yes |
| pinch, hold still 0.7 s, move | drag | left button held, dragged, released | yes |
| fist at rest, pull, open | the desktop itself | next / previous desktop, Mission Control, app windows: the keys set on this Mac | yes |
| palm up | Air Control's own menu | nothing: it is ours (commands, the way out) | exists in the app; not yet over the desktop |
| two hands pinched, apart or together, turning | zoom, rotate | magnify and rotate gesture events (private, broke on macOS 27) with Command-plus/minus as the fallback | no |
| other hand pinches while one points | secondary click | right button | no (open) |

The rule that orders it: **fingers act on content, the whole hand acts on the workspace, the palm turned up
talks to Air Control.** A pinch is told apart by what happens after the fingers close, not by a different pose
for each meaning: a hand seen from below cannot show many poses reliably, and people do not remember them.

Three things make it usable rather than a demo:

1. **The clutch is the place.** The phone sees the hand only above itself. Hands on the keyboard are out of
   it; nothing begins while a key was pressed a moment ago; Escape stops everything; the trackpad takes the
   pointer back by being touched.
2. **The mouse may keep the pointer.** With "Hand points" off the hand never moves the pointer: it scrolls,
   clicks and pulls where the pointer already is, as a trackpad's gestures do. This is the safest first use
   and probably the best one: the precise device points, the hand does the large movements.
3. **The Mac says what it understood.** The system cursor cannot be changed from outside the front app, so a
   small mark beside it (`DeskHUD`) shows the fingers closing, the wait before a drag, scroll, drag, and the
   four ways of the fist.

## D3. How it reaches macOS

| Capability | Mechanism | Permission | Risk |
|---|---|---|---|
| Pointer, click, drag | `CGEvent` posted at the HID tap, one per display frame | Accessibility (posting) | low; public API. Reported, not seen here: macOS 27.3 betas move the grant and drop events silently |
| Scroll | `CGEvent` scroll with continuous, finger-phase and momentum-phase fields; momentum generated here | same | low to medium |
| Desktops, Mission Control | the person's own shortcuts (read from `com.apple.symbolichotkeys`), posted as keys | same | low; nil when the person switched a shortcut off |
| Zoom, rotate | private gesture events with an attached HID event on macOS 27 | same | high: breaks with OS releases. Behind a fallback when built |
| Move the window under the hand | Accessibility (`AXPosition`) | Accessibility | medium (Chromium stalls, immovable windows). Later |
| Dictation into a field | Accessibility selected-text; on-device speech | Accessibility, microphone, speech | exists (`DeskDictation`), untried |

Consequences accepted: the app cannot be sandboxed or go through the Mac App Store (posting events and
Accessibility are refused there by the research's reading); it is a Developer ID app. It must keep running
while it is not in front: the hands are stepped from the screen's display link when the window's stops, and
the app asks not to be napped (measured: 108 steps a second hidden, 52 before).

Shape still owed: today the layer lives inside the lab app. As a product it is a menu-bar agent with no
window, the lab being its test bench. Not started; nothing in the driver depends on the window.

## D4. AirPods: not on the path of control; two side uses worth one measurement

What they give on a Mac is head **orientation** only, reportedly 25 to 50 times a second, with a yaw that
drifts, and sound that arrives about 126 ms late (none measured here; the tool is in the app, "AirPods
measurement").

| Use | Verdict |
|---|---|
| Looking at a window to choose it | No. They carry no eye data and no position; on one laptop screen the eyes move, not the head. Only "which display" on a two-display desk could work. |
| The screen as a window | No by themselves (it needs where the eyes are: the Mac's camera does that, and exists). At most they could smooth the camera between its frames. Small gain. |
| Sound that confirms a click | No. 126 ms is far too late; worse, with AirPods in, every click sound the app makes is late. Continuous sound (a tone that follows the hand) would survive the delay. |
| Microphone for dictation | No. As the Mac's microphone they are reported to stop sending head motion and to drop to call quality; the Mac's own microphones are a desk's width away. |
| A nod for yes, a shake for no | Maybe. Hands-free confirm and cancel while the hands hold something. Cheap, and decided by one measurement. |

Decision: nothing in the control layer depends on AirPods. One two-minute session with the measurement tool
settles the rate, the drift and whether nods are seen; only then is the nod worth building.

## Not decided

* The scroll's gain and coasting, and every distance and wait, by feel: they were chosen on recordings of
  hands that were not scrolling anything.
* Secondary click; zoom and rotate; windows moved by hand; the palm-up menu over the desktop.
* Which hand acts when there are two (today: the first to appear).
* The menu-bar agent.
