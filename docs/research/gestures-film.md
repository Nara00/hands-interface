# Gestures from films, and how Air Control could do each one for real

A catalogue of the hand gestures that drive holographic and gestural interfaces in films, written for the
hackathon pitch and demo ("widening the interface between people and machines with gestures"). Each entry
says what the film shows, what the hand does, whether our tracker can see it, and what it could do on a Mac
today. Scene descriptions are in our own words; the links are to making-of articles and analyses, not to
footage.

Status: research note, 2026-12-13. **Nothing here was tried with a hand or the phone.** "Exists" below means
the code is in the repository, not that it was checked live for this note.

## What we have to work with

**The tracker** (`swift/ACTrackingCore/Sources/ACInteraction/HandInteraction.swift`): 21 landmarks per hand,
up to two hands. Per hand it reports a palm-centre pointer, the pinch (thumb tip to index tip: began, held,
ended, with a press point and a drag point), the finger aperture, how many outer fingers are extended, a fist
(`isFist`), handedness, the hand's size in the image (a distance proxy), a coarse position and velocity in
metres, and on release the palm's velocity over the last 150 ms (`releaseVelocity`, made for throws). With two
hands pinching it gives their midpoint, distance and angle (`TwoHandGesture`: scale, rotate, pan).

**Air mode**: the phone lies flat and looks up at hands 20 to 50 cm above it. It sees palms from below, so
pinches, fists, open hands and motion across the image are clear; depth (towards and away from the phone) is
coarse but usable (Reader already scrolls by the hand's height).

**Desk mode**: a propped-up phone looks at the desk. What it recognises today is contacts on the desk
(`ACSurface/Trackpad.swift`): one finger moves the pointer and taps to click; two fingers scroll, spread to
zoom, turn to rotate; three or four fingers swipe or tap; knocks by place; paper and objects as controls.
Hands in the air above the desk are seen from the side, but nothing turns that into gestures yet.

**Existing demos** in the Mac app that already behave like film interfaces:
`Demos/SceneDemos.swift` (3D object gallery: pinch grabs an object, it follows the hand on three axes,
turning the hand turns it, two pinching hands scale and roll it, and on release it keeps drifting and
spinning), `Demos/BoardDemo.swift` (cards: grab, drag, drop with inertia, two-hand scale and rotate),
`Map/MapDemo.swift` (grab the map and let it glide), `Reader/ReaderDemo.swift` (lift to scroll, two-hand zoom).

**Mac actions** (`apps/AirControlLab/Sources/Surface/ActionDispatcher.swift`, kinds from
`ACSurface/Actions.swift`): keys and key combos, typing, clicks, launching an app, opening a URL, media keys
(play/pause, next, previous), system actions (Mission Control, App Exposé, Show Desktop, Launchpad, next or
previous Space, Spotlight, lock screen, screenshot), volume and brightness steps, workspace switch, sound, the
canvas tools. Continuous drives: pointer, scroll, zoom, rotation, volume, brightness, and a pair of keys
repeated with motion (`Drive.keys`, for scrubbing). Shortcuts, AppleScript and shell need the person's
per-mapping authorisation (`SurfaceTrust`); nothing below needs them.

Legend for "Tracker": **Air**, **Desk**, **Both**, **Neither**. "New code" means a small recogniser on top of
what the tracker already reports; nothing here needs a new model.

---

## 1. Iron Man films: the holographic workshop

Sources for this section: the making-of of the Iron Man 2 interfaces
([Gizmodo](https://gizmodo.com/the-making-of-tony-starks-incredible-interfaces-5578966)), Prologue's
workshop holograms ([Motionographer](https://motionographer.com/features/prologue-iron-man-2)), Perception's
interface work for Iron Man 2 ([Perception](https://www.experienceperception.com/iron-man-2.html)), a UX
reading of the first film ([UXmatters](https://www.uxmatters.com/mt/archives/2013/02/the-user-experience-of-iron-man.php)),
and Cantina Creative's 3D work for Iron Man 3 ([Creative Bloq](https://www.creativebloq.com/3d/cinema-4d-secrets-iron-mans-interface-61515419)).

### 1.1 Explode a model into its parts
- **Scene**: in his basement workshop, the inventor studies a floating wireframe of his suit, then pulls it
  apart so every piece hangs in the air around the core, an exploded view he can walk into.
- **Hand motion**: two hands, held close together as if around the object, then pulled apart quickly;
  reversing the motion brings the pieces back.
- **Source**: [Gizmodo, making of the Iron Man 2 interfaces](https://gizmodo.com/the-making-of-tony-starks-incredible-interfaces-5578966)
- **Tracker**: **Air** (new code). With both hands pinching, `TwoHandGesture.distance` growing fast is the
  gesture; open hands would need the same measure on palm centres. **Desk**: a two-finger spread on the desk
  is already `magnify`, but it reads as zoom, not explode.
- **Mapping**: two hands pulled apart → `Action.system(.missionControl)` (every window flies apart, the Mac's
  own exploded view); pushed back together → the same action again to close it, or `.showDesktop`. In the 3D
  gallery, the natural version is an exploded view of a multi-part object (new code in `SceneDemos.swift`).

### 1.2 Grab a piece and throw it in the bin
- **Scene**: a part or design he does not want is plucked out of the hologram and tossed across the room into
  a holographic waste bin, like a ball into a basket.
- **Hand motion**: one hand closes on the object (pinch or grab), moves with it, and opens mid-swing so it
  flies off in the direction of the swing.
- **Source**: [UXmatters, the user experience of Iron Man](https://www.uxmatters.com/mt/archives/2013/02/the-user-experience-of-iron-man.php)
- **Tracker**: **Air**. Pinch began → held → ended, and `releaseVelocity` is exactly the throw. **Desk**:
  only as a fast one-finger flick on the desk; the air swing above the desk is not recognised.
- **Mapping**: pinch on a window (Hand on the Mac), release while moving fast towards a screen edge →
  `Action.key(⌘W)` to close it, with `Action.sound` for the thud. In the 3D gallery the release already lets
  the object fly; a bin target at one side is new code.

### 1.3 Crumple it up
- **Scene**: in the first film's workshop he closes his hand around part of a hologram as if crushing paper,
  then discards it.
- **Hand motion**: one hand, from open or pinched to a full fist, held for a beat.
- **Source**: [UXmatters](https://www.uxmatters.com/mt/archives/2013/02/the-user-experience-of-iron-man.php)
- **Tracker**: **Air**. `isFist` is reported; careful: under pinch rule 2 a pinch that turns into a fist in the
  first moments is taken back as a fist (`cancelledAsFist`), so "crumple" must be pinch held, then fist.
  **Desk**: **Neither** in practice (a fist on the desk is not a contact pattern we read).
- **Mapping**: fist over the frontmost window → `Action.key(⌘W)`; in Finder, `⌘⌫` (move to Trash, which can be
  undone). Do not map it to anything that cannot be undone.

### 1.4 Spin a model
- **Scene**: a floating object (the suit, a gauntlet) is set turning with a flick of the fingers and keeps
  spinning while he looks at it from all sides.
- **Hand motion**: one hand, a sideways flick near the object's edge; or grab, twist the wrist, let go.
- **Source**: [Motionographer, Prologue's Iron Man 2 work](https://motionographer.com/features/prologue-iron-man-2)
- **Tracker**: **Air**, and it **exists**: the 3D gallery turns the held object with the hand's heading and
  keeps it spinning after release. **Desk**: two fingers turning → `rotate` (exists).
- **Mapping**: 3D gallery as is. On the Mac: `Drive.rotation` (rotates photos and maps; rests on undocumented
  gesture events, built only when `allowUndocumentedEvents` allows).

### 1.5 Pinch-zoom with two hands
- **Scene**: he pulls a small detail of a hologram larger with both hands to read it, and pushes it smaller.
- **Hand motion**: two hands pinching, moved apart to enlarge and together to shrink; the midpoint stays put.
- **Source**: [Gizmodo](https://gizmodo.com/the-making-of-tony-starks-incredible-interfaces-5578966)
- **Tracker**: **Both**. Air: `TwoHandGesture.distance` (exists; Reader zooms about the midpoint). Desk: two
  fingers spreading → `magnify` (exists).
- **Mapping**: `Drive.zoom` (Command-plus/minus fallback, or the trackpad's smooth zoom where allowed).

### 1.6 Lift a model out of the table and grow it around you
- **Scene**: in the second film he lifts a small architectural model of an old expo out of a projection,
  then enlarges it until it fills the room and he stands inside it, searching for a hidden shape.
- **Hand motion**: both hands scoop under the object and lift; then arms spread wide to enlarge.
- **Source**: [Perception, Iron Man 2](https://www.experienceperception.com/iron-man-2.html)
- **Tracker**: **Air**. Lifting is the hand's height above the phone (coarse depth, already used by Reader's
  lift scroll); spreading is 1.5. **Desk**: **Neither** (it happens in the air).
- **Mapping**: pinch and lift → `Drive.zoom` by height; in the 3D gallery, pinch and raise to bring the object
  towards the viewer (it follows the hand on three axes already).

### 1.7 Combine two elements
- **Scene**: in a scene cut from the second film, he takes two elements from a floating periodic table and
  pushes them together to make something new.
- **Hand motion**: each hand pinches one item; the hands move together until the items touch.
- **Source**: [Perception, Iron Man 2](https://www.experienceperception.com/iron-man-2.html) (the cut
  periodic-table test)
- **Tracker**: **Air** (new code): both hands pinching and `TwoHandGesture.distance` falling below a small
  value. **Desk**: dragging one item onto another with one finger.
- **Mapping**: Board demo: drop one card onto another to group them (new code). On the Mac: two hands
  together → close Mission Control (pairs with 1.1).

### 1.8 Fling content from one display to another
- **Scene**: in the second film, content on a small glass device is flicked onto a larger glass table or
  wall display, where it lands and opens up.
- **Hand motion**: one hand, a short push or flick in the direction of the target screen.
- **Source**: [Gizmodo](https://gizmodo.com/the-making-of-tony-starks-incredible-interfaces-5578966)
- **Tracker**: **Air** (pinch, move, release with `releaseVelocity`). **Desk**: three or four fingers
  swiping (exists).
- **Mapping**: throw left or right → `Action.system(.nextSpace)` / `.previousSpace`; on the desk, the
  four-finger swipe does the same as a real trackpad. Moving a window to another display has no action yet.

---

## 2. Minority Report: the precrime wall

Sources: the interface's designer, John Underkoffler, and how it grew out of MIT and into Oblong
([MIT News](https://news.mit.edu/2014/startup-oblong-industries-gesture-control-interface-0905)); a design
reading of its gesture vocabulary ([Smashing Magazine, Chris Noessel](https://www.smashingmagazine.com/2013/03/sci-fi-interaction-designers-gestural-interfaces/));
and the gesture-technology history from Minority Report to Iron Man
([MPA](https://www.motionpictures.org/2013/05/from-minority-report-to-iron-man-the-genesis-of-gesture-technology/)).
In the film the detective wears gloves with lit fingertips and stands before a curved glass wall of video,
conducting it with both arms, often to music.

### 2.1 Raise the hands to wake the wall
- **Scene**: before working he lifts both hands, palms out; the wall responds and is ready.
- **Hand motion**: two open hands raised and held still for a moment.
- **Source**: [Smashing Magazine](https://www.smashingmagazine.com/2013/03/sci-fi-interaction-designers-gestural-interfaces/)
- **Tracker**: **Air** (new code): two hands seen, both open (all fingers extended), little motion.
  **Desk**: **Neither** as such; a two-hand tap or a knock is the desk's equivalent.
- **Mapping**: start a session: `Action.workspace` switch to the demo workspace plus `Action.sound`. A good
  "arming" gesture, so that other gestures do nothing until it is made.

### 2.2 Scrub through time
- **Scene**: he moves through a recorded vision by sliding a hand sideways; the footage runs forwards and
  backwards under his hand.
- **Hand motion**: one hand, flat or pinched, moved left and right; speed controls the rate.
- **Source**: [Smashing Magazine](https://www.smashingmagazine.com/2013/03/sci-fi-interaction-designers-gestural-interfaces/)
- **Tracker**: **Both**. Air: pinch and drag horizontally. Desk: one finger sliding along a strip region.
- **Mapping**: `Drive.keys(forward: →, back: ←, per: …)`: arrow keys scrub QuickTime, YouTube and most
  players. On the desk this is a drawn strip mapped to that drive.

### 2.3 Grab a clip and move it aside
- **Scene**: he picks an image out of the stream and moves it to another part of the wall to keep it.
- **Hand motion**: one hand closes on the item, moves, opens to drop.
- **Source**: [MIT News](https://news.mit.edu/2014/startup-oblong-industries-gesture-control-interface-0905)
- **Tracker**: **Both**. Air: pinch drag (the core Air interaction). Desk: tap then touch and move (drag).
- **Mapping**: a real mouse drag through Hand on the Mac (button held while pinched); the Board demo's cards.

### 2.4 Sweep it away
- **Scene**: an image he does not need is pushed off the side of the wall with the back of the hand.
- **Hand motion**: one open hand, a fast sideways sweep, no grab.
- **Source**: [Smashing Magazine](https://www.smashingmagazine.com/2013/03/sci-fi-interaction-designers-gestural-interfaces/)
- **Tracker**: **Air** (new code): open hand, palm velocity above a threshold, no pinch. Risky: an ordinary
  hand movement looks similar; needs the arming gesture (2.1) or a minimum speed. **Desk**: four-finger
  swipe (exists).
- **Mapping**: `Action.key(⌘H)` (hide the app) or `⌘W`.

### 2.5 Frame and zoom with two hands
- **Scene**: he frames a region with both hands and spreads them to enlarge a detail, such as a face.
- **Hand motion**: two hands apart, moved further apart (zoom in) or closer (zoom out).
- **Source**: [MPA](https://www.motionpictures.org/2013/05/from-minority-report-to-iron-man-the-genesis-of-gesture-technology/)
- **Tracker**: **Both**, as 1.5.
- **Mapping**: `Drive.zoom`.

### 2.6 Rotate with two hands
- **Scene**: he turns a view by moving his hands around an imaginary wheel.
- **Hand motion**: two hands, one up and one down, rotating about their midpoint.
- **Source**: [Smashing Magazine](https://www.smashingmagazine.com/2013/03/sci-fi-interaction-designers-gestural-interfaces/)
- **Tracker**: **Both**. Air: `TwoHandGesture.angle` while both pinch (exists in the gallery and Board).
  Desk: two fingers turning (exists).
- **Mapping**: `Drive.rotation`.

### 2.7 Palm up: stop
- **Scene**: a raised flat palm halts the playback.
- **Hand motion**: one open hand, fingers together, held still.
- **Source**: [Smashing Magazine](https://www.smashingmagazine.com/2013/03/sci-fi-interaction-designers-gestural-interfaces/)
- **Tracker**: **Air** (new code): all fingers extended, aperture wide, velocity near zero for about half a
  second. **Desk**: a flat hand laid on the desk could be a many-finger contact (untested).
- **Mapping**: `Action.media(.playPause)`. One of the most legible gestures on stage.

### 2.8 Point and select
- **Scene**: he points at an item on the wall to pick it from many.
- **Hand motion**: index finger extended towards the target, then a small closing motion.
- **Source**: [MIT News](https://news.mit.edu/2014/startup-oblong-industries-gesture-control-interface-0905)
- **Tracker**: **Both**. This is Air Control's pointer and pinch click; on the desk, one finger and a tap.
- **Mapping**: `Action.click(.left, count: 1)`; already how Hand on the Mac and Desk click.

A footnote the pitch can use: the film itself has a moment where a colleague offers a handshake mid-gesture and the
work is interrupted, an early on-screen hint that gesture systems need to know which hand is talking. Our
tracker's handedness and per-pinch serials are that answer.

---

## 3. Other references

### 3.1 Oblong g-speak and Mezzanine (real, from Minority Report)
- **What it is**: the design that Underkoffler sketched for the film became a working system, g-speak, and a
  product built on it, Mezzanine, for rooms where several people move content between screens by hand.
- **Signature gestures**: a pointing hand with the thumb as the trigger (point, drop the thumb to click); a
  flat open hand pushed towards or pulled away from the screen to zoom out and in through a stack of content
  ("pushback"); two hands to pan and scale.
- **Source**: [TechCrunch on g-speak](https://techcrunch.com/2008/11/17/oblongs-g-speak-spatial-operating-interface-brings-minority-report-ui-to-life),
  [MIT News](https://news.mit.edu/2014/startup-oblong-industries-gesture-control-interface-0905),
  [MIT Technology Review on why it was hard to spread](https://www.technologyreview.com/2011/04/22/195179/the-struggle-to-spread-the-minority-report-interface/)
- **Tracker**: thumb-trigger click: **Air** (new code: thumb tip against the side of the index, a cousin of
  our pinch; the landmarks are there). Pushback: **Air**, by hand height (coarse depth). **Desk**: neither.
- **Mapping**: thumb trigger → `Action.click`; pushback → `Drive.zoom` or `Action.system(.missionControl)`
  when pushed far. The pitch line: g-speak needed gloves, a room of cameras and a lab; we need a phone.

### 3.2 Black Panther: Shuri's lab
- **Scene**: the young engineer works at tables and handheld holograms; at one point she drives a real car in
  another city from her lab, steering a holographic stand-in with her hands.
- **Hand motion**: two hands on an imaginary wheel; hands on a table surface that becomes the controls.
- **Source**: [Perception, Black Panther](https://www.experienceperception.com/?p=112621) (Shuri's lab and
  its table interfaces)
- **Tracker**: **Desk** is the closest fit of anything here: the desk as a control table, regions as
  controls, a finger as a joystick. Two-hand steering in the air: **Air** with `TwoHandGesture.angle`.
- **Mapping**: a desk region as a joystick → `Drive.keys` (arrow keys) to drive a browser game; or the angle
  of two pinching hands → left and right keys. Pitch line: "the desk becomes the lab table".

### 3.3 The vocabulary that films converged on
- **What it is**: a designer's survey of gestural interfaces across science fiction found the same small set
  of gestures again and again: wave to activate, push to move, turn to rotate, swipe to dismiss, point or touch
  to select, pinch and spread to scale.
- **Source**: [Smashing Magazine, Chris Noessel](https://www.smashingmagazine.com/2013/03/sci-fi-interaction-designers-gestural-interfaces/)
- **Why it matters for us**: the audience already knows these gestures from films, so a demo that uses
  exactly this set needs no explanation. Every one of them is in this note with a mapping; the ones that
  already exist in the code are point, pinch to select, grab and move, turn, spread, and (on the desk) swipe.

---

## Summary table

| # | Gesture | Film | Tracker | Today | Mapping |
|---|---|---|---|---|---|
| 1.1 | Explode (hands apart) | Iron Man | Air | new code | Mission Control |
| 1.2 | Grab and throw away | Iron Man | Air | new code (release velocity exists) | ⌘W + sound |
| 1.3 | Crumple (fist) | Iron Man | Air | new code (`isFist` exists) | ⌘W / ⌘⌫ |
| 1.4 | Spin a model | Iron Man | Both | exists (gallery, desk rotate) | gallery / `Drive.rotation` |
| 1.5 | Two-hand pinch zoom | Iron Man | Both | exists | `Drive.zoom` |
| 1.6 | Lift and grow | Iron Man 2 | Air | partly (height used by Reader) | `Drive.zoom` by height |
| 1.7 | Combine two | Iron Man 2 (cut) | Air | new code | group cards / close Mission Control |
| 1.8 | Fling to another screen | Iron Man 2 | Both | desk swipe exists | next / previous Space |
| 2.1 | Raise hands to wake | Minority Report | Air | new code | workspace + sound |
| 2.2 | Scrub time | Minority Report | Both | drive exists | `Drive.keys` ←/→ |
| 2.3 | Grab and move | Minority Report | Both | exists | mouse drag |
| 2.4 | Sweep away | Minority Report | Air, Desk | desk swipe exists | ⌘H |
| 2.5 | Frame and zoom | Minority Report | Both | exists | `Drive.zoom` |
| 2.6 | Two-hand rotate | Minority Report | Both | exists | `Drive.rotation` |
| 2.7 | Palm: stop | Minority Report | Air | new code | play/pause |
| 2.8 | Point and select | Minority Report | Both | exists | click |
| 3.1 | Thumb trigger, pushback | g-speak | Air | new code | click, zoom |
| 3.2 | Desk as control table | Black Panther | Desk | exists (regions) | `Drive.keys`, actions |

## Best five for a demo

Ranked by how much it looks like the film for how little new code it needs.

1. **Grab, spin and throw a 3D object** (1.4, 1.2) in the 3D gallery, Air mode. Already exists. It feels like
   the film because the object keeps turning after the hand lets go: the audience sees physics, not a cursor.
2. **Explode the desktop** (1.1, 1.7): two pinching hands pulled apart open Mission Control, pushed together
   close it. Small recogniser on `TwoHandGesture.distance`. It feels like the film because every window flies
   apart with the hands, the Mac's own exploded view.
3. **Scrub a video on the bare desk** (2.2), Desk mode, the hackathon's focus. A drawn strip mapped to
   `Drive.keys` ←/→. It feels like Minority Report because the footage runs under the finger with no device
   on the desk at all.
4. **Two-hand zoom and rotate** (1.5, 2.6) on the map or a photo, in Air or on the desk. Exists. It feels like
   the film when both hands move at once and the content stays pinned between them.
5. **Crumple and toss** (1.3, 1.2): pinch a window, close the fist or throw it aside, and it closes with a
   sound. Small recogniser on `isFist` or `releaseVelocity`. It is the moment people quote from the workshop
   scenes; the sound sells it.
