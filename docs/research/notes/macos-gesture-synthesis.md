# Synthesising trackpad gestures on macOS: zoom, rotate, Dock swipes and the system's actions

Scope: the Mac side of Surface Mode's pinch zoom, rotate and three- and four-finger swipes (Mission Control,
App Exposé, next/previous Space, Launchpad, Show Desktop), plus Spotlight, Lock Screen and screenshot.
Code: `apps/AirControlLab/Sources/Desk/DeskGestures.swift` (`DeskGestures.selfCheck()`).
Written 2026-12-09 on macOS 27.0.1. Nothing was posted to the desktop while writing this.

## What was verified here, and what was not

**Verified here, by building events and reading them back without posting them** (`NSEvent(cgEvent:)` and
`CGEventGetIntegerValueField`/`CGEventGetDoubleValueField`, macOS 27.0.1, in the self-test and in two
throwaway probes):

- A CGEvent of type 29 with field 110 = 8 and the amount in field 113 becomes an AppKit `NSEvent` of type
  `.magnify` (30) with that `magnification` (stored as a 32-bit float: 0.1 reads back as 0.10000000149).
- Field 110 = 5 and degrees in field 114 becomes `.rotate` (18) with that `rotation`.
- Field 110 = 22 becomes `.smartMagnify` (32).
- The IOHID phase bits in field 132 (began 1, changed 2, ended 4, cancelled 8) come out as `NSEvent.Phase`
  `.began`, `.changed`, `.ended`, `.cancelled` (raw 1, 4, 8, 16).
- AppKit cannot read a Dock swipe: `NSEvent(cgEvent:)` of a type-30 event gives a `.magnify` with 0 and logs
  "unrecognized type is 30". So the Dock swipe is checked by its fields only.
- The macOS 27 Dock swipe payload: appending the IOHID data after a 4-byte tag (length, 0x106D) to
  `CGEventCreateData`'s bytes and reading it back with `CGEventCreateFromData` works. CoreGraphics **parses**
  the payload: a payload of junk bytes was silently dropped (the event came back 232 bytes long, as before),
  while the well-formed one was kept and written out again unchanged, tag and bytes, when the event was
  serialised a second time (moved among the fields, not at the end).
