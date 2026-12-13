#!/bin/zsh
# Sign the built app with this Mac's own "Apple Development" certificate, so that what macOS has been told
# about it (Accessibility for the hand on the Mac, camera, microphone, speech) is still true after a rebuild.
#
#   ./sign.sh [path to AirControlLab.app]        (run.sh calls it after building)
#
# Why: an ad-hoc signature identifies the app by the hash of its code, which every build changes. A permission
# given to one build then stays listed, switched on, in System Settings for a build that no longer exists,
# and the build that asks is refused (2026-12-09, the first live try of the hand on the Mac). Signed with a
# certificate the app is "this bundle identifier, signed by this developer", which a rebuild does not change.
#
# No identity is stored in the repository: the first valid one in the keychain is used, by its hash
# (or AIRCONTROL_SIGN_IDENTITY). Without one the app stays ad-hoc signed and everything but the permissions'
# memory works as before.
set -euo pipefail
APP=${1:-"${0:A:h}/build/Build/Products/Release/AirControlLab.app"}
ID=${AIRCONTROL_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development:/ {print $2; exit}')}
if [[ -z "$ID" ]]; then
  echo "sign.sh: no Apple Development identity in the keychain; the app stays ad-hoc signed" >&2
  exit 0
fi
codesign --force --sign "$ID" --preserve-metadata=entitlements --timestamp=none "$APP" 2>/dev/null
codesign --verify --strict "$APP"
echo "sign.sh: signed with this Mac's development identity (permissions now survive a rebuild)"
