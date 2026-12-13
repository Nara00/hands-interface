#!/bin/zsh
# The check to run before merging into the shared branch. A few minutes, not ten.
#
#   tools/check.sh            package tests (engine + Surface), Mac app build, one app self-test
#   tools/check.sh --quick    package tests and the build only
#
# The app self-test needs a recorded take (data/captures/air-flash/track.acrec). Takes are git-ignored (they
# are recordings of a person); without one that step is skipped and says so: ask for the file, it is
# landmarks only, no video. Prints "CHECK: PASS" or "CHECK: FAIL" last.
set -u
ROOT=${0:A:h:h}
cd "$ROOT"
fail=0
step() { print -P "%B== $1%b" }

step "package tests (ACInteraction, ACSurface)"
tests=$(cd swift/ACTrackingCore && swift test --filter 'ACInteractionTests|ACSurfaceTests' 2>&1)
echo "$tests" | grep -E "error:|Test Suite '(ACInteractionTests|ACSurfaceTests).xctest' (passed|failed)" | head -20
echo "$tests" | grep -E "Executed [0-9]+ tests" | tail -1
echo "$tests" | grep -qE "with [1-9][0-9]* failures|error:" && { echo "package tests FAILED"; fail=1; }

step "Mac app build (Release, into apps/AirControlLab/build-check)"
(cd apps/AirControlLab && xcodegen generate --quiet >/dev/null 2>&1 || xcodegen generate >/dev/null)
out=$(cd apps/AirControlLab && xcodebuild -project AirControlLab.xcodeproj -scheme AirControlLab -configuration Release \
  -derivedDataPath build-check CODE_SIGN_IDENTITY="-" build 2>&1)
echo "$out" | grep -E ": error:" | head -20
echo "$out" | grep -q "BUILD SUCCEEDED" && echo "build ok" || { echo "build FAILED"; fail=1; }

if [[ "${1:-}" != "--quick" ]]; then
  step "app self-test (engine, demos, Surface hub, editor, canvas, dispatcher)"
  TAKE=data/captures/air-flash/track.acrec
  APP=apps/AirControlLab/build-check/Build/Products/Release/AirControlLab.app/Contents/MacOS/AirControlLab
  if [[ ! -f $TAKE ]]; then
    echo "skipped: $TAKE is not on this machine (git-ignored; ask for it)"
  elif [[ $fail -eq 0 ]]; then
    tmp=$(mktemp)
    "$APP" --repo "$ROOT" --selftest "$TAKE" > "$tmp" 2>/dev/null; rc=$?
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); f=d.get("failedChecks"); print("failed checks:", f if f else "none")' "$tmp"
    [[ $rc -eq 0 ]] || fail=1
    rm -f "$tmp"
  fi
fi

[[ $fail -eq 0 ]] && echo "CHECK: PASS" || echo "CHECK: FAIL"
exit $fail
