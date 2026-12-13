# Air Control Lab (macOS)

Showpiece and test bench for Air Control: a live view of what the hand tracker sees, and demos driven by
hands (pinch = click/grab, two pinching hands = scale/rotate/pan).

## Build and run

    ./run.sh                         # xcodegen + Release build + launch (Replay of data/captures/air-flash)
    ./run.sh --screen object         # start on a given screen

`run.sh` signs the build with this Mac's own "Apple Development" certificate when the keychain has one
(`sign.sh`; no identity is stored in the repository). An ad-hoc signature is the hash of the code, which every
build changes: a permission given in System Settings (Accessibility, for the hand on the Mac) then stays
listed, switched on, for a build that no longer exists, and the build that asks is refused. If that has
happened: `tccutil reset Accessibility com.aircontrol.lab.aircontrollab`, and give it again.

Requires Xcode, xcodegen, macOS 14+. Ad-hoc signed, no team, no sandbox. Build output stays in `build/` (git-ignored).

## Hands from (sidebar)

- **Replay**: a take folder with `track.acrec` (+ optional `video.mp4`), played in real time by `captureTimeNs`,
  looping, with pause, 1x/0.5x/0.25x and scrubbing. The video is synced to the packet clock on the host clock
  (`setRate(_:time:atHostTime:)`, drift check at 4 Hz).
- **Mac camera**: built-in camera + `HandTracker` (models from `models/coreml`), mirrored like a mirror. Untested with a person.
- **iPhone**: UDP 47470, Bonjour `_aircontrol._udp`; hand packets, preview JPEGs, time probes (4 Hz pings, offset from the
  minimum-round-trip pong in a 10 s window). Test without a phone:

      build/Build/Products/Release/aclab-send --acrec ../../data/captures/air-flash/track.acrec \
          --start 120 --seconds 20 --clock-offset-ms 37.5 --latency-ms 10 --drop 0.01 --preview-fps 10

## Screens

Home · Live · Drag board · 3D object · Physics · Targets (Fitts-style test, JSON log) · Air paint · Particles · Water
(a fluid you put your hands in) · Instrument (height is pitch, a pinch plays) · Map · Reader · Controls.

**By hand, without the mouse** (since 2026-12-09, after the first long live session): the app starts on Home,
where every screen is a large round button: point at one and pinch. On any screen, turn a palm up for its menu;
the last entry is Home. A demo's own tools are `AirControls` bars (`Sources/AirUI`): buttons 78 pt across with a
sticky focus (taken 10 pt outside the edge, given up 38 pt out), pressed by a pinch that then belongs to the bar
and not to the demo, carried out when the pinch commits. The sidebar and the toolbars stay for the mouse.

**Controls** is the app's switches as the same large buttons, in two rows: Hand on Mac, Hand points, Pinch
scrolls, Pinch clicks, Fist: desktops, Dictate ("Hand on the Mac", below) and Sounds; then Window ("Screen as a
window") and the Feel panel's five comparisons. A switch that needs others turns them on with it (everything
the hand does on the Mac needs the hand on the Mac, scrolling and clicks need the new pinch rule, dictation
needs the clicks); the six of the real desktop are dim with Replay. Pointing at a switch, with a hand or the
mouse, shows under the rows what it does, in a sentence or two (`AppSwitch.detail`). With "Pinch clicks" on the screen gets no
hands and a pinch is a real click: the buttons take that click too. The same switches in the toolbar's panels are whole rows to
click, 46 pt tall (`RowSwitch`), because a checkbox is too small for a pointer a hand moves.

**Reader** is a document the hands scroll and mark. A pinch holds the page and the page goes up and down with
the hand's height above the phone (`LiftScroll`: the hand rises, the page rises; sliding the hand over the
desk scrolls nothing); let go
while moving it glides (0.96 per 1/60 s, research digest) and the ends give and spring back; two hands zoom
(0.6 to 3 times the fitted width). Tools on the left: Scroll, Pen, Highlight, Note, Undo; Previous, Next and
Done on the right. A Note puts a pin where you pinch and writes what you say, recognised on this Mac only; it
ends after 1.5 s of silence, on Done, or on the next pinch. It opens on this project's own documents (built at
launch); Open… takes a PDF. Not tried by anybody yet: the microphone and its permission prompts, a real PDF,
and ink, notes and zoom with live hands (the script checks them: self-check "reader", 12 cases).

