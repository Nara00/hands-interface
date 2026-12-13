# Setup

From a fresh clone to the Mac app running, and (optionally) the iPhone sensor feeding it. About 20 minutes,
most of it downloads.

## Requirements

| What | Version used here | Needed for |
|---|---|---|
| macOS | 27 (the app targets 14+) | everything |
| Xcode | 27.1, opened once so it installs its components | building both apps |
| [xcodegen](https://github.com/yonaskolb/XcodeGen) | 2.45 (`brew install xcodegen`) | the `.xcodeproj` files are generated, never committed |
| [uv](https://docs.astral.sh/uv/) | 0.9 (`brew install uv`) | the hand models the iPhone app bundles; the Python research tools |
| An Apple ID signed in to Xcode (Settings › Accounts) | a free personal team is enough | installing the iPhone app |
| iPhone with LiDAR (Pro / Pro Max) on iOS 17+ | 17 Pro Max, iOS 27 | the desk sensor (Surface Mode). **Optional**: most work can be done without a phone (below) |

## 1. The Mac app (no phone needed)

```sh
git clone <repo> air-control && cd air-control
apps/AirControlLab/run.sh                    # generates the project, builds Release, launches
```

It opens on **Replay**, which needs a recorded take in `data/captures/` (git-ignored: recordings of a
person). Ask a teammate for `data/captures/air-flash/` (hand landmarks only, no video) and drop it in place.
Without it the app still runs; choose a screen in the sidebar.

First launch asks for permissions as you use things: **Accessibility** (to move the pointer: System
Settings › Privacy & Security › Accessibility), **Local Network** (to hear the phone), Microphone (knocks),
Camera (Mac camera source). If the pointer does not move after you allowed Accessibility, the permission
belongs to an older build: `tccutil reset Accessibility com.aircontrol.lab.aircontrollab` and allow it again
(`run.sh` signs with your own development certificate so this does not happen on every rebuild).

Check everything is sound: `tools/check.sh` (about 2 to 3 minutes; prints `CHECK: PASS`).

## 2. The iPhone sensor (optional)

One time on the phone: connect it by cable, trust the Mac, turn on **Developer Mode** (Settings › Privacy &
Security › Developer Mode, the phone restarts).

```sh
cd perception && uv sync && cd ..                       # fetches the hand models the phone app bundles
export ACPROBE_BUNDLE_ID=com.<yourname>.acprobe         # your Apple team cannot reuse another team's app id
apps/ACProbe/probe.sh build                             # compiles the models, builds, installs on the phone
```

The first install may need the developer trusted on the phone (Settings › General › VPN & Device
Management). Keep `ACPROBE_BUNDLE_ID` exported in every shell that runs the phone scripts (or put it in your
shell profile).

## 3. Desk mode (Surface Mode) end to end

1. Prop the phone so it sees the desk (on top of the laptop's screen works; no exact angle is needed, the
   desk should fill most of its picture). **Keep the cable plugged in and the phone unlocked**: the session
   dropped twice when it fell back to Wi-Fi.
2. Mac: `apps/AirControlLab/run.sh --source net --screen surface` (or choose **iPhone** in the sidebar and
   open **Desk**).
   Add `--workspace <name>` to open a saved layout, or omit it to reopen the last workspace you saved or opened.
   For the [three-minute demo](docs/demo-script.md), run `tools/install-stage.sh` then `AIRCONTROL_NO_RECORD=1 apps/AirControlLab/run.sh --source net --screen surface --workspace Stage`.
3. Phone: `apps/ACProbe/surface.sh` (`surface.sh stop` to stop). The first run asks on the phone for the
   camera and Local Network: allow both.
4. The strip at the top says "Desk found · 32 cm up, looking 55° down…". If it does not find the desk, the
   screen shows what the phone sees and what to change.
5. "Desk is ON" (top right) and touch the bare desk: the pointer moves. **Lay out a starter desk** adds a
   button, a volume slider and a canvas next to your hand.

Every session is kept in `data/captures/surface-<date>-<time>/surface.acsrec` (git-ignored: it holds
pictures of the person). Work one through off line:
`cd swift/ACTrackingCore && swift run -c release acsurface-dump <file> [--csv out.csv]`.

## 4. Working on Desk mode without a phone

A synthetic session (a camera that exists only as numbers, one finger tapping, a card put on the desk),
sent to the app over the loopback exactly as the phone would send it:

```sh
cd swift/ACTrackingCore
AC_WRITE_RECORDING=/tmp/desk.acsrec AC_RECORDING_SECONDS=30 swift test --filter SurfaceRecordingTests
swift build -c release --product acwire-send
# app running with --source net (step 3.2), then:
.build/release/acwire-send /tmp/desk.acsrec --host 127.0.0.1 --loop
```

A real session from a teammate's phone works the same way (ask for the file; it contains camera pictures of
a person: never commit it, never share it on).

Two copies of the app at once (one in use, one to test): start the second with
`AIRCONTROL_PORT=47481 AIRCONTROL_NO_RECORD=1` and add `--port 47481` to `acwire-send`.

## 5. Python research environment (rarely needed in the hackathon)

```sh
cd perception && uv sync --extra convert && uv run pytest
```

See `perception/` and `docs/experiments/LEDGER.md`.
