# Air Control: Driving All of macOS From the Air

**Bottom line:** For a Developer ID-signed, notarised helper distributed outside the Mac App Store, the most robust and lowest-latency approach is a hybrid. Post public `CGEvent`s at `kCGHIDEventTap` for pointer, click, drag and phased scrolling, and generate the momentum yourself. Use Apple's private gesture event records (now carrying an attached `IOHIDEvent` on macOS 27) only for pinch, rotate and Spaces/Mission Control swipes. Use the Accessibility API for window manipulation, and per-app protocols (OSC, MIDI, AppleScript, plug-in WebSockets) for the showpiece demos. Injecting an event costs well under 1 ms. The latency budget is set by the camera, the filter and above all the display pipeline. A macOS 27 virtual HID touchscreen could give you real system-wide direct touch, but today Apple grants that entitlement for development signing only.

## TL;DR

- **Use CGEvent posting as the backbone, and do not ship through the Mac App Store.** One measurement put `CGEventPost` at a median of 0.008–0.017 ms per call on an idle host. It covers pointer, click, drag, keys and trackpad-style scrolling with phases. It needs the PostEvent privilege, which macOS 27.3 betas reportedly moved into a new "System & App Protection Override" pane.\[1\]\[2\] App Review twice rejected a sandboxed clipboard manager that only posted events, under Guideline 2.4.5 (Apple Developer Forums thread 820594).
- **True trackpad gestures (magnify, rotate, Dock swipe) are possible only through undocumented event fields, and they break.** Mac Mouse Fix 3.0.8's gesture synthesis stopped working on macOS 27 because "macOS 27 no longer reads" the old fields. The fix attaches an `IOHIDEvent` to the CGEvent.\[3\] Keep a keyboard-shortcut fallback for every private-API gesture.
- **Your pointer-to-photon budget is set by the display, not the injector.** Pointing a `CAMetalDisplayLink` at an overlay window adds 41.5–49.8 ms of presentation lead. A plain `nextDrawable` + `present` path measured 13.6 ms. Keep the system cursor as the primary pointer, and draw depth and hover affordances in a lightweight overlay that does not use `CAMetalDisplayLink` pacing.

## Key Findings

### 1. Event injection options

**Documented or measured by others**

- **`CGEventPost` / `CGEvent.post(tap:)` (Quartz Event Services).** This is Apple's public API. You can post at three tap locations: `kCGHIDEventTap` (where HID system events enter the window server), `kCGSessionEventTap` and `kCGAnnotatedSessionEventTap`.\[4\]\[5\]\[6\] The `CGEventSourceStateID.hidSystemState` source "reflects the combined state of all hardware event sources posting from the HID system".\[7\] It is the usual choice for synthetic input, so posted modifiers and buttons merge with real hardware state.\[8\]
- **Measured latency.** A RustDesk issue timed 2,000 in-place `MouseMoved` posts. With no remote session running, the median was 0.008–0.017 ms, p95 0.03–0.18 ms and the maximum 25–38 ms. When another process's remote-control session was hammering WindowServer, the median rose to 21.9 ms (p95 37.3 ms, max 147 ms). The author's conclusion: "The latency source on macOS is the synchronous WindowServer round trip in CGEventPost."\[9\] So post from a dedicated high-priority thread, never from the main queue, and coalesce moves to one per display frame.
- **Permissions.** Posting needs the **PostEvent** TCC service. Listening needs **ListenEvent** (Input Monitoring). Full **Accessibility** is a separate service for the AX APIs.\[10\]\[11\]\[12\] Apple DTS (Quinn) says PostEvent and ListenEvent "both work in sandboxed apps" and that "neither requires the full Accessibility privilege". System Settings nonetheless lists PostEvent under Accessibility.\[13\]\[14\] Use `CGPreflightPostEventAccess` / `CGRequestPostEventAccess`, but note that the preflight result is cached for the life of the process: Apple DTS agreed on Developer Forums thread 735204 that it "does not update while my process is running", and the mxm project reports that it "keeps its first answer for the life of the process."
- **macOS 27.3 change (beta, reported).** Developer PRs and Apple forum posts report a new location for the posting grant. It was Accessibility up to macOS 26, then "Device Control and Data Access" on 27.0–27.2, and now "System & App Protection Override" on 27.3+.\[1\]\[15\] On 27.3, "AXIsProcessTrusted() still reads true, CGEventPost drops ⌘V without any error."\[1\] This is beta behaviour, and the reports say apps are not prompted and must be added by hand.\[2\] Treat it as a live risk and build a visible "events are being dropped" self-test.
- **App Store.** Guideline 2.4.5 requires Mac App Store apps to be sandboxed.\[16\]\[17\] On Apple Developer Forums thread 820594 (March 2026), a sandboxed clipboard manager that posted ⌘V only via `CGEvent.post` was "rejected twice under Guideline 2.4.5, with the reviewer stating that Accessibility features should not be used for non-accessibility purposes." Full AX APIs are not sandbox-compatible, per Apple DTS. **Conclusion: ship Air Control as a Developer ID, notarised app outside the store.**
- **`IOHIDPostEvent`** has been deprecated since macOS 11. Karabiner's notes say it "will be ignored in accessibility functions and mouse events", and that it fails for root or non-console users. Do not use it.\[18\]\[19\]
- **`CGEventPost` limitations.** Karabiner-Elements avoids `CGEventPost` for keyboard output because a posted fn key "differs from that of the physical fn key": the globe-key action does not fire, and fn+control+arrow window moves do not work.\[19\] This matters only if you plan to trigger fn-based system shortcuts.
- **DriverKit virtual HID (the Karabiner approach).** Karabiner-DriverKit-VirtualHIDDevice implements a virtual keyboard and virtual pointing device. Its dext carries `com.apple.developer.driverkit`, `.family.hid.device`, `.family.hid.eventservice`, `.transport.hid` and `com.apple.developer.hid.virtual.device`, plus `com.apple.developer.driverkit.userclient-access` on the client.\[20\] All of these require an application to Apple.\[20\] The user also has to approve a system extension.\[21\] Karabiner's devices accept commands only from root processes, so you need a privileged daemon.\[20\] Events arrive as real HID, which is indistinguishable from hardware and fixes the fn-key issue. The cost is weeks of entitlement and installer work, for no latency advantage over `CGEventPost` that we could find.
- **CoreHID `HIDVirtualDevice` (macOS 15+).** This is a user-space actor that "emulate[s] a HID device connected to the system" and dispatches input reports.\[22\] It needs `com.apple.developer.hid.virtual.device`, and Apple sample code does not work without it.\[23\] The open-source switch2mac controller app says in its v0.2.0 release that "Apple granted this app the HID virtual-device entitlement" for a notarised Developer ID build, and Sunshine PR #5171 states that Sunshine "is allowed the 'HID Virtual Device' entitlement now." Another project (Vibepollo) says Apple grants it "for development signing only" through a "HID Virtual Device (development)" capability.\[24\] These accounts conflict, so assume you have to request it and may be refused.
- **SkyLight `SLEventPostToPid` (private).** The cua project documents it as a way to deliver synthetic clicks to one process without moving the shared cursor.\[25\] It is interesting for "act on a background window" tricks, but it is private API.