**Map** is preloaded. The map view is made when the app starts and waits in the window behind the other
screens, showing San Francisco; the places the buttons fly to are fetched off screen in the background
(48 snapshots: every place at five spans, as map and as satellite, flat and tilted). Measured (ledger A-4):
opening the screen for the first time held the main thread 142 ms before, and a place never shown takes
1.4 to 2.4 s to draw against 0.15 to 0.35 s after a snapshot of it. `AIRCONTROL_MAP=nowarm` turns the
fetching off. The map never asks where you are; the places are a fixed list.

**Every screen is shown once at launch**, under the same cover, a tenth of a second each, once the 3D scenes'
warm-up is done (about 2 s after launch; the first frames meanwhile are late), so a hand's first opening of a
screen does not pay for what the process loads once. Screens change on the next frame, with no cross-fade.
Measured (ledger A-5): the worst late frame on a first opening went from 31 to 64 ms (medians per screen) to 17
to 54 ms; what is left is the screen being built again, which every opening pays.

Every demo shows the pointers and a "SENSOR" inset. Toolbar: mouse fallback (mouse = cursor, button = pinch,
Option-drag = mirrored second hand) and the image-to-screen mapping (flip x/y, swap, active area), which lives
only in `ImageMapping` (`Sources/Core/Input.swift`). Shortcuts: Cmd-1…9 the first nine screens, Space play/pause, R reset,
arrow keys switch the 3D object.

Since 2026-12-08 (ledger P-1, K-1, T-1, A-2; checked on replayed takes and by `--selftest`, not yet with a live
hand):
- **Reset** on every screen: the button, the R key, or the palm-up menu.
- **Palm-up menu**: turn a hand palm up and a ring of commands opens where it is, and stays there. Turn the
  hand back and choose as anywhere else: point at a command (the whole slice of the ring is the command; a
  tick when the focus changes) and pinch. The middle of the ring is Close; Escape closes it too. Either hand
  chooses; a palm turned up again brings the ring to that hand; a pinch away from the ring is still the
  screen's. (Until 2026-12-09 it closed when the palm turned back, a command being chosen by resting on it and
  turning back: in the first live session that was hard to do.)
- **3D everywhere**: objects follow the hand in three axes (height above the phone from the apparent size of
  the palm); a throw leaves with the hand's velocity over the 150 ms before the fingers opened.
- **Feel** (toolbar › waveform icon): switches for reading the hand ahead, steadiness at rest, the pointer
  filter, the pinch rule, a height that ignores the palm's tilt (ledger T-3; on here because its template is
  this user's own hand, off by default in the engine) and sounds, to compare each with a live hand.
- **A pinch is three things**: it begins (grab and drag at once), it commits 150 ms later or when the fingers
  open (click, confirm and count on this: a fist closing never commits), it ends (by opening, or cancelled).
  The engine numbers every pinch and the demos are told each of the three once, in order (ledger R-5).
- **Fingers nobody sees hold nothing** (review 06): a pinch whose fingertips have been outside the camera's
  picture for 0.3 s ends, cancelled (what was held is let go where it is, nothing is clicked), and the hand has
  to be seen open before it pinches again. A pinch seen for less than 150 ms that comes back into view open
  was not a click.
