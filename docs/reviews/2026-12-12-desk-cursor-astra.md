# Desk cursor review, 12 December 2026

One pass on `matias/desk-cursor`. Tested in unit tests / synthetic session only. I could not try a
phone or hand. File and line references below identify the original code at `d3cf2d3`, before the fixes.
The ranking estimates what a person would feel. It is not a hardware measurement.

## Where the cursor actually comes from

`HandSources/NetworkSource.swift:313-329` selects one sender and uses capture time translated to the
Mac clock, falling back to arrival time until synchronization. Its main-queue callback at line 50 goes
through `Core/AppModel.swift:274-283` to `Surface/SurfaceHub.swift:122-178`. Geometry, contact and
region ownership run once per packet. `SurfaceHub.swift:341-346,433-479` posts the trackpad events
directly through the dispatcher's effects. `Surface/ActionDispatcher.swift:382-396,423-431` supplies
screen bounds, pointer readback, Accessibility checks and HID posting. Mapped pointer drives at line 188
have a separate path. `Core/SystemPointer.swift:189-200` is the display-driven Air path, so changing
its filter, prediction or switches would have no effect on Desk.

## Findings in order of impact

1. **A stationary landing or lift can move the pointer.** `ACSurface/Contact.swift:101-115,127-139`
   advanced the position filter through approach, rising and unknown heights. `Geometry.swift:188-195`
   projects a missing depth onto the desk. Contact can persist for 200 ms across those holes. In the
   synthetic test the first contact was nearly 4 mm behind its true position and one hole pulled it
   almost 17 mm sideways. I restarted the position filter at contact and held the last reliable point
   while a depth-backed tip was rising above the down threshold or missing depth. The 7 mm rest,
   13 mm down and 20 mm up settings in `SurfaceHub.swift:67-72` are unchanged. A finger that rolls
   high during a real slide could now pause. This needs a hand test.

2. **A tap can move off its target, and a fine adjustment can click.** `Trackpad.swift:162-169,223-243,343-355`
   posted moves after 0.8 mm of play but accepted up to 6 mm as a tap. Only a possible drag buffered
   motion. A 1.8 mm drift produced a four-point move before the click. I held the initial motion of
   every one-finger tap and discard it on a tap. Beyond 2 mm, or after 250 ms, the recognizer commits
   to motion and releases the accumulated displacement once. A following drag presses first and
   releases when its own finger leaves. The 2 mm choice is provisional. At 20 mm/s the finger needs
   about 100 ms to travel it, so very slow starts are the tradeoff. Multi-finger tap tolerance stays
   at 6 mm.

3. **The side seats reverse both axes, and changing seats can send the pointer across the screen.**
   `SurfaceScreenView.swift:165-171` calls seat 1 the phone's left. `Geometry.swift:96-109` made that
   person face the phone's left instead of looking across the desk toward its right. I corrected the
   quarter turns and tested the four seats through a right-and-away pointer stroke. Automatic seat
   selection (`SurfaceHub.swift:214-235`) chooses by direction, so its side labels now agree with the
   menu. At lines 150-156 a seat change replaced the frame while leaving the old filters and contacts
   alive. Seat changes, reanchoring and registration now retire old motion state. Lift and land again
   to resume. The first stroke can still start under the initial seat while the hub gathers 20 hand
   observations. The inverse rectangle rotation in `Workspace.swift:74-85` and the single y inversion
   in `Trackpad.swift:233` were already correct.

4. **Lost input can click, jump, coast or leave a drag down.** `SurfaceHub.swift:125-127,146,246-268,334-337,435-443`
   accepted nearby duplicate or reordered packets, kept receiving even without a desk, and could
   suppress a release on disarm. `Interactor.swift:166-182,194` treated disappearance as lift and
   dropped removed pads without ending gestures. `Trackpad.swift:147-155,202-214` capped elapsed time
   while applying the entire displacement. I rejected stale packets, retained restart handling and
   added explicit cancellation for lost depth-backed tips, removed pads, missing planes, sender changes,
   marking, disarming a held drag and silence. Cancellation ends active phases and releases an owned
   press without synthesizing a tap or fling. A gap over 120 ms during activity starts a fresh anchor.
   A shorter gap still uses elapsed time. The existing silence watchdog waits over half a second and
   is polled every 250 ms. If Accessibility is revoked, the hub cannot guarantee delivery of a release.

