# Stage · three minutes at the desk

## Pre-flight · untried on the phone

Start off the projector. Finish the [Mac and phone setup](../SETUP.md) first. From the repo root, install the
[Stage workspace](../apps/AirControlLab/Workspaces/Stage.json) and start the Mac app with recording off.

```sh
tools/install-stage.sh
AIRCONTROL_NO_RECORD=1 apps/AirControlLab/run.sh --source net --screen surface --workspace Stage
```

The installer leaves a different `~/Library/Application Support/AirControlLab/workspaces/Stage.json` alone.
If it reports a conflict, move that copy aside and run the installer again before launching.

- [ ] **Rig.** Keep the cable in and the phone unlocked. Sit behind the stand, looking the same way as the
  rear camera. Start about 32 cm above the desk, looking 45 to 55 degrees down. Clear a portrait A3-sized
  patch in front of it. Keep an 8 cm square of red paper off the desk for now.
- [ ] **Mac.** Check **Desk** shows **Stage**, locked, with five controls. Switch the desk off while setting up.
  On first use, inspect the four mappings below and click **Accept this file’s mappings**. None needs
  per-mapping authorisation. Check Accessibility and Local Network access.
- [ ] **Phone.** In another terminal run `apps/ACProbe/surface.sh` or, if dim, `apps/ACProbe/surface.sh torch=0.2`.
  Allow Camera and Local Network on the phone. Look for `Mac ping OK`, increasing `previews` and `thermal`
  of 0 or 1. At 2 or 3, stop with `apps/ACProbe/surface.sh stop`, let the phone cool and restart without the torch.
- [ ] **Seat and framing.** Set **Sensing › I sit › Behind the phone** and enable **The bare desk is a trackpad**.
  Check **Desk found**, depth and the angle. Use **Show what the phone sees** to check all five areas, then
  return to **Desk**. With the desk clear, choose **The desk is empty now** and keep hands out for two seconds.
  Hover over the corners to check the map. If the stand moved, lay the frame under the phone again in **Sensing**.
- [ ] **Sound.** Queue a paused local track on a volume-adjustable output at low volume. Check the Mac’s
  play/pause key and Mission Control shortcut. Leave two demo windows open and hide private ones.
  Click **Knocks need this: listen**, allow the Mac microphone and confirm **Listening**.
- [ ] **Ready.** Open **Canvas** once, clear rehearsal strokes and return to **Desk**. Check **Desk is ON**
  and that moving right on bare desk moves the pointer right. Project the desk map with the controls list visible.

## Where to reach

Measure from the point directly below the lens. The working area is 30 cm wide, centred on the camera, and
extends 42 cm forward. Lift between controls. A touch belongs to the place it started until you lift.

| Distance forward | Left | Right |
| --- | --- | --- |
| 32–42 cm | **Paper** · tap to sample the centre colour | **Canvas** · draw with a fingertip |
| 24.5–30.5 cm | **Play/Pause** · tap once | **Volume** · slide right to raise, left to lower |
| 13–23 cm | **Bare desk** · slide to point, tap to click | **Knock** · double knock for Mission Control |

## Live run

Use the fallback in the same time slot. If the feed drops, turn the desk off and say “We lost the phone.
I’ll show you the saved controls with the mouse.” Select the rows in order and finish by dragging on **Canvas**.

| Time and status | Show | Say | If it misses |
| --- | --- | --- | --- |
| 0:00–0:15 · untried on the phone | Hold up an empty hand, then hover over the near-left patch. Point out the fingertip on the map. | “This is an ordinary desk. The phone on that stand tells the Mac where my finger is and how high it is.” | If there’s no dot, bring the hand into the middle. If still absent, use the mouse walkthrough. |
| 0:15–0:45 · untried on the phone | Slide one index finger on bare desk to point at the **Knock** row. Lift, then tap the bare patch to select it. Show the mapping. | “The empty space is my trackpad. I can use it to click on a control and show you what I assigned to it.” | Select **Knock** with the Mac trackpad. Say which input you used. |
| 0:45–1:10 · untried on the phone | Hold one hand over near-right **Knock**. Knock twice in quick succession, about a quarter second apart. Show the windows and press Escape to return. | “The Mac listens for two knocks. The phone tells it where they landed. This square calls up Mission Control.” | Check **Listening** and point to the event log or the saved double-knock mapping. Use the Mac shortcut and say so. |
| 1:10–1:30 · untried on the phone | Tap **Play/Pause** once in the middle left and let the music play. | “Here a single tap sends the same command as the play key.” | Show the mapping and start the track with the Mac’s media key. If the player stays silent, skip the audio. |
| 1:30–1:50 · untried on the phone | Start one quarter along **Volume**. Slide a little right and back left, lift, then tap **Play/Pause** to pause. | “On the long strip, where I put my finger sets the volume. A short slide changes it as I move.” | Lift. Pause with the media key, restore low volume manually and point to the slider mapping. |
| 1:50–2:15 · untried on the phone | Trace a large loop with one finger inside the far-right **Canvas**. Lift and show the line on the map. | “Over here the Mac keeps the path my finger took. That gives me a drawing surface.” | Switch to **Canvas**, draw the loop with the mouse and say so. Return to **Desk**. |
| 2:15–2:45 · untried on the phone | Centre the red square on **Paper**, 10 cm left and 37 cm forward. Withdraw for a second, tap the paper, then draw a second loop beside the first. | “This square is a colour picker. I put red paper here, let the camera see it, then tap to choose the ink for my next stroke.” | If the ink stays the same, show the **Paper** mapping. Use the colour chip in **Canvas** and draw with the mouse, explaining the substitution. |
| 2:45–3:00 · untried on the phone | Show both strokes large in **Canvas**. Return to **Desk** and switch it off. | “I chose which places take a tap, a knock or a stroke. That whole arrangement is saved as one workspace.” | If there’s no drawing, close on the five saved controls. Turn the desk off with the mouse. |

After applause, click **Listening** to stop the microphone and run `apps/ACProbe/surface.sh stop`.
Ctrl-C alone detaches the status display. Pause any remaining audio and restore the original volume.