- **The 3D scenes' resolution follows the GPU**: when a frame takes the GPU more than 70 % of the refresh
  interval for ten frames the scene is rendered a step smaller (never under half the display's pixels), and a
  step larger again after two seconds with room to spare.

## Hand on the Mac (experimental, off by default)

Toolbar › hand icon, or the top row of Controls. With a live source (Mac camera or iPhone) the hand acts on the
real desktop, in any app, by sending what a mouse, a trackpad and a keyboard would send (why this way, and what
was weighed against it: `docs/decisions/ADR-0002-mac-control-layer.md`). Needs Accessibility access (the system
asks). One switch puts the hand on the Mac; what it does there is a switch each:

| Switch | The hand does | The Mac gets |
|---|---|---|
| Hand points | moves, open | pointer moves. Off: the mouse or trackpad keeps the pointer and the hand only gestures where it is |
| Pinch scrolls | pinches, then rises or sinks | a trackpad's scroll (phases, points), up and down only: the hand goes up and the page goes up with it; let go while moving and it coasts (0.96 per 1/60 s) until it stops or the fingers touch again. Sliding the pinched hand over the desk scrolls nothing |
| Pinch clicks | pinches and lets go | a click where the pointer was before the fingers closed |
| | pinches, holds still 0.7 s, then moves | a drag (the left button held). Only while the hand points |
| Fist: desktops | closes into a fist, waits for it to rest, pulls, opens | pulled left: next desktop; right: the one before; up: Mission Control; down: the app's windows. The keys are the ones set on this Mac (System Settings › Keyboard › Keyboard Shortcuts › Mission Control), Control with an arrow where nothing was changed. Opened where it closed, or brought back first: nothing |

A small mark beside the pointer (`DeskHUD`) says what the Mac has understood: a ring that closes with the
fingers, an arc while a held pinch waits to become a drag, arrows while scrolling, a dot while the button is
held, the four ways while a fist holds the desktop.

It stops on Escape (in any app), when the hands start coming from another source or another phone, and, while
the hand points, when the mouse or trackpad moves the pointer (the pointer is somewhere this app did not send
it in the last quarter second). When the hand is lost it lets the button go and waits for a hand. Every way of
stopping lets a held button go first, quitting included. Nothing begins while a key was pressed in the last
0.4 s (hands that type are not gesturing). The status line and the log say what ended it.

A pinch goes to ONE place. A pinch that chooses an item of the palm-up menu is the menu's. While the hand
scrolls, clicks or pulls on the Mac, every other pinch is the desktop's and the demo on screen is given no hands
at all; with those three switches off, pinches are the demo's and the hand only moves the Mac's pointer.
Scrolling and clicking need the new pinch rule (Feel panel): nothing is scrolled or pressed before a pinch is
past being taken back as a fist closing, so both begin 150 ms after the fingers close. The mouse fallback is off
while a hand is on the Mac. Only the hand that came first acts; the other one's pinches go nowhere.

It goes on while this app's window is covered, hidden or minimised, which is where it is when another app is
being used: the screen's own display link steps the hands then (the window's stops), and the app asks not to be
napped (`FrameClock.keepAwake`). Measured with the app hidden for 4 s on a replay: 108 steps a second, against
52 from the timer that stood in before.