- The system actions' key events (key code, Control and function flags, key down then up) as AppKit reads them,
  the symbolic-hot-key reading (system default, the person's own, switched off), and that it agrees with
  `DeskEvents.shortcut` for the four shortcuts both use.
- On this Mac: Spotlight's shortcut (64) is switched off, so `systemAction(.spotlight)` is nil; Launchpad (160)
  has none; the keyboard layout's "+"/"=" and "-" keys are 24 and 27 (US positions).

**Not verified (nothing can be posted here):**

- Whether any app zooms or rotates, or the Dock moves, when these events are posted. Everything below about
  what apps and the Dock *do* comes from reading other projects' code and issues.
- The sign of `progress` for each direction of a Dock swipe (which sign is Mission Control vs App Exposé,
  next vs previous Space, Launchpad vs Show Desktop). The sources disagree in form (see below); the first live
  test has to settle it, and it may depend on the person's natural-scrolling setting.
- Whether field-only magnify/rotate still work on macOS 27. Mac Mouse Fix still ships them unchanged with no
  macOS 27 branch [1], but its macOS 27 issue only discusses Dock swipes [3]; one commenter there claims "every
  gesture-based action broke", which nobody confirmed.
- That posting a key shortcut triggers the action: the existing desk driver already does this for Control-arrows
  (`DeskEvents`), and that is the strongest evidence we have, but it is not re-tested here.

## The split

| Gesture | Public path (instant: the system plays its animation at once) | Undocumented path (follows the fingers) |
|---|---|---|
| Mission Control | person's shortcut, symbolic hot key 32 (default Control-↑) | Dock swipe, vertical (motion 2) |
| App Exposé | hot key 33 (default Control-↓) | Dock swipe, vertical, other sign |
| Next / previous Space | hot keys 81 / 79 (default Control-→ / Control-←) | Dock swipe, horizontal (motion 1) |
| Show Desktop | hot key 36 (default F11) | Dock swipe, pinch (motion 3), spread |
| Launchpad | hot key 160: **no default**, so nil unless the person set one | Dock swipe, pinch, pinch in |
| Spotlight | hot key 64 (default Command-Space; nil here: switched off) | none |
| Screenshot | hot key 28 (default Shift-Command-3, whole screen to a file) | none |
| Lock Screen | Control-Command-Q (Apple menu, not a symbolic hot key) | none |
| Pinch zoom | Command-plus / Command-minus, one press per ×1.15 of pinch (`ZoomSteps`), keys from the person's layout | magnify event (type 29, HID 8, field 113) |
| Smart zoom (two-finger double tap) | none general | type 29, HID 22 |
| Rotate | **none**: no system-wide shortcut. Per app only (Preview/Photos Command-R / Command-L turn 90°). `publicRotate` returns nil | rotate event (type 29, HID 5, field 114, degrees) |

`systemAction` returns nil for "the person switched it off" and for "there is none" alike (Launchpad without a
shortcut); the caller should say which in the HUD if it matters.

## What each path feels like

- **Shortcut (public).** One key press, the system runs its whole transition (Mission Control opens fully, the
  Space slides fully). Latency is the key's; nothing follows the hand, and there is no "half way and back".
  Honours the person's settings (if they changed or switched off the shortcut, we follow). Zoom by keys is
  stepped: each step is the app's own zoom level (browsers ~10–25 %), so a pinch feels like a detented dial,
  not a smooth scale. Keys go to the focused app, not the one under the pointer.
- **Gesture events (undocumented).** Magnify/rotate go to the view under the pointer, like a trackpad, and are
  continuous: apps that implement `magnify(with:)`/`rotate(with:)` or the gesture recognisers scale with the
  fingers. Dock swipes make Mission Control / Spaces / Show Desktop track the fingers and finish or snap back on
  release (the "progress" is the fingers' travel; ended vs cancelled decides). This is the "magic" feel, and
  what a trackpad user expects from three/four-finger swipes.

## How the undocumented events are built (sources read)

- **Magnify / rotate / smart zoom**: `CGEventCreate(NULL)`, type 29 (NSEventTypeGesture), field 110 = IOHID
  event type (8 zoom, 5 rotation, 22 zoom toggle), field 132 = phase, field 113 = magnification or field 114 =
  rotation in degrees. Mac Mouse Fix `TouchSimulator.m` [1]; Hammerspoon's TouchEvents (from Calf Trail's 2010
  work) writes the same fields in raw serialised form as 0x71/0x72/0x84 [6]; WebKit's own test SPI header names
  field 55 and 110 [8] and Expo's agent does the same for magnify [9] (these two per the earlier report [12],
  not re-read here).
- **Dock swipe up to macOS 26**: a type-30 event (field 110 = 23 kIOHIDEventTypeDockSwipe, 132/134 phase, 124
  progress, 135 the progress as float bits, 119/139 the motion as float bits, 123/165 motion, 129/130 exit
  velocity on the last frame, 41 = 33231 "no idea what this does") followed by a bare type-29 event [1].