### 2. Trackpad-style scrolling and gestures

**Scrolling with phases and momentum (public fields; documented and reproduced).**
- Create scroll events with `CGEventCreateScrollWheelEvent2` in pixel units. Set `kCGScrollWheelEventIsContinuous` (field 88), `kCGScrollWheelEventScrollPhase` (field 99) and `kCGScrollWheelEventMomentumPhase` (field 123).\[26\]\[27\]
- A real trackpad scroll walks the finger phase through began (1) → changed (2) → ended (4), with may-begin (128) on touch-down. It then emits momentum events with ScrollPhase 0 and MomentumPhase begin (1) → continue (2) → end (3).\[28\]\[29\]
- Flutter's macOS embedder tests and the jackstay project confirm that `NSEvent(cgEvent:)` preserves these phases. With phases, WebKit gets rubber-banding, scroll-snap settling and swipe-to-navigate. Without them, those behaviours are "missing or approximated".\[30\]\[31\]\[32\]
- **You generate the momentum yourself.** The sender produces the momentum stream (opendisplay issue #372). Opendisplay's starting constants, taken from Sill's `ScrollMomentum`, are a decay of 0.96 per 1/60 s tick, stopping below 0.3 pt per tick, which gives "a 1.1 to 2.1 s coast, inside a Mac trackpad's 1.5 to 2.5 s."
- The phone-harness project (issue #51 / PR #52, macOS 26.2) found that iPhone Mirroring accepts synthetic scrolls only with `kCGScrollWheelEventIsContinuous` set, phases running began → changed → ended, and "a nonzero delta on every phase, including began"; the momentum phase "is not needed". Phases are becoming mandatory, not cosmetic.

**Magnify, rotate and Dock swipe (private; reverse-engineered).**
- These are CGEvents of private CGS type 29 (`kCGSEventGesture`) or 30 (`kCGSEventDockControl`), with undocumented integer fields.\[33\]\[34\]
- The field names come from Apple's own WebKit test SPI header (`CoreGraphicsTestSPI.h`): 55 is the real event type and 110 is `kCGEventGestureHIDType` (the IOHIDEventType).\[35\]
- Other fields, from the InstantSpaceSwitcher and iss projects: 113 is the zoom value, 123 swipe motion, 124 swipe progress, 129 and 130 swipe velocity X/Y, 132 gesture phase and 135 scroll-gesture flag bits.\[33\]\[34\]\[36\]
- Known HID types are zoom = 8 and DockSwipe = 23.\[33\]\[37\]
- Expo's `exact` test agent synthesises magnify by setting type 29, field 110 = 8, field 113 = delta and field 132 = phase.\[37\]
- Tools that use this today include Mac Mouse Fix (TouchSimulator), InstantSpaceSwitcher, iss, AltTab's experimental instant-space switch, ShiftPlus and BetterTouchTool (closed source).\[3\]\[34\]\[38\]
- **Stability record.**
  - The Wacom legacy driver broke on Catalina because of these fields and was patched by setting fields 110, 115 and 132.\[39\]\[40\]
  - **On macOS 27, Mac Mouse Fix 3.0.8's Spaces and Mission Control gestures stopped working entirely.** In one contributor's words: MMF "synthesize[s] trackpad gestures by writing undocumented fields onto CGEvents. macOS 27 no longer reads them." The fix (commit `f92d2d53a`, June 2026) "moves the gesture data into an `IOHIDEvent` attached to the `CGEvent`". A third-party companion does the same via `SLEventSetIOHIDEvent`.\[3\]
  - The same thread found that flooding the Dock with gesture events (19 per 8 ms frame from a 1000 Hz mouse) made the gestures janky. Sending one per frame, like a trackpad, fixed it.\[3\]
- **Inference:** This path breaks roughly once per major macOS release and is fixed within weeks by the community. Budget for it, isolate it behind one module, and always keep a fallback: Control-Up for Mission Control, Control-Left/Right for Spaces, and ⌘+/⌘− for zoom, all via `CGEventPost`.
- **Reading versus writing multitouch.** MiddleClick, OpenMultitouchSupport and M5MultitouchSupport *read* raw trackpad touches through the private MultitouchSupport framework. They do not synthesise system gestures, so they are irrelevant for output. We found no evidence of a public API that injects multi-finger trackpad touches.

**New in macOS 27: native touch.**
- Apple's TN3212 (June 2026) says AppKit "continues to standardize on gesture recognizers". Direct touches "don't go through the responder chain … or local/global NSEvent monitors".\[41\]\[42\]
- On 2026-10-28 Apple announced the first touchscreen MacBook Pro (PROLED XDR), available 2026-11-06.\[41\]
- Vibepollo PR #775 (merged Nov 23, 2026) creates a **virtual HID touchscreen** bound to a display through a `displayUUID` property that SkyLight reads. It tested "taps, drags, pinches, Dock icons" as real direct touches on macOS 27.2.1, on an M1 Mac mini with no touch hardware.\[24\] Limits:
  - It needs `com.apple.developer.hid.virtual.device`, which Apple "grants … for development signing only … a development profile runs only on the Macs listed in it. So release builds can't turn direct touch on."\[24\]
  - Every report must carry the Confidence usage, or Dock touches fail.\[43\]\[44\]
  - Contact IDs must stay under BackBoard's limit of 30.\[24\]
  - macOS drops reports in the first ~300 ms after a digitizer attaches.\[24\]
  - The virtual touchscreen does not get the enlarged touch layout that built-in touch Macs show.\[45\]
- The glasses666 reverse-engineering explains why user-space tools fail. WindowServer rejects any digitizer that "has no usable displayUUID property". That property must be set when the device is created, not patched afterwards.\[46\]
- We could not confirm whether Vibepollo uses CoreHID `HIDVirtualDevice` or `IOHIDUserDevice`. We also found no test on a non-touch *built-in* laptop panel and no latency measurements.

### 3. Acting on windows and UI elements directly

- **AX hit-test and manipulation.** `AXUIElementCopyElementAtPosition` → walk up to `kAXWindowRole` → `AXUIElementSetAttributeValue` with `kAXPositionAttribute` and `kAXSizeAttribute`. This is how Rectangle, ModMove, Magnet and Hammerspoon move windows.\[47\]\[48\] It needs full Accessibility, so it is not sandbox-compatible. Known pitfalls:
  - Chromium apps with `AXEnhancedUserInterface` enabled animate each AX resize. Rectangle saw moves "hang for seconds" in Chrome. The workaround, used by Rectangle and Hammerspoon, is to switch that attribute off for the duration of the move.\[49\]\[50\]\[51\]
  - An app that sets `window.isMovable = false` makes `kAXPositionAttribute` non-settable, which silently breaks all AX window managers.\[47\]
  - WindowServer clamps frames that violate minimum sizes or screen bounds, so read the frame back after every set.\[52\]
- **Press controls.** `AXUIElementPerformAction(kAXPressAction)` presses a button without moving the pointer. That suits "point and pinch" when the hit-test resolves to an AX button. (This is a standard AX API; we did not benchmark its latency.)
- **Spaces, Mission Control and Stage Manager.** There is no public API to move windows between Spaces or to create or destroy Spaces. yabai needs SIP partially disabled to inject a scripting addition into Dock.app "which owns the sole connection to the macOS window server" for "focus/move/swap/create/destroy space", transparency and similar features. Partially disabling SIP is "as good as fully disabling it" for security, so do not require it.\[53\]\[54\]\[55\] ShiftPlus shows the SIP-free pattern: synthesise the Dock swipe (or a Space-switch hotkey) to make a Space active, then let macOS place windows.\[34\] We found no documented AX or public API for Stage Manager.
- **"Grab the window under my hand" (not researched in depth; inference from Apple API knowledge).** Use `CGWindowListCopyWindowInfo` for z-ordered window bounds, owner PID and layer. Use AX to manipulate the window, and optionally ScreenCaptureKit (`SCShareableContent` / `SCStream`) to capture a live thumbnail for a "lifted window" effect. Window titles and captures need Screen Recording permission. We did not verify per-version behaviour in this pass.

### 4. Per-app integrations that look native

| App | Best route | Evidence | Demo value |
|---|---|---|---|
| **Logic Pro** | CoreMIDI virtual source + Controller Assignments (Learn), or Logic's OSC control-surface path | Apple's Expert view has an "OSC tab" for "OSC paths used to communicate with OSC devices". Logic's OSC requires IPv4/UDP and accepts only predefined paths (DeviceJockey). Lua-scripted USB MIDI controllers auto-assign to Smart Controls.\[56\]\[57\]\[58\] | **High.** Mid-air faders and knobs on Smart Controls feel native, and a virtual MIDI source needs no TCC permission (inference). |
| **Blender** | OSC add-on (NodeOSC; AddOSC → AddRoutes) or a custom Python add-on | NodeOSC maps OSC to any data path, and a commercial OSC Controller bundles python-osc. The Blender Studio "OSC Live Puppeteering Demo" shows face-driven control.\[59\]\[60\]\[61\]\[62\] | **High.** 3D orbit, sculpt and puppeteering from hand pose. |
| **Figma** | Development plugin whose UI iframe opens a WebSocket to a localhost bridge | Figma docs: the main thread can access the scene but "not the browser APIs", and the iframe can access browser APIs. Network access is controlled by `networkAccess.allowedDomains`. "There is no public API to auto-launch a plugin from outside Figma" (community bridge).\[63\]\[64\]\[65\] | **Medium.** The user must start the plugin by hand each session. |
| **Final Cut Pro** | Keyboard shortcuts from a custom command set (via CGEvent), FCPXML, Workflow Extensions | FCP "has no scripting API and no macro recorder", and as of Nov 2026, FCP 13.0 has "no API that lets an outside program edit an open timeline". CommandPost drives FCP through shortcuts and notes that "FCP keyboard shortcuts require the app to be frontmost".\[66\]\[67\]\[68\] | **Medium.** Jog and shuttle via J/K/L and shortcuts work; deep control does not. |
| **Keynote / Music** | AppleScript / Shortcuts (Apple Events) | Not researched in this pass. Both are long-standing scriptable apps (inference from general knowledge). They need the Automation (Apple Events) permission. | **Medium.** Swipe-to-advance slides and pinch for volume are trivial, but the Apple Events round trip is slower than key events (one developer reports 40–80 ms, unverified).\[69\] |
| **Maps** | Pinch/rotate gesture events + scroll | No scripting route found. Maps responds to magnify and rotate NSEvents, so it depends on the private gesture path. | **High** visually, high breakage risk. |
| **Xcode previews** | None found | No external control route found. Treat as an ordinary app driven by pointer and scroll. | Low |

### 5. Display timing and the cursor

**Documented or measured by others**
- `CAMetalDisplayLink`'s `preferredFrameLatency` accepts only 1.0 or 2.0 (it clamps at 2). In windowed mode, 1 is ignored: xgpui issue #394 measured the same 41.6 ms lead at 120 Hz with the default and with `preferredFrameLatency = 1`, and frameclock PR #9 found "No difference" between 1 and 2 (41.6 ms windowed, 16.3 ms full screen).
- Measured on an M2 Max running the macOS 27 beta:
  - At 60 Hz, a windowed `CAMetalDisplayLink` targets frames 3 refreshes (49.8 ms) ahead of its callback.\[70\]
  - At 120 Hz the lead is 41.5 ms (5 refreshes), with 5.6% missed refreshes.\[70\]
  - Apple notes that "the final latency may be bigger … for windowed modes on macOS."\[70\]
- The Skathi project measured command → captured frame:\[71\]
  - 37.0 ms p50 with `CAMetalDisplayLink`\[71\]
  - 13.6 ms with no link (`nextDrawable` + `presentDrawable` straight from the command)\[71\]
  - 6.9 ms with `displaySyncEnabled = false` (tearing not checked)\[71\]
- The Corta terminal measured 85.8 ms key-to-glass with its display-link driver against 34.3 ms on demand.\[72\]

**Inference (no primary source found)**
- The macOS system cursor is composited by WindowServer, likely as a hardware cursor plane. It moves when the HID or `CGEvent` arrives, independently of any app's render loop, so it should beat any app-drawn overlay by one or more frames.
- **Recommendation:** let the *system cursor* be the pointer and post moves at 120 Hz (one per ProMotion frame). Draw the depth ring, hover halo and pinch-progress affordances in a transparent, click-through overlay window rendered on demand (`nextDrawable` + present on input arrival), not paced by `CAMetalDisplayLink`.
- You can change the system cursor's look with `NSCursor` only while your own app is frontmost. Changing the global cursor image requires private APIs. This is an inference; we did not verify it in this research.
- **Measure it yourself.** The iPhone's 240 fps camera can film the MacBook screen and a fingertip together. Count frames from the hand-motion onset to the cursor motion (4.2 ms resolution), and compare the system cursor with your overlay.

## Decision Table

| Capability | Mechanism | Injection latency | Permission / entitlement | Breakage risk | Source basis |
|---|---|---|---|---|---|
| Pointer move | `CGEventPost` `kCGHIDEventTap`, `mouseMoved`/`leftMouseDragged`, HIDSystemState source | 0.008–0.017 ms median idle; 21.9 ms median under WindowServer contention | PostEvent (27.3+: System & App Protection Override, beta) | Low (public API); permission-pane churn | Quartz Event Services docs; RustDesk #16955; VoiceiQ PR #75 |
| Click / drag | `CGEventPost` down/up/dragged, with `kCGMouseEventClickState` for double-clicks | Same | PostEvent | Low | Apple docs |
| Scroll + momentum | `CGEventCreateScrollWheelEvent2` + fields 88/99/123; self-generated momentum | Same | PostEvent | Low–medium (phases increasingly required) | Flutter embedder tests; jackstay #93; opendisplay #372 |
| Pinch-zoom / rotate | Private CGS type 29, field 110 = zoom (8) / rotate, 113 value, 132 phase; on macOS 27 attach `IOHIDEvent` | Same | PostEvent | **High** (broke on macOS 27) | WebKit SPI header; expo/exact #2411; MMF #1871 |
| Spaces / Mission Control swipe | Private Dock swipe (type 30, HID type 23, fields 123/124/129/132) | Same | PostEvent | **High** | iss.c; InstantSpaceSwitcher; MMF #1871 |
| Spaces / Mission Control (fallback) | Ctrl-arrow symbolic hotkeys via `CGEventPost` | Same | PostEvent | Low (user can remap) | Karabiner notes (fn caveat) |
| Window move/resize | `AXUIElementSetAttributeValue` position/size | Not measured; can stall in Chromium apps unless `AXEnhancedUserInterface` is toggled | Accessibility (not sandboxable) | Low–medium | Rectangle #912; Hammerspoon2 #277 |
| Window hit-test | `AXUIElementCopyElementAtPosition` + `CGWindowListCopyWindowInfo` | Not measured | Accessibility; Screen Recording for titles/captures | Low | AX docs; ModMove source |
| Press control | `AXUIElementPerformAction` | Not measured | Accessibility | Low | AX docs |
| Create/move Spaces, window→Space | yabai scripting addition | — | **SIP partially disabled** | Very high; unacceptable for users | yabai wiki |
| Real HID pointer/keyboard | DriverKit virtual HID (Karabiner) | Not published | 5 DriverKit entitlements + system extension approval + root daemon | Medium | Karabiner-DriverKit-VirtualHIDDevice README |
| Native direct touch (macOS 27) | Virtual HID digitizer with `displayUUID` | Not published | `com.apple.developer.hid.virtual.device` (development signing only, per Vibepollo) | High; undocumented | Vibepollo #775; glasses666 |
| Per-app control | CoreMIDI, OSC/UDP, Figma plugin WebSocket, AppleScript | MIDI/OSC local: sub-ms (inference); Apple Events slower | None (MIDI/OSC); Automation (Apple Events) | Low | Apple Logic docs; NodeOSC; Figma docs |
| Overlay affordances | Transparent window, `nextDrawable` + present on demand | 13.6 ms vs 37.0 ms with `CAMetalDisplayLink` | None | Low | Skathi #32; metal-display-link-pacing |

## Recommended Architecture

1. **iPhone → Mac transport (existing).** Keep 240 Hz packets. On the Mac, run the Kalman predictor at packet rate, but **resample to the display**: one injected pointer event per ProMotion frame (120 Hz), predicted to the frame's expected scan-out time.
2. **Injector daemon (Developer ID, notarised, hardened runtime, not sandboxed).**
   - Use a dedicated real-time-priority thread with its own `CGEventSource(stateID: .hidSystemState)`.
   - Post at `kCGHIDEventTap`.
   - Watch posting health: tap your own events with a listen-only session tap and raise an alert if posted events stop arriving. This guards against the silent drops reported on 27.3.
3. **Gesture translator** (one module per output class):
   - *Pointer/click/drag:* public CGEvents. Map pinch-down/up to `leftMouseDown`/`Up`, and add hysteresis to absorb your known 1 cm false-pinch problem.
   - *Scroll:* phase-correct events. On pinch-release with velocity, emit your own momentum stream (exponential decay tuned to match the trackpad).
   - *Magnify/rotate/swipe:* the private gesture module, with a macOS-version switch (legacy fields ≤ 26; attached `IOHIDEvent` ≥ 27), behind a feature flag with automatic fallback to shortcuts if an event-tap self-test sees no effect.
4. **Window layer.** Use AX for grab, move and resize, `CGWindowList` for z-order, and the `AXEnhancedUserInterface` toggle. No SIP-dependent features.
5. **App adapters.** A frontmost-app watcher (`NSWorkspace`) switches profiles: Logic (virtual MIDI + OSC), Blender (OSC), Figma (localhost WebSocket plugin), Keynote/Music (AppleScript), FCP (command-set shortcuts).
6. **Feedback layer.** Keep the system cursor for position. Add a click-through overlay drawn on demand for depth and pinch state, plus iPhone Taptic or AirPods audio ticks for confirmations.
7. **Research branch.** A development-signed virtual HID touchscreen helper (Vibepollo pattern: separate helper owns the entitlement, socket to the main app) to test whether "direct touch from the air" feels closer to Vision Pro.\[24\] Do not ship it until Apple grants the entitlement for distribution.

## Ranked Shortlist

| Rank | Build | Expected effect | Effort | Main risk |
|---|---|---|---|---|
| 1 | Public-CGEvent pointer/click/drag at 120 Hz with per-frame prediction, plus a permission and self-test UI | Everything system-wide works, with sub-ms injection | 2–4 days | 27.3 permission move silently dropping events |
| 2 | Phase-correct scroll with your own momentum | Native-feeling scroll, rubber-banding, swipe-back in Safari | 2–3 days | Momentum tuning; apps that ignore synthetic momentum |
| 3 | 240 fps iPhone-camera latency rig + on-demand overlay (no `CAMetalDisplayLink`) | Real numbers; saves 20–35 ms versus a display-link overlay | 2–3 days | Overlay steals clicks if not click-through |
| 4 | Private pinch-zoom/rotate + Dock-swipe module with shortcut fallback | The "Vision Pro" moments: zoom Maps, swipe Spaces | 1–2 weeks | **Breaks on major OS updates** (it did on 27) |
| 5 | AX "grab the window under my hand" move/resize | Strong demo; robust | 1 week | Chromium `AXEnhancedUserInterface` stalls; immovable windows |
| 6 | Logic (MIDI/OSC) and Blender (OSC) adapters | Most native-looking per-app demos | 3–5 days each | Logic accepts only predefined OSC paths |
| 7 | Virtual HID touchscreen experiment (dev-signed) | Possibly real direct touch with system gestures | 1–2 weeks | Development-only entitlement; undocumented `displayUUID` contract |
| 8 | DriverKit virtual HID (Karabiner-style) | Only fixes fn-key edge cases | Weeks + Apple approval | Entitlement denial; installer friction; little user-visible gain |

## Caveats

- Many 2026 findings (macOS 27 gesture breakage, the 27.3 permission pane, virtual touchscreen behaviour) come from GitHub issues, PRs and forum posts, not from Apple documentation. Some were written with AI assistance.\[24\] Verify each on your own macOS build.
- We found no primary-source measurement of system-cursor latency against an overlay, of AX call latency, or of DriverKit/CoreHID injection latency. The rankings above treat those as unknowns to measure with the iPhone rig.
- Keynote, Music, Maps, Xcode previews, ScreenCaptureKit and Stage Manager were covered only lightly. Statements about them are marked as inference.
- The CGS field numbers are undocumented and differ by event type (field 123 means "momentum phase" on scroll events and "swipe motion" on gesture events). Treat every private constant as version-specific.

## Sources

1. [Paste on macOS 27.3: ask for the posting grant and fail visibly by Srini-B · Pull Request #75 · Srini-B/voiceiq-dictation · GitHub](https://github.com/Srini-B/voiceiq-dictation/pull/75)
2. [Privacy & Security](https://developer.apple.com/forums/topics/privacy-and-security)
3. [Spaces & Mission Control click-and-drag broken on macOS 27 beta \[bug\]](https://github.com/noah-nuebling/mac-mouse-fix/issues/1871)
4. [Quartz Event Services](https://developer.apple.com/documentation/coregraphics/quartz-event-services)
5. [Accessibility, Windows, and Spaces in OS X](https://ianyh.com/blog/accessibility-windows-and-spaces-in-os-x/)
6. [Кварцевая ссылка служб события](https://spec-zone.ru/RU/OSX/documentation/Carbon/Reference/QuartzEventServicesRef/index.html)
7. [CGEventSourceStateID.hidSystemState](https://developer.apple.com/documentation/coregraphics/cgeventsourcestateid/kcgeventsourcestatehidsystemstate?preferredLanguage=occ)
8. [macos-core-frameworks - Macos AI Agent Skill](https://skills.lc/johnlindquist/script-kit-next/johnlindquist-script-kit-next-opencode-skill-macos-core-frameworks-skill-md)
9. [\[macOS host\] An active session slows CGEventPost system-wide; serialized mouse posts then lag by seconds · Issue #16955 · rustdesk/rustdesk · GitHub](https://github.com/rustdesk/rustdesk/issues/16955)
10. [Can a sandboxed event-tap keyboard utility pass Mac App Store review? · Issue #32 · jamestran1/bogopali · GitHub](https://github.com/jamestran1/bogopali/issues/32)
11. [What replaced CGEventPost in my Stream Deck daemon · Nick Liu - Software Engineer](https://www.nick-liu.com/posts/tahoe-hotkey-dead-end/)
12. [Accessibility Permission In Sandbox For Keyboard](https://developer.apple.com/forums/thread/789896)
13. [Title: Clipboard manager rejected under Guideline 2.4.5 for using CGEvent.post — what is the correct approach?](https://developer.apple.com/forums/thread/820594)
14. [macOS application hangs if accessibility changed while using CGEventTap](https://developer.apple.com/forums/thread/735204)
15. [Touchscreen Gestures: Mac multi-touch on capable screens](https://www.touchscreengestures.com/)
16. [app-store-review-agent/references/guidelines at main · blitzdotdev/app-store-review-agent · GitHub](https://github.com/blitzdotdev/app-store-review-agent/tree/main/references/guidelines)
17. [Apple App Store Review Guidelines](https://manuals.plus/m/e5a9c75815b0e843900d85f76c9834d7183c8c05328d70d0ed95c5aafb56ddc7)
18. [Apple Silicon / M1: build with Xcode 27, fix haptics, brightness and media keys by Louitz · Pull Request #480 · Toxblh/MTMR · GitHub](https://github.com/Toxblh/MTMR/pull/480)
19. [Karabiner-Elements/DEVELOPMENT.md at main · pqrs-org/Karabiner-Elements · GitHub](https://github.com/pqrs-org/Karabiner-Elements/blob/main/DEVELOPMENT.md)
20. [GitHub - pqrs-org/Karabiner-DriverKit-VirtualHIDDevice · GitHub](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice)
21. [Required macOS settings - Karabiner-Elements - pqrs.org](https://karabiner-elements.pqrs.org/docs/manual/misc/required-macos-settings/)
22. [HIDVirtualDevice](https://developer.apple.com/documentation/corehid/hidvirtualdevice)
23. [App review rejection due to accessibility](https://developer.apple.com/forums/thread/820676)
24. [feat(macos): add a native touchscreen for macOS 27 and fix host hangs and restart crashes by benjweaver · Pull Request #775 · Nonary/Vibepollo](https://github.com/Nonary/Vibepollo/pull/775)
25. [cua/blog/inside-macos-window-internals.md at main · trycua/cua · GitHub](https://github.com/trycua/cua/blob/main/blog/inside-macos-window-internals.md)
26. [Trackpad scroll as a pan gesture (fingers down, moving, lifted) in the macOS and Windows windows, with the OS momentum left to Compose's fling · Issue #372 · thisisthepy/compose-multiplatform-core-extended · GitHub](https://github.com/thisisthepy/compose-multiplatform-core-extended/issues/372)
27. [Scrolling from a mouse is not a gesture, so touch surfaces barely move · Issue #202 · jtjones09/grabbr-hops · GitHub](https://github.com/jtjones09/grabbr-hops/issues/202)
28. [Trackpad-like scrolling: scroll phases and momentum · Issue #372 · peetzweg/opendisplay · GitHub](https://github.com/peetzweg/opendisplay/issues/372)
29. [fix: macOS 26 scroll — restore via a phased trackpad gesture by yurafuru1122 · Pull Request #52 · ShawnPana/phone-harness · GitHub](https://github.com/ShawnPana/phone-harness/pull/52)
30. [Carry scroll phases and momentum on scroll events · Issue #90 · flotilla-org/jackstay · GitHub](https://github.com/flotilla-org/jackstay/issues/90)
31. [Flutter macOS Embedder: shell/platform/darwin/macos/framework/Source/FlutterViewControllerTest.mm Source File](https://api.flutter.dev/macos-embedder/_flutter_view_controller_test_8mm_source.html)
32. [Design scroll phases, momentum and device inversion by flotilla-crew\[bot\] · Pull Request #93 · flotilla-org/jackstay · GitHub](https://github.com/flotilla-org/jackstay/pull/93)
33. [InstantSpaceSwitcher/Sources/ISS/ISS.c at main · jurplel/InstantSpaceSwitcher · GitHub](https://github.com/jurplel/InstantSpaceSwitcher/blob/main/Sources/ISS/ISS.c)
34. [macOS Spaces Support Without Disabling SIP](https://shiftplus.app/blog/macos-spaces-without-disabling-sip/)
35. [WebKit/Tools/TestRunnerShared/spi/CoreGraphicsTestSPI.h at main · WebKit/WebKit · GitHub](https://github.com/WebKit/webkit/blob/main/Tools/TestRunnerShared/spi/CoreGraphicsTestSPI.h)
36. [iss/iss.c at master · joshuarli/iss · GitHub](https://github.com/joshuarli/iss/blob/master/iss.c)
37. [macOS agent: tap … pinch … at x y gives the node's wheel screen points, not the node's offsets · Issue #2411 · expo/exact](https://github.com/expo/exact/issues/2411)
38. [Option to Remove Space Animation · Issue #5555 · lwouis/alt-tab-macos · GitHub](https://github.com/lwouis/alt-tab-macos/issues/5555)
39. [Wacom Driver Fix - Fixes the Wacom Bamboo, Graphire, Intuos 1+2+3 and Cintiq 1st gen tablet drivers for macOS Catalina, Big Sur, Monterey (including M1 macs) - (wacom-driver-fix)](https://opensourcelibs.com/lib/wacom-driver-fix)
40. [Wacom Driver Fix](https://awesomeopensource.com/project/thenickdude/wacom-driver-fix?mode=...)
41. [macOS: touchscreen support (MacBook Pro PROLED XDR, macOS 27 gesture-recognizer touch) · Issue #892 · NucleusFramework/Nucleus · GitHub](https://github.com/NucleusFramework/Nucleus/issues/892)
42. [Touch on Mac for Developers: 36 Points, Recognizers, Sidecar](https://blakecrosley.com/blog/touch-on-mac-for-developers)
43. [GitHub - chill1Penguin/macos-xeneon-edge-multitouch: Enable multitouch functionality for the Corsair Xeneon Edge display · GitHub](https://github.com/chill1Penguin/macos-xeneon-edge-multitouch)
44. [macOS host: native macOS 27 touch and virtual display (offering a PR) · Issue #737 · Nonary/Vibepollo](https://github.com/Nonary/Vibepollo/issues/737)
45. [Release Vibepollo 2.23.1 (Nightly) · Nonary/Vibepollo · GitHub](https://github.com/Nonary/Vibepollo/releases/tag/2.23.1)
46. [GitHub - glasses666/macos27-external-touch: Reverse-engineering macOS 27 external touchscreen support: hidden feature flag, HID digitizer recognition, and the displayUUID gate.](https://github.com/glasses666/macos27-external-touch)
47. [Fix window tiling and Swish gestures broken by isMovable=false by lederniermagicien · Pull Request #2602 · manaflow-ai/cmux · GitHub](https://github.com/manaflow-ai/cmux/pull/2602)
48. [ModMove/ModMove/AccessibilityElement.swift at main · keith/ModMove · GitHub](https://github.com/keith/ModMove/blob/main/ModMove/AccessibilityElement.swift)
49. [Repositionning and resizing windows is super slow for Chrome · Issue #912 · rxhanson/Rectangle · GitHub](https://github.com/rxhanson/Rectangle/issues/912)
50. [Make hs.window's layout helpers move windows, and work around AXEnhancedUserInterface by cmsj · Pull Request #277 · cmsj/Hammerspoon2 · GitHub](https://github.com/cmsj/Hammerspoon2/pull/277)
51. [developer.apple.com](https://developer.apple.com/forums/thread/659755)
52. [\[Bounty\] Answer the 2 linked question(s) · Issue #3727 · Ikalus1988/MisakaNet · GitHub](https://github.com/Ikalus1988/MisakaNet/issues/3727)
53. [Disabling System Integrity Protection · asmvik/yabai Wiki · GitHub](https://github.com/asmvik/yabai/wiki/Disabling-System-Integrity-Protection)
54. [Yabai is awesome. You can partially disable SIP, which I believe is required sin...](https://news.ycombinator.com/item?id=24246052)
55. [09 - Transparent terminal with yabai in macOS](https://linkarzu.com/posts/2024-macos-workflow/setup-yabai/)
56. [Automatic MIDI controller assignment in Logic Pro for Mac - Apple Support](https://support.apple.com/guide/logicpro/automatic-midi-controller-assignment-lgcp605020b0/mac)
57. [Use controller assignments Expert view in Logic Pro for Mac - Apple Support (MD)](https://support.apple.com/en-md/guide/logicpro/ctls71c3162b/mac)
58. [Logic Pro Interface in DeviceJockey](https://devicejockey.de/?page_id=1922)
59. [OSC Controller for Blender - Real-Time Animation Over OSC - Superhive (formerly Blender Market)](https://superhivemarket.com/products/osc-controller)
60. [GitHub - maybites/NodeOSC: blender OSC addon to be used with nodes · GitHub](https://github.com/maybites/NodeOSC)
61. [Blender + OSC Live Puppeteering Demo](https://studio.blender.org/blog/blender-osc-live-puppeteering-demo/)
62. [GitHub - JPfeP/AddOSC: OSC support for Blender · GitHub](https://github.com/JPfeP/AddOSC)
63. [GitHub - Sabir59/auto-dev · GitHub](https://github.com/Sabir59/auto-dev)
64. [How Plugins Run](https://developers.figma.com/docs/plugins/how-plugins-run)
65. [Plugin Manifest](https://developers.figma.com/docs/plugins/manifest)
66. [Final Cut Pro Automation: Tools and Methods (2026)](https://www.activepieces.com/blog/final-cut-pro-automation-tools-and-methods-2026)
67. [Add MCP Server for AI-Powered Final Cut Pro Automation by elliotttate · Pull Request #3514 · CommandPost/CommandPost · GitHub](https://github.com/CommandPost/CommandPost/pull/3514)
68. [Can Claude or ChatGPT Edit in Final Cut Pro?](https://www.heyeddie.ai/learn/eddie/claude-chatgpt-final-cut-pro)
69. [Shipping Global Keyboard Shortcuts on macOS Sandbox — The Part Apple Doesn't Document](https://www.quicopy.com/blog/macos-sandbox-keyboard-shortcuts)
70. [GitHub - rrva/metal-display-link-pacing: Minimal macOS app measuring CAMetalDisplayLink / nextDrawable frame pacing: on-screen frame rate, missed refreshes, and display-link lead · GitHub](https://github.com/rrva/metal-display-link-pacing)
71. [macOS: the window's CAMetalDisplayLink targets every frame 5 refreshes ahead, most of a surface's present-to-screen time · Issue #32 · argon-chat/skathi · GitHub](https://github.com/argon-chat/skathi/issues/32)
72. [Make a keystroke's echo reach the glass as fast as Ghostty's, by default · Issue #337 · noah-qin/Corta · GitHub](https://github.com/noah-qin/Corta/issues/337)