The distances and waits (a rise or fall of 10 % of the hand's height before a pinch scrolls, 60 points of
sliding before it is no click any more, 0.7 s before it drags, a fist at rest within 40 points for 0.25 s,
180 points of pull) were chosen on the four recorded takes, read as if their hands had been on a desktop
(ledger C-1 and C-2; the self-test's `desk` section lists every gesture of a take). The scroll's gain (about
70 points per centimetre at 25 cm) and its coasting are first values.

**It ran on a real desktop for the first time on 2026-12-09** (ledger C-2): the pointer, the scroll as it was
then (sliding), and the fist, in a session of four minutes; the system took every event. The scroll by height
that replaced it the same evening, the click and the drag have not been tried by anybody. Otherwise the events
are checked as AppKit reads them (self-test `deskEvents`), the grammar on scripted hands (`macPointer`) and on
the takes. A first session, in this order, each step on a window that does not matter:

    AIRCONTROL_POINTER_LOG=/tmp/pointer.jsonl <app> --source net

1. Hand on Mac + Pinch scrolls, **Hand points off**: the trackpad keeps the pointer; pinch and raise or lower
   the hand over a long page. Escape must stop it.
2. Hand points on: move the pointer with the hand, then take the trackpad: that must stop it too.
3. Fist: desktops. 4. Pinch clicks, last.

(the log is one JSON object per line: every post with its type, place and whether the system took it, every
scroll event and pull, every start and stop of hand control with its cause).

### Dictation into the text field you click in (experimental, off by default)

Hand popover › "Dictate into the text field I click in" (needs the hand to click on the Mac). After
a click of the hand in a text field of any app (asked through Accessibility; never a password field), the app
listens: what it hears shows in a bubble by the pointer and is written into the field once, when you have been
silent for 1.5 s, as the field's selected text (at the caret). Recognition is on this Mac only
(`SFSpeechRecognizer` with `requiresOnDeviceRecognition`): where the language has no on-device model it does not
start and says so. The first use asks for the microphone and for speech recognition. Nothing is written if you
click again, if the field lost the keyboard, if nothing is heard for 6 s, or when hand control stops. Apps that
do not let Accessibility set the selected text (some web and Electron boxes) get nothing, and the bubble says so.
Checked on a scripted desk and recogniser (`--selftest`, check `deskDictation`); never tried on a real desktop.

## Screen as a window (experimental, off by default)

Feel panel › "Screen as a window". The 3D object and Physics screens are drawn from where your head is, through an
off-axis frustum whose window is the 3D view on the screen (Physics: the room's open front face), so the room looks
like a box behind the glass. Head position from the built-in camera (Vision pupils; depth from an ASSUMED 63 mm
pupil distance and an ASSUMED 64° horizontal camera field of view, which macOS does not report). Code in
`Sources/Head/`. The maths and its SceneKit conventions are checked by `--selftest` (`checks.offAxis`); the
simulated head was checked on snapshots. **The camera path has never run with a person in front of it.**

## AirPods measurement (off by default)

Feel panel › "AirPods (measurement)". A measurement tool only: nothing in the app uses AirPods head motion. It
settles what the research could only report about `CMHeadphoneMotionManager` on this Mac: the sample rate, the
spacing and lateness of samples, the yaw drift, whether a nod or a shake can be told from ordinary movement, and
whether choosing the AirPods as the microphone stops the stream. Code in `Sources/Head/HeadphoneMotion.swift`.

The two-minute session:
1. Put the AirPods in. In System Settings › Sound › Input, choose the Mac's own microphone (with the AirPods as
   the input, macOS reportedly sends no head motion).
2. Feel panel › switch on "Measure AirPods head motion" (the first time, macOS asks for Motion & Fitness access).
3. Look at the middle of the screen and press "Mark: looking at the middle of the screen".
4. Nod three times, shake the head three times, look left and right.
5. Wait two minutes without touching your head, look at the middle of the screen again and mark again.
6. Switch it off.

Files: `data/airpods/<UTC time>.jsonl` (one line per sample: host time, sample timestamp, quaternion, rotation
rate, user acceleration, gravity, which bud; one per connect, disconnect, mark, nod and shake) and
`<UTC time>-summary.json` beside it (rate, interval and arrival-age statistics, marks and their drift, nod and
shake counts, the input device at the start). `data/**` is git-ignored: head motion stays on this Mac.

The panel shows the arrival age "if the clocks agree": it assumes the sample timestamp is on the same clock as
`systemUptime`, which is not verified. The nod/shake thresholds are guesses until this session measures them, and
which rotation-rate axis is the nod axis is ASSUMED (x nod, z turn). It never starts in an automated run; the
detector, statistics and drift arithmetic are checked by `--selftest` (`checks.headphones`). **It has never run
with AirPods.**

## Desk: Surface Mode (first run with a phone on 2026-12-09: ledger S-2; most of it is still untried by a hand)

A phone on a stand looks down at the desk, and the desk becomes an interface the person programs: "trigger +
physical target + conditions = action". Design and limits: `docs/decisions/ADR-0003-surface-mode.md`; what
exists and what its checks prove: ledger S-1.

On the phone: `apps/ACProbe/surface.sh` (ARKit: it finds the desk as a plane, knows where the camera is, and
reads the depth sensor at each landmark of the hand; it sends one "ACS1" datagram per picture). On the Mac:
choose **iPhone** as the hands' source (the same listener receives both kinds of phone) and open **Desk**.
For the [Stage demo](../../docs/demo-script.md), run `tools/install-stage.sh` from the repo root, then `AIRCONTROL_NO_RECORD=1 apps/AirControlLab/run.sh --source net --screen surface --workspace Stage`.

* **It works when you touch the desk.** "Desk is ON" at the top is the one switch: on, a touch on the bare desk
  moves the pointer (the whole desk is a trackpad, under every control; Sensing › "The bare desk is a trackpad"
  turns that off) and the controls on the desk do what they say; off, everything is only shown. An automated
  run never carries anything out.
* **Aiming the phone needs no angle.** Prop it anywhere that sees the desk. Until it has found the desk, the
  screen shows the phone's own picture and says what is missing ("Tilt the phone down": the desk should fill
  most of the picture); Sensing › "Show what the phone sees" brings that picture back. The desk is found by
  the depth sensor (the level surface it sees most of); the phone's height and angle are worked out from it.
  Where you sit is read from the way your hand points, unless you say (Sensing › I sit).
