# Desk link review, 12 December 2026

P0 #3 · **unbuilt / untried on the phone**

The two reported CoreDeviceError 3 messages establish that the Mac lost its console.
They leave open whether ACProbe exited or the Mac stopped receiving UDP. The launch,
the status read and the stream can fail independently.

## Findings and changes

| Failure mode | Change |
| --- | --- |
| `surface.sh` followed `--console` through a filter ending in `\|\| true`. Losing the console ended all observation, and even a failed launch could look successful. Retrying that command would terminate the current app. | Launch once without a console. Show launch errors and fail on ordinary errors. For a lost launch acknowledgement, look for the same run ID. Only a new start or explicit `stop` uses `--terminate-existing`. |
| Desk printed ticks and wrote a result only on return. An endless run has no final result to pull. `stream.sh` can pull StreamProbe's ten-second summary on exit, and `probe.sh run` polls for completed results after its console ends. Neither provides live Desk status. | `SurfaceProbe.swift` atomically replaces `Documents/surface-live.json` at startup, each tick, and on completion or error. Keeping one file outside the numbered results avoids an extra result in `probe.sh`. `ACProbeApp.swift` displays the current line on the phone and publishes an idle marker on `surface.sh stop`. |
| CoreDevice can also drop or hang during a file copy. The last good file can outlive the app. | `surface_status.py` checks the run ID, uses a fresh destination for each read, allows one copy at a time and kills a stalled copy after five seconds. It reports unavailable reads and flags an unchanged running row after three seconds. Once the run is seen, polling continues through outages until the run ends, is replaced, or the operator detaches. An unconfirmed start times out after 30 seconds with a watch command. |
| Both probes use `SensorLink`. It retries failed connections and browsers, follows Bonjour changes and rebuilds a ready flow when previously received pings stop. A waiting connection, stalled browse or locally ready socket that never got its first ping can escape that watchdog. | Desk uses a single six-second timeout from link start or the last Mac ping. It replaces just the link, including Bonjour discovery or resolution of the original host and port. The shared failure retries remain enabled. The Desk timeout replaces the shared stale-ping timer's decision for this instance only. No interface is forced. |
| Both ACS1 packets and JPEGs use `sendPreview`. Its success means the datagram was queued. Asynchronous errors can still follow. | The inference and preview threads take a locked reference to the current link. The probe thread stops the old one outside that lock. Frames continue through inference with the same sequence counter. Unsent frames are discarded. The status distinguishes local readiness, recent Mac pings, queued frames, send errors and link restarts. |

Air Control Lab pings active senders every 250 ms. After two seconds of silence the
phone reports no recent ping even if UDP is locally ready. A ping confirms return
traffic, not acceptance of any particular frame. Check the Mac's Desk view for that.
A receiver that never pings will trigger repeated reconnects. A new UDP flow can
also look like a new sender to the Mac and start a new recording.

## What to try on the phone

1. Install the updated ACProbe with `apps/ACProbe/probe.sh build`. Keep the phone
   unlocked and ACProbe in front. Start the Mac's iPhone source and open Desk.
2. Run `apps/ACProbe/surface.sh`, grant permissions and note the run ID. Check for
   advancing `t`, nonzero `sent_fps`, recent pings and a live Desk view.
3. Press Ctrl-C, then run `apps/ACProbe/surface.sh watch <run-id>`. Check that
   elapsed time continues. Interrupt CoreDevice access and restore it. Compare the
   terminal with the phone's status line and the Mac view during the interruption.
4. With only one available network path, interrupt it for at least ten seconds.
   Restore it without relaunching. Look for `link_restarts` to rise, pings to
   return and the Desk view to resume under the same phone run ID. Try Wi-Fi and
   the cable separately, then try starting before the Mac listener is available.
   Repeat with `host=<mac>.local,preview=0` and record the outage and recovery times.
5. Check that `apps/ACProbe/surface.sh stop` leaves the app idle and ends the
   monitor. Try `seconds=10` for normal completion. A killed or suspended app
   needs operator attention. The monitor never restarts it automatically.

## Local checks

- `zsh -n` passed for all five ACProbe scripts. Eight cases using a fake `xcrun`
  exercised device selection, launch failure and invalidation, status loss, a hung
  copy, stale data, recovery, detach, watch, stop and terminal states.
- ACProbe Swift sources passed `swiftc -typecheck` against the local iPhoneOS SDK.
  There were SDK macro and existing `CaptureProbe.swift` concurrency warnings.
  A temporary Swift harness exercised the send and tick methods with a fake clock
  and link for both target types. This did not exercise real network transitions.
- `tools/check.sh` failed in an isolated Mac and package source copy. The sandbox
  blocked SwiftPM manifest loading. All 112 selected package tests passed separately
  with SwiftPM's nested sandbox disabled. The Mac build did not complete and the
  recording-dependent self-test was skipped. No recordings or models were used.