- **Dock swipe on macOS 27**: the Dock no longer reads those fields; it reads an IOHID event attached to the
  CGEvent [3]. Two ways in the wild:
  - Mac Mouse Fix master builds a `HIDEvent` (motion, flavor 3 "Dock primary", progress; a velocity child event
    on the last frame) and attaches it with a reimplementation of the private `SLEventSetIOHIDEvent` that writes
    a pointer at fixed offsets inside the CGEvent (0x18, then 0xd0) [1][2]. Fragile and not something to copy.
  - iss / InstantSpaceSwitcher serialise the event with the **public** `CGEventCreateData`, append the IOHID
    queue element as field 4205 (tag 0x106D, same as Hammerspoon's), read it back with the **public**
    `CGEventCreateFromData`, set fields 125 (position, the Dock drops exact zero), 134, 138 (flavor 3) and 169
    (timestamp), and post a bare type-29 companion after it [4][5][7]. **This is what `DeskGestures` does**: no
    private symbols, no pointer writes; only the byte layout is undocumented (and CoreGraphics validates it).
- **Units, so the Dock follows the fingers** (MMF [10]): across, one Space ≈ `1 + 1/(spaces − 1)` of progress
  over a screen width + 63 points; up/down, one screen height = 1. Ended becomes cancelled when the last move went
  back toward the start. Exit velocity ≈ last delta × 100 (MMF saw ×300 on 27). iss commits an instant switch
  with progress ±0.000016 and velocity ±9999 on the ended frame [4].
- **Direction signs (unsettled)**: MMF maps finger-left to positive horizontal progress before its own
  natural-direction flip; iss says "on macOS 27 right is negative, and the Dock reads the posted sign through
  the natural scrolling preference, so it flips again with natural scrolling off" [4]. Test live with
  natural scrolling on and off before trusting either.
- **Rate**: one Dock swipe event per display frame. A 1000 Hz mouse sending 19 per 8 ms frame made the Dock
  janky; one per frame fixed it [3]. MMF also re-sends the last frame after 0.2 s and 0.5 s because the Dock
  sometimes misses it under load and the transition sticks [1]; MMF's own notes say transitions can still get
  stuck on macOS 27 betas.
- **Settings**: synthetic Dock swipes only work for gestures the person has enabled under Trackpad › More
  Gestures (MMF's FAQ: "If this doesn't work, it's likely because the 'App Exposé' trackpad gesture is disabled
  on your Mac") [11].

## Which apps honour synthetic magnify / rotate (from reading, not tested)

AppKit delivers type-29 gesture events to the view under the pointer as `magnify(with:)` / `rotate(with:)` /
`smartMagnify(with:)`, and `NSMagnificationGestureRecognizer`/`NSRotationGestureRecognizer` are fed from them,
so any app that handles a real trackpad pinch should take a synthetic one. Typical: Safari and other WebKit
views (page zoom), Preview (zoom, rotate), Maps (zoom, rotate; the earlier research found no other route for
Maps [12]), Photos, Keynote/Pages, Chrome (pinch zoom). Apps that only read keys or scroll (terminals, most
Electron apps without pinch support) will ignore them: Command-plus is the fallback there. None of this was
observed here.

## Risks and what could break

- **macOS updates.** The Dock swipe broke on macOS 27 (MMF 3.0.8, June 2026, still open in the issue [3]); the
  Wacom driver broke on Catalina for the same fields [12]. Expect one break per major release; community fixes
  have taken weeks to months. Magnify/rotate fields have been stable since ~2010 (Calf Trail), but that is no
  promise.
- **Payload layout.** The 4205 payload is a reverse-engineered struct; a change makes CoreGraphics drop it
  (as it dropped junk here), and the Dock would then ignore the swipe silently. `DeskGestures` returns nil if
  the serialised event is not version 2.
- **Stuck transitions.** A Dock swipe left without its ended frame can leave Mission Control half open; always
  send ended/cancelled (and the delayed re-sends) even when tracking is lost.
- **Permission.** Posting any of these needs the same Accessibility/posting grant the desk driver already has.
- **Licences.** Mac Mouse Fix's code is under its own "MMF License" (not an OSI licence); Hammerspoon's
  TouchEvents is GPL; iss is 0BSD, InstantSpaceSwitcher MIT, space-rabbit MPL-2.0. `DeskGestures` copies no
  code: it re-implements from the field numbers and byte layout, which are facts about macOS, and cites them.
- **Field numbers clash by type**: 123 is the momentum phase on scroll events and the swipe motion on gesture
  events; never reuse a field across types.

## Recommendation

**Hackathon demo (4–7 days):** use the public path for every system action (it works today, honours the
person's settings, and `DeskEvents` already proves the posting path), and turn on `allowUndocumentedEvents`
only for **magnify and rotate**, which are the most stable undocumented events and give the visible
"pinch to zoom the map/photo" moment; keep Command-plus/minus as the fallback when the front app ignores them.
Try the following-the-fingers Dock swipe (payload path) on the demo Mac early, in one short session with the
person watching: if Mission Control follows the hand, it is the most impressive thing in the demo; if it
sticks or does nothing, ship the shortcut and do not spend more days on it. Settle the progress signs in that
same session.

**Product:** public shortcuts as the default and only guaranteed path; gesture events behind a setting, with
a per-macOS-version allow list, an automatic fall back to the shortcut after a swipe that the Dock did not
answer (detectable by watching for Mission Control's window layer, as iss does), and a test pass on every
macOS beta. Do not adopt pointer-offset writes into CGEvent (MMF's 27 approach) in a product.

## Sources

1. Mac Mouse Fix, `Helper/Core/Touch/TouchSimulator.m` and `TouchSimulator.h`: https://github.com/noah-nuebling/mac-mouse-fix/blob/master/Helper/Core/Touch/TouchSimulator.m
2. Mac Mouse Fix, `Shared/IOKit/CGEventHIDEventBridge.m` and `Tests/FixDockSwipes.m`: https://github.com/noah-nuebling/mac-mouse-fix/blob/master/Shared/IOKit/CGEventHIDEventBridge.m
3. Mac Mouse Fix issue 1871, "Spaces & Mission Control click-and-drag broken on macOS 27 beta": https://github.com/noah-nuebling/mac-mouse-fix/issues/1871
4. joshuarli/iss, `iss.c`: https://github.com/joshuarli/iss/blob/master/iss.c
5. jurplel/InstantSpaceSwitcher, `Sources/ISS/event_serialize.c` and `ISS.c`: https://github.com/jurplel/InstantSpaceSwitcher/blob/main/Sources/ISS/event_serialize.c
6. Hammerspoon, `extensions/eventtap/TouchEvents.c` (Calf Trail Touch): https://github.com/Hammerspoon/hammerspoon/blob/master/extensions/eventtap/TouchEvents.c
7. Tahul/space-rabbit, `App/PrivateAPI.swift`: https://github.com/Tahul/space-rabbit/blob/main/App/PrivateAPI.swift
8. WebKit, `Tools/TestRunnerShared/spi/CoreGraphicsTestSPI.h`: https://github.com/WebKit/WebKit/blob/main/Tools/TestRunnerShared/spi/CoreGraphicsTestSPI.h
9. expo/exact issue 2411 (synthesised magnify in a macOS test agent): https://github.com/expo/exact/issues/2411
10. Mac Mouse Fix, `ModifiedDragOutputThreeFingerSwipe.m` (Dock swipe scaling): https://github.com/noah-nuebling/mac-mouse-fix/blob/master/Helper/Core/Drag/Output/ThreeFingerSwipe/ModifiedDragOutputThreeFingerSwipe.m
11. Mac Mouse Fix README/FAQ: https://github.com/noah-nuebling/mac-mouse-fix
12. This repo's earlier report, `docs/research/results/Air Control_ Driving All of macOS From the Air.md` (its sources 33–40: Wacom/Catalina, ShiftPlus, Maps).
13. Symbolic hot key numbers: NUIKit/CGSInternal `CGSHotKeys.h` https://github.com/NUIKit/CGSInternal/blob/master/CGSHotKeys.h and Mac Mouse Fix `Shared/Constants.h` (160 Launchpad).
14. IOHID constants (event types, phase bits, flavor, phase shift 24): `IOHIDEventTypes.h`, e.g. https://github.com/acidanthera/MacKernelSDK/blob/master/Headers/IOKit/hid/IOHIDEventTypes.h