* **The strip at the top** says what the phone sees (desk found, how high the phone is, how far down it looks,
  whether it has a depth sensor). **Sensing** holds where you sit, laying the desk's frame under the phone
  again, the desk's two marks (below), "my hand is flat on the desk" (where fingers rest), "the desk is empty
  now" (what counts as a thing is what differs from the empty desk), and the switch for zoom and rotate as a
  trackpad sends them (undocumented events: off unless you turn it on). **Listen for knocks** starts this
  Mac's microphone, and only that button does.
* **If the phone gets moved.** Regions are kept relative to the phone. Put two dots of tape on the desk; with
  the regions where you want them choose "Set the desk's two marks" and touch one, then the other. After the
  phone was moved: "find the desk again by its marks", and touch them in the same order. The same after the
  phone's app was started again somewhere else than where the marks were set (a new run places its camera in
  a world of its own, so the frame is laid under the phone again).
* **One phone looks at the desk at a time.** A second phone that starts sending its desk while the first is
  still sending is ignored (the Actions list says so); it takes over once the first has been quiet for two
  seconds.
* **If the phone goes quiet** for half a second (the network, the phone locking), whatever its fingers were
  holding is let go (a dragged window is dropped, not carried on), and nothing is clicked.
* **Numbers, for measuring** (Sensing › "Show each fingertip's numbers", off by default): each fingertip as the
  app has it: touching or not, where on the desk (cm from the point under the phone), how high above it (mm;
  a dash when the depth gave none), and the heights at which a finger counts as touching and as lifted.
* **Desk** is the editor: the desk from above; draw a region (trackpad, button, slider, pad, canvas), select
  it, and say what it does. With nothing on it yet, **Lay out a starter desk** puts a button (a tap
  plays or pauses, a double knock opens Mission Control), a volume slider and a canvas next to your hand if it
  is on the desk (else within 40 cm of the phone): move and change them as you like. A knock is heard only
  while "Listen for knocks" is on: the button turns orange when something waits for one. A thing put on the desk appears on it with its outline; name it and it becomes a
  control (tapped, turned, slid, put down, taken away), and regions can travel with it.
