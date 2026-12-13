# 06 - Driving all of macOS from the air

(Paste `_context.md` above this.)

**Question.** What is the most robust and lowest-latency way for a third-party app to control macOS
system-wide from hand input: pointer, click, drag, scrolling with momentum, pinch-zoom and rotate, Mission
Control and Spaces gestures, window management, and per-app commands?

Research with primary sources (Apple documentation, WWDC, open-source projects, reverse-engineering notes):
1. **Event injection**: `CGEvent` posting (taps, sessions, HID versus annotated), IOKit HID user devices,
   DriverKit virtual HID devices (the Karabiner approach), `IOHIDPostEvent`. Latency of each, what each can
   and cannot synthesise, entitlements, permissions (Accessibility, Input Monitoring), sandbox and App Store
   rules, notarisation.
2. **Real trackpad-style gestures**: how smooth scrolling phases and momentum are encoded, how magnify,
   rotate and swipe gestures can be synthesised (private `CGSGesture` and `IOHIDEvent` digitizer events),
   which open projects do it today (BetterTouchTool-like tools, MiddleClick, Multitouch support libraries,
   Mac Mouse Fix), and how stable these have been across macOS versions.
3. **Acting on windows and UI elements directly**: Accessibility API (`AXUIElement`) for hit-testing,
   moving and resizing windows, pressing controls; ScreenCaptureKit plus window lists for "grab the window
   under my hand"; what Stage Manager, Spaces and Mission Control expose.
4. **Per-app integrations worth a demo**: Keynote, Final Cut, Logic, Blender, Figma, Maps, Music, Xcode
   previews: which have scripting, MIDI, OSC or plug-in routes that make mid-air control look native.
5. **Display timing**: measuring and minimising pointer-to-photon latency on ProMotion displays
   (`CAMetalDisplayLink`, direct-to-display, cursor overlays), and how the system cursor compares with a
   custom overlay cursor.

Deliver: a decision table (capability, mechanism, latency, permission, breakage risk, source), a recommended
architecture, and the ranked shortlist.
