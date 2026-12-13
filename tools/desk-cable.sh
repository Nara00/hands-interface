#!/bin/zsh
# Launch a local Desk session. No Bonjour or wireless fallback.
# --check inspects the Mac side only and never opens either app.
set -euo pipefail
ROOT=${0:A:h:h}
cd "$ROOT"
app=${AIRCONTROL_DESK_APP:-"$ROOT/apps/AirControlLab/build/DeskObjects/AirControlLab.app"}
port=47474
fail() { print -ru2 -- "$1"; exit 1; }
[[ -x "$app/Contents/MacOS/AirControlLab" ]] || fail "Build Desk first. See docs/desk-demo.md."
if /usr/sbin/lsof -nP -iUDP:47475 >/dev/null 2>&1; then
    fail "Close Air Control DEMO first. It takes the phone camera when USB connects."
fi
iface=$(/usr/sbin/networksetup -listallhardwareports | awk '/^Hardware Port: iPhone USB$/ {found=1; next} found && /^Device:/ {print $2; exit}')
[[ -n "$iface" ]] || fail "No iPhone USB interface. Connect and unlock a trusted iPhone."
host=$(/sbin/ifconfig "$iface" | awk '$1=="inet" && $2 ~ /^169\.254\./ {print $2; exit}')
[[ -n "$host" ]] || fail "No local USB address yet. Connect and unlock the iPhone, then try again."
print -- "Desk over USB · $iface · $host · UDP $port"
[[ "${1:-}" != "--check" ]] || exit 0
if /usr/sbin/lsof -nP -iUDP:$port >/dev/null 2>&1; then
    fail "A Desk session is already using UDP $port. Close it before relaunching."
fi
open -n --env AIRCONTROL_DESK_ADDRESS="$host" --env AIRCONTROL_PORT="$port" \
    --env AIRCONTROL_DESK_SETUP=1 --env AIRCONTROL_NO_RECORD=1 "$app" \
    --args --repo "$ROOT" --source net --screen surface --desk-off
for n in {1..80}; do
    if /usr/sbin/lsof -nP -iUDP:$port 2>/dev/null | grep -Fq "$host:$port"; then
        exec apps/ACProbe/surface.sh "host=$host,port=$port,cable=1,preview=8,preview_w=960,preview_q=0.65"
    fi
    sleep 0.15
done
fail "The Mac did not start its USB listener. ACProbe was not launched."
