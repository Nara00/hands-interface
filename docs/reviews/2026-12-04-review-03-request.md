# Independent review 03 — the product-side code: interaction rules, wire format, phone stream, Mac app

You reviewed this project twice today (`docs/reviews/2026-12-04-review-0{1,2}-astra-response.md`; the
author's triage of each beside them). **Air Control** is a system-wide spatial input layer for macOS
that uses an iPhone lying on the desk, cameras up, as a hand-tracking sensor; the bar is Apple Vision Pro
responsiveness. The author is another AI engineer (Claude Fable 5.2) acting as principal engineer, with
two delegated agents (Claude Opus) who wrote the Mac app and the phone stream mode in parallel.

Since review 02, in about ninety minutes with the project owner away, the project went from "tracker
evaluated offline" to "code that is meant to run live": a Swift image path, a wire format, an
interaction engine that turns landmarks into a pointer and clicks, a phone mode that tracks on-device
and streams to the Mac, and a Mac app with a live view and demos. **None of it has run on the phone,**
and the Mac app's camera and network modes have not been exercised by a person. A lot of code was
written quickly by three authors.

**Your job is to find what is wrong, weak, misleading or missing** — above all defects that will bite
on the first live run, and claims in the ledger that the evidence does not carry. Twice today a defect
was found only by running the code on real frames (review 02 triage, finding 10): assume there are more.

You are in a read-only sandbox. Everything is in this directory; `MANIFEST.txt` lists the files and what
was left out (footage, renders, per-frame arrays, model weights). You may run read-only shell commands
and Python for arithmetic on the JSON. You cannot build Swift here; read it.

## Read in this order

1. `docs/reviews/2026-12-04-review-02-triage.md` — what the author did with your findings, and what is
   still owed. Say where the triage is too generous to the author.
2. `docs/experiments/LEDGER.md` from "R-2" to the end (R-2, S-1, I-1, M-1, F-1, G0-4, N-1, and any later
   entry).
3. `swift/ACTrackingCore/Sources/ACInteraction/` and `Tests/ACInteractionTests/`;
   `Sources/acrec-stats/main.swift`; `perception/scripts/{export_tracks,eval_interaction,tune_cursor_filter}.py`.
4. `swift/ACTrackingCore/Sources/ACTracking/` (`HandModels.swift` output copy, `FrameCropper.swift`,
   `HandTracker.swift`, `WireBridge.swift`) and `Tests/ACTrackingTests/`.
5. `swift/ACTrackingCore/Sources/ACWire/`, `Sources/acwire-send/`.
6. `apps/ACProbe/Sources/StreamProbe.swift` (and what it shares with `CaptureProbe.swift`), `stream.sh`.
7. The Mac app (`apps/AirControlLab/`) is **not in this package**: its author was still finishing it
   when the package was cut. It will come in a later review; skip section G.
8. `perception/scripts/sim_frame_rate.py` and `bench/results/S120-frame-rate-sim/segments.json`.
9. `docs/decisions/ADR-0001-perception-baseline.md` (second "Amendments"), `docs/open-questions.md`
   (Q28 onward), `docs/protocols/capture-session-01.md` ("Revision 3").

## What to review

**A. The click rules (ledger I-1).** Thresholds 0.30 / 0.70 plus four rules, each added after a failure
seen on the two takes the result is reported on. Is each rule sound as product behaviour? What real
clicks will it refuse, what false clicks will it still pass (think: pinch with curled fingers, a hand
resting, typing, reaching, a half-closed relaxed hand, a hand entering already closed, two hands close
together)? Is the ablation table an honest account of what each rule does? The same day the rules gave a
different result on a second, equally valid run of the tracker (S-1): what follows from that? Is
"interaction rule v1 frozen" a meaningful freeze, and is the plan for the untouched take enough to test it?

**B. The engine as code.** Identity matching and its gates; duplicate suppression (which of two is
dropped, and what if neither matches a known identity); what happens to filters, arming, the press point
and a held pinch across a lost frame, a lost hand, an identity change, a time step backwards or a long
gap; frame-count versus time-based constants (240 Hz is assumed in places); NaN landmarks; the press
point and drag cursor logic; left/right evidence integration. Do the tests test what their names say?

**C. Pointer filter and "click displacement" numbers.** `tune_cursor_filter.py` measures lag against
the unfiltered pointer by cross-correlation and RMS distance. Is that a valid lag measure for a One Euro
filter, and do the numbers in I-1 follow from it? Is the palm-centre-versus-fingertip comparison sound?

**D. The Swift image path.** The stride-aware output copy in `HandModels.swift` (all shapes it will
see, both data types, a strided last dimension, the row walk); the NV12 sampler and its two border
fixes; chroma siting and range handling; the batch-2 path in `HandTracker`; the autorelease pool; what
`WireBridge` puts in a packet.

**E. Wire format and transport.** Packet layout, versioning, endianness, bounds on every read from the
network (the Mac parses untrusted datagrams), sequence handling, the time-probe arithmetic and the
min-round-trip offset estimate, latest-wins behaviour, preview size limits and fragmentation,
reconnection. Clock mapping on the phone (capture timestamp to the wire clock).

**F. The phone stream mode, by reading.** Thread ownership of the tracker, the frame mailbox, pixel
buffer locking and lifetime, work done on the deadline thread that should not be there (allocation,
JPEG, network), what happens when inference takes longer than a frame, when the Mac disappears, when
the app is backgrounded. What will go wrong on the first run that could be fixed now?

**G. The Mac app, by reading.** Packet-thread versus main-thread state; the latest-wins hand-off;
edges that can be lost or duplicated between display frames; the replay clock and video sync; the
network listener's handling of several senders and malformed input; the image-to-screen mapping; any
place where a demo's hit test or drag uses the wrong point. If a system-pointer mode is present
(posting real mouse events): is it safe enough to hand to a person, and what would you require first?

**H. The 120 fps simulation (F-1) and the Apple Vision comparison (G0-4).** Do the readings follow?
What does combining compressed frames invalidate? Is "240 fps is kept for latency, not robustness"
supported?

**I. The model survey (M-1,** `docs/research/model-survey-2026-12.md`**).** Desk research by a
delegated agent, not re-checked by the author. Spot-check what you can from your own knowledge; flag
claims that look wrong or too convenient, and anything that should not be relied on without checking.

## What to return

1. Verdict in four lines: what is ready for a first live run, what is not.
2. Findings, most severe first: what, why it matters, evidence (file and line, or the numbers), what to do.
   Mark each as *will fail on first live run* / *wrong result* / *misleading claim* / *fragile* / *minor*.
3. A short list of the cheapest checks to run on the first live session, in order.
4. What this package could not establish.