5. **A second hand can steal the cursor.** `FromTheWire.swift:20-25` numbers packet slots.
   `Interactor.swift:170-182` merged all fingers in a region, so a resting second hand turned a stroke
   into a two-finger scroll. Two trackpads could also drive one system pointer. One newly landed hand
   on one pad now owns it until lift. Five down tips on a hand suppress trackpad gestures through their
   staggered lift. `Trackpad.swift:147-155` also lacked a check for a reused slot. A jump over 35 mm
   that also exceeds 2 m/s now breaks continuity. These are conservative heuristics. Geometry emits
   only fingertips (`Geometry.swift:171-180,198-205`), so a palm alone supplies no contact. Two to
   four resting tips and nearby slot swaps can still resemble intended gestures.

6. **Queued moves can overwrite each other.** `SurfaceHub.swift:445-465` read the OS position before
   every move and button event. With stale readback, several moves all started at the same point.
   Their delta fields also ignored screen clipping. I kept up to 60 ms of posted positions and continue
   from the latest destination while readback matches that chain within one point. An unrelated
   position takes precedence. Delta fields use the difference of rounded, clipped endpoints. This
   retains fractional movement across packets. Physical takeover near a recent position is ambiguous.
   `SystemPointer.swift:82-89,201-219` already recognizes delayed readback for Air.

7. **Acceleration depends on packet rate.** `Trackpad.swift:49-60,223-235` used the final smoothed
   speed for a whole interval. With slack disabled, a synthetic 40 mm stroke at 0.2 m/s yielded
   341.4, 333.1 and 328.6 points at 30, 60 and 120 Hz. I now use the interval average of the same
   exponential speed estimate. The three results agree within 0.01 point on that test. This isolates
   gain from sampling, filtering and slack. I kept 3.5 points/mm at crawl, up to 17.5 points/mm,
   50 ms speed smoothing and 0.8 mm play. Matching MacBook tracking speed or reversal feel requires a
   side-by-side run at the person's settings.

8. **A short scroll can disappear and coasting varies with cadence.** `Trackpad.swift:265-295,202-214`
   discarded the whole packet crossing the 4 mm threshold and multiplied each interval by its initial
   coast speed. A 10 mm stroke ending on that packet emitted only a phase. I now send the excess 6 mm
   on the same packet, with axis lock, and integrate exponential decay over elapsed time. The release
   window, staggered lift grace, natural direction and phased, fractional-point delivery through
   `Desk/DeskEvents.swift:9-34` remain. Scroll gain and the distinction between scroll and pinch still
   need a hand test.

9. **Visible latency remains unmeasured.** `NetworkSource.swift:50-58,335-340` decodes previews
   off the main queue. The hub and dispatcher run on the main actor (`SurfaceHub.swift:21,183-197`,
   `ActionDispatcher.swift:27`). I found no concurrent mutation of the cursor state along this path.
   Preview processing and UI work can delay packets on the same queue. The S-2 ledger reports 39–56 ms
   before transmission. Desk adds a 14 Hz height filter, adaptive position filtering starting at 5 Hz
   and the motion decision. Speed smoothing changes gain without buffering positions. The hub sends
   moves on packets, with no display-rate interpolation or prediction. I left that scheduling in place.
   Predicting past an abrupt stop or lift could cost click accuracy. Time the whole path before adding
   a predictor or moving work across queues.

## Evidence and live checks

All 11 new package tests failed before the changes. All nine new cursor checks failed against the
original hub using recording effects. The checks use generated frames, a synthetic camera and simulated
pointer readback. No app launch or real input was involved.

After the fixes, all 57 surface tests and all 30 checks in the standalone recording-only hub harness
passed. The complete package run used `swift test --disable-sandbox` inside the workspace sandbox.
The real-footage test skipped intentionally. Two tests in the untouched vision target failed.
`testRegistrationMethodsCompared` could not create a CVPixelBuffer and `testTheNoteIsRead` failed its
assertion. The sandbox blocked manifest and cache access for `tools/check.sh --quick`. The app sources
compiled and linked directly with `swiftc`. The full check would start the app with a recording and
was excluded by the task.

- [ ] Point right and away from every seat. Try automatic selection on the first stroke and both side overrides.
- [ ] Compare short corrections, slow reversals and a fast screen crossing against the MacBook at the same settings.
- [ ] Hold still, roll the finger, hover 5–10 mm and lift slowly at both ends of the pad. Watch for drift or a pause.
- [ ] Tap a small target, double-click it and drag from it. Try a second resting hand, staggered lifts and a tracking interruption.
- [ ] Scroll slowly, flick, stop and lift one finger first. Check direction, momentum and accidental zoom.
- [ ] Measure motion-to-display delay and packet bunching with the preview visible on the intended display.
