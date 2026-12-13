# Desk demo over USB

The branch builds for macOS and generic iOS. The setup and object controls have been exercised with synthetic input. The first outstanding check is a real iPhone, a hand and a moving tripod. Leave Mac actions off until the preview is reliable.

## Prepare the two apps

Follow [SETUP.md](../SETUP.md) for Xcode, XcodeGen, the local models and phone provisioning. From the repository root, build the Mac app and keep a signed copy separate from the test build.

```sh
tools/check.sh
app=apps/AirControlLab/build/DeskObjects/AirControlLab.app
mkdir -p "$(dirname "$app")"
ditto apps/AirControlLab/build-check/Build/Products/Release/AirControlLab.app "$app"
apps/AirControlLab/sign.sh "$app"
codesign --verify --strict "$app"
```

Quit **Air Control DEMO** before plugging in the phone. Its USB watcher can take over the camera. Connect one trusted, unlocked iPhone. Install ACProbe from this branch once, including the new cable option. Keep the same exported ACPROBE_BUNDLE_ID for all commands if your team uses a custom identifier.

```sh
apps/ACProbe/probe.sh build
tools/desk-cable.sh --check
tools/desk-cable.sh
```

The check only inspects the Mac app and USB interface. The launcher needs a 169.254.x.x address on iPhone USB and UDP port 47474 free. It starts the Mac listener before ACProbe and uses the **Desk Live** layout with recording and Mac actions off. Allow Camera and Local Network on the phone. Grant the signed Mac app Accessibility for live keyboard controls. To stop the phone stream, run `apps/ACProbe/surface.sh stop`.

## First physical test

1. Put a flat, elongated card on a contrasting, uncluttered desk before startup. Keep it clear of your hand. Verify the preview matches your side of the desk and offers the object. Try **Objects** if needed. Round objects may have no measurable angle.
2. Touch the physical desk at the position of each onscreen choice with one index finger. Hold briefly until it fills, then lift between choices. Choose **Turn → App windows**. Try **Slide → ⌘ + number** and **Tap → Play / Pause** on the same object. **Shortcut** uses the Mac keyboard to record a combination for each direction.
3. Choose **Add area**, touch opposite corners and pick an action. **Finish → Edit control** lets you select a target under a menu tile. Hold four fingers of one hand on the desk for just over a second to return to setup.
4. Choose **Finish → Preview**. Check the activity log for one step per 25° turn or 4 cm horizontal slide and one tap per contact. Reverse direction. Cover and uncover the card, then introduce a second similar card. Check for unintended actions.
5. Move the tripod within the same AR session, keeping part of the desk visible. Verify actions pause, the view settles and the overlay still matches the physical targets. Recheck alignment after tracking loss or a session restart.
6. Hold four fingers to return, then deliberately hold **Finish → Go live** to save and enable Mac actions. Try with two windows in one app. Window switching uses Command and the grave accent key, so check the Mac keyboard layout and system shortcut. Switch apps cycles running apps.

For regression tests, run `tools/check.sh` and, from `swift/ACTrackingCore`, `swift test -c release --filter ACSurfaceVisionTests`. Start with `DeskControlTests` for recognition and `DeskSetup.selfCheck()` for the menu flow. Automated checks use recorded effects.
