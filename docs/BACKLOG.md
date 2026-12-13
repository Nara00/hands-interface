# Backlog

What is pending, sized for a five-hour hackathon. Take items from the top of your lane. When you start one,
put your name in **Who**; when it is done, move it to **Done** with one line on what was tried and how.

Sizes: **S** under 30 min · **M** about an hour · anything bigger has been cut down or left out.
**Phone**: needs the iPhone on the desk (one person at a time).

State of things as of 2026-12-10 (details: ledger S-2, ADR-0003 D9 and D10): the phone runs Surface Mode at
60 pictures a second, finds the desk by itself (no angle needed), sees a hand from above, and a touching
index fingertip reads 4 to 8 mm above the desk against 40 to 70 mm lifted. **Nobody has yet moved the
pointer, clicked, knocked or drawn with a hand on a real desk**: the screen was reworked after its first
user found it confusing, and the phone dropped before the new one could be tried.

## P0: the demo does not exist without these

| # | Item | Lane | Size | Phone | Who |
|---|---|---|---|---|---|
| 1 | **Trackpad on the bare desk, with a hand.** Desk is ON, index finger slides: does the pointer move, and the right way round (the seat is guessed from the hand; Sensing › I sit overrides)? Tap = click? Tune `TrackpadRecognizer.Tuning.pointerGain` against the MacBook's own trackpad. | Sensing | M | yes | |
| 2 | **Touch against hover.** Thresholds in use (rest 7 mm, down below 13, up above 20, in `SurfaceHub.swift`) come from one session. Hover the finger 5 to 10 mm up for ten seconds: no clicks? Five deliberate taps: five clicks? Adjust with `acsurface-dump --rest --down --up` on the kept session. | Sensing | M | yes | |
| 3 | **Phone keeps dropping.** Twice the launch ended with "connection was invalidated" and the phone fell back to Wi-Fi. Try: cable always in; a launch without `--console` in `surface.sh`; note how long a session survives. | Sensing | S | yes | |
| 4 | **Knocks by place.** "Listen for knocks", double knock on the starter desk's Knock button → Mission Control. The detector (`ACSurface/KnockDetector.swift`) has only heard synthetic sounds: record real knocks and taps with the Mac's mic, check they separate, tune. | Sensing | M | yes | |
| 5 | **The stage workspace.** One saved workspace with exactly what the demo shows (button, knock zone, slider, canvas, paper button), loaded at launch so the demo opens ready. Built in the editor and saved (Save; files go to `~/Library/Application Support/AirControlLab/workspaces/`). Today nothing reopens a workspace at launch: add that (the last one used, or a `--workspace <name>` launch option in `LaunchOptions.swift`), and check the copy in the repo for the stage machine. | Experience | S | no | |
| 6 | **Demo script.** A three-minute run: what is shown, in what order, what is said, what to do if a step fails. Rehearsed at 4:30. | Experience | S | no | |

## P1: the demo is better with these

| # | Item | Lane | Size | Phone | Who |
|---|---|---|---|---|---|
| 7 | **First-run clarity.** The first person to use the Desk screen did not understand how to make it do something. A short overlay or empty state that says: touch the desk = trackpad; draw a region, pick what it does; knocks need the microphone. Tooltips on every control. | Experience | M | no | |
| 8 | **Paper buttons.** A sheet of white paper on the dark desk: is it found (`ACSurfaceVision`, only tried on synthetic pictures), does it keep its number under a hand, can it be named and tapped as a control? | Sensing + Experience | M | yes | |
| 9 | **Drawing with colours.** Finger on the canvas region draws, and the drawing shows on the desk map. Colour by touching a coloured paper (`pickColour` action) or by a slider; check the strokes feel right at real speed. A pencil's tip is not sensed: draw with a finger. | Experience | M | final check only | |
| 10 | **Confirm the seat guess.** Sit behind, beside, facing the phone: does the pointer go the right way each time? | Sensing | S | yes | |
| 11 | **Volume slider** on the desk, with a hand: smooth, right direction, no jumps. | Experience | S | yes | |

## P2: only if everything above is done

- Two marks (Sensing › Set the desk's two marks): move the phone, find the desk again; untried with a hand.
- Zoom and rotate as real trackpad gestures (Sensing switch, undocumented events, never posted yet).
- Latency from touch to pointer (the phone's part is 40 to 55 ms; the rest is untimed).
- The second iPhone as a side view of the gap under a finger (planned, not built; one desk sender at a time
  today).
- Hand-on-Mac mode items still waiting for a live try: scroll by height, palm-up menu, captions.

## Do not promise on stage

Handwriting read off paper (pictures are 480 px wide), a pencil's tip, two phones at once, anything that runs
a script or shell command from the desk (it needs explicit per-mapping authorisation by design).

## Done

| # | What | How it was checked |
|---|---|---|
| 1 (part) | Desk cursor reviewed end to end by Codex (Astra): seats match their labels, taps do not walk the pointer, one hand owns it, discontinuities cancel instead of clicking. Live tuning panel (Desk › Tune cursor) for speed, touch heights and seat. | Package tests and app self-checks; untried with a hand on the phone. |
| 3 (part) | `surface.sh` launches once and polls a status file instead of following the console; the phone replaces a link with no Mac ping for 6 s. | Script cases with a fake `xcrun`; untried on the phone. |
| 5 | `--workspace <name>`, reopen the last workspace, `apps/AirControlLab/Workspaces/Stage.json` and `tools/install-stage.sh`. | Self-checks (decode, bounds, trust); untried on the phone. |
| 6 (draft) | `docs/demo-script.md`: three minutes, fallbacks, pre-flight list. | Not rehearsed. |
| 7 | First-use guide, live status line (phone, desk, armed, seat, each finger touching or hovering), tooltips. | Self-checks; layout not yet looked at by a person. |
| 9 (part) | Canvas strokes survive a dropped frame, start only on contact, colour applies to the next stroke, Undo/Clear mid-stroke. | Synthetic 60 Hz checks; untried with a hand. |
| — | Unrecognised-thing clutter (arms, bodies, picture edge) removed; unknowns hidden unless asked for. | Package tests and self-checks; untried on the phone since. |