* **Drawing.** A finger on a canvas region draws, and the drawing shows where it is made, on the desk's map;
  **Canvas** is the same picture large, with its tools (a pencil's tip is not sensed).
* **Actions** lists what the desk did (or, with the desk off, what it would have done). "Only shown / Carried
  out" there is the same switch as "Desk is ON".
* **What may run.** Anything that runs code (a shortcut, a script, a shell command, a link that is not a web
  page, text with a line break) is refused until you allow that one mapping after reading exactly what it
  runs; the permission is kept on this Mac and an edit voids it. A workspace from a file this Mac has not
  seen does nothing until you accept it. Words written on a piece of paper on the desk are shown, never run.
* A session with the phone is kept in `data/captures/surface-<date>-<time>/surface.acsrec` (git-ignored: it
  shows your hands and your desk). To work through one again off line, with the numbers the contact decision
  uses or with others: `cd swift/ACTrackingCore && swift run -c release acsurface-dump <surface.acsrec>
  [--csv touches.csv] [--rest 0.012] [--down 0.005] [--up 0.013]`. It prints how often there was a desk and a
  depth, how high each fingertip was (centiles, and how often it had no height), and the landings and lifts
  those numbers give; the CSV has every fingertip of every picture. It reads packets exactly as the app does.
* The Mac side without a phone, from the socket on: `swift/ACTrackingCore/.build/release/acwire-send
  <surface.acsrec> --host 127.0.0.1 [--loop]` sends a kept session again as the phone sent it. For a copy of
  the app beside the one in use: start it with `AIRCONTROL_PORT=47481 AIRCONTROL_NO_RECORD=1` (it listens
  there and is not announced to phones) and add `--port 47481` to the sender.

Not there yet: reading handwriting on a thing (the pictures the phone sends are too coarse); a pencil's tip;
a stand-in source for trying the trackpad without a phone.

## iPhone source and Local Network access

macOS only lets this app be found and reached by the phone after "Local Network" access is allowed for it
(the system asks on first use; later under System Settings › Privacy & Security › Local Network). Until then
the status line says the service is not visible. Loopback tests (`acwire-send --host 127.0.0.1`) work regardless.

### Live sessions are kept

Every stream from the phone is written to `data/captures/live-<date>-<time>/` (git-ignored, like every take) so
a session that felt wrong can be looked at afterwards: `track.acrec` (every hand packet received, in arrival
order: the folder opens in Replay and in `--selftest`), `arrivals.bin` (when each packet arrived: one
little-endian UInt64 of host nanoseconds per packet) and `previews/` (at most two preview pictures a second, named
by milliseconds since the first packet; none if the phone streams with `preview=0`). The ten most recent `live-`
folders are kept: rename one to keep it for good. `AIRCONTROL_NO_RECORD=1` turns this off.

## Automation

    --repo <dir>  --source replay[:<folder>]|camera|net
    --screen live|board|object|physics|targets|paint|particles|water|instrument|surface
    --workspace <name>                                         # open a saved Desk workspace (defaults to the last saved or opened)
    --speed 1|0.5|0.25  --seek <s>  --mouse
    --snapshot <png> --after <s> [--stats <json>] [--quit]     # own window via ScreenCaptureKit (no permission needed)
    --then <screen>@<seconds>                                  # with --snapshot: switch screens during the run (may repeat)
    --selftest <track.acrec>                                   # headless: engine + demo logic, JSON summary; exit 0 only
                                                               # if every check passes and the pointers say, event by
                                                               # event, what a second engine reports
    --head-sim x,y,z | sweep                                   # "screen as a window" with a simulated head (no camera)
    AIRCONTROL_DEBUG=1                                         # on stderr: replay clock and feeder; every late frame and
                                                               # where a slow one went (drawable, scene, GPU, resolution)
    AIRCONTROL_REPO=<dir>                                      # repository root (else found from the app location)
    AIRCONTROL_PORT=<n>                                        # listen there, unannounced: a copy beside the app in use
    AIRCONTROL_STARTER=1                                       # Desk: lay the starter desk as soon as a desk is in view
    AIRCONTROL_POINTER_LOG=<file>                              # everything the hand posts to the Mac, sees and concludes,
                                                               # one JSON object per line (see "Hand on the Mac")
    AIRCONTROL_DESK_TRACE=<csv>                                # with --selftest: every hand of every frame as the desk
                                                               # driver gets it (what its distances are chosen from)
    AIRCONTROL_COVER_AT=<s>[,<s>]                              # with --snapshot: hide the app at the first time, show it
                                                               # at the second, and log the clock's counts at both
    AIRCONTROL_HUD_SHEET=<png>                                 # draw every state of the mark beside the pointer, and exit

## Known issues

- Swift-concurrency hops to the main actor misbehaved in this toolchain/OS (`MainActor.assumeIsolated` crashed,
  `Task.sleep` continuations never resumed on the main actor), so the app uses GCD for every main-thread hop.
- An occluded window gets no display-rate redraws; the demo logic keeps ticking on a 60 Hz timer.
- The self-test's `water` check times its frames with the wall clock ("the frame path waited": a tick of 4 ms
  or more). On a busy Mac another process can stretch a tick that waited for nothing: it failed so twice on
  2026-12-09 while other builds were running. Since then the sequence it times (drawables, the drawable helper
  stalled, drawables again) runs up to three times and the best pass is judged (`worstTickMsPerPass` in its
  output lists them all): a wait built into the path comes back on every pass, a busy machine's stretch does
  not. What it can no longer catch is a wait that happens on some passes only (a lock taken now and then).
