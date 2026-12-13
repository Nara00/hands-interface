"""Follow one Desk launch. A slow or broken CoreDevice copy must not silence the terminal."""
import json
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def watch(device, bundle, run):
    with tempfile.TemporaryDirectory() as folder:
        dest = Path(folder) / "surface-live.json"
        command = ["xcrun", "devicectl", "device", "copy", "from", "--device", device,
                   "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                   "--source", "Documents/surface-live.json", "--destination", str(dest)]
        start = changed = time.monotonic()
        last = copy = None
        try:
            while True:
                # At most one copy in flight. Report once a second even if devicectl hangs.
                tick = time.monotonic()
                if copy is None:
                    if dest.exists():
                        dest.unlink()
                    copy = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    requested = tick
                time.sleep(max(0, tick + 1 - time.monotonic()))
                now = time.monotonic()
                row = None
                if copy.poll() is None:
                    if now - requested >= 5:
                        copy.kill()
                        copy.wait()
                        copy = None
                else:
                    if copy.returncode == 0:
                        try:
                            row = json.loads(dest.read_bytes())
                        except (OSError, ValueError):
                            pass
                    copy = None

                if not isinstance(row, dict) or "run" not in row:
                    line = "Phone status unavailable (CoreDevice). Retrying. Check Desk on the Mac."
                elif row["run"] != run:
                    if last is not None:
                        print("Desk stopped or replaced by another run.")
                        return 0
                    line = f"Waiting for {run} to start on the phone."
                else:
                    if row != last:
                        changed, last = now, row
                    if now - changed >= 3 and row.get("state") == "running":
                        line = f"Phone status stale for {int(now - changed)} s. Check ACProbe. Still polling."
                    else:
                        # Lead with the readable line while retaining the existing JSON counters.
                        fields = {"status": row.get("status"), **row}
                        line = "ACPROBE_SURFACE " + json.dumps(fields, separators=(",", ":"), ensure_ascii=False)
                    if row.get("state") in ("finished", "error", "stopped"):
                        print(line)
                        return int(row["state"] == "error")
                print(line, flush=True)
                if last is None and now - start >= 30:
                    print("Launch unconfirmed. Check the installed build and resume with surface.sh watch " + run,
                          file=sys.stderr)
                    return 1
        finally:
            if copy is not None and copy.poll() is None:
                copy.kill()
                copy.wait()


if __name__ == "__main__":
    try:
        sys.exit(watch(*sys.argv[1:]))
    except KeyboardInterrupt:
        print("\nDetached from phone status. Use surface.sh stop to end Desk.")
