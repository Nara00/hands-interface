#!/bin/zsh
# Generate the Xcode project, build Release (ad-hoc signed, no team) and launch Air Control Lab.
# Extra arguments go to the app, e.g.:  ./run.sh --screen board --source replay:../../data/captures/air-room
set -euo pipefail
cd "$(dirname "$0")"
/opt/homebrew/bin/xcodegen generate --quiet 2>/dev/null || xcodegen generate
xcodebuild -project AirControlLab.xcodeproj -scheme AirControlLab -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY="-" build -quiet
xcodebuild -project AirControlLab.xcodeproj -scheme aclab-send -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY="-" build -quiet
./sign.sh    # this Mac's development identity if it has one: permissions then survive a rebuild
exec build/Build/Products/Release/AirControlLab.app/Contents/MacOS/AirControlLab --repo "$(cd ../.. && pwd)" "$@"
