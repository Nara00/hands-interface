# Author's own list of weaknesses (written before the review; reviewer reads this last)

Ordered by how much each could change a conclusion.

1. **No footage from the target viewpoint.** Every quality statement comes from 12 public stock
   clips; one is roughly desk-level. ADR-0001 D1 and D4 rest on the assumption that this is the
   dominant unknown.
2. **No physical ground truth.** Noise, continuity, bone rigidity and model disagreement are
   proxies. The noise proxy counts real fast motion and tremor as noise; "approx mm" assumes a
   90 mm palm. Nothing measures bias or lag.
3. **On-device timing uses synthetic input and an isolated loop.** Random-noise tensors, one input
   object reused for every call (if Core ML caches a converted input, conversion cost is
   under-counted), one output element read, app in the foreground with a debugger console
   attached over Wi-Fi, thermal state "fair" during E-0006. Each cell was measured once (4-5 s);
   only one cell was repeated. No confidence intervals.
4. **The paced penalty's mechanism is inferred, not observed.** "Neural Engine waking" and "cold
   CPU cores" fit the numbers; neither was observed directly (no power-state or per-thread
   scheduling trace). The capture-loop measurement that decides whether it matters in practice has
   not been run (needs camera permission).
5. **An unexplained bimodality** in the batched call on the Mac (E-0005 result c).
6. **`live` mode does not model idle gaps** (virtual clock), so its "age" figures for Neural Engine
   trackers are optimistic relative to a real paced pipeline; this is stated in the report header
   but the numbers are still in the table.
7. **Mac timings include Python and `coremltools` marshalling**; cross-device comparison of
   absolute numbers is invalid.
8. **Detector cadence policy** is evaluated only against a model-consensus proxy, and only one
   setting (8) was tried.
9. **Apple Vision may be under-served**: default request revision and options, run from Python via
   pyobjc on the Mac. It could behave differently on the phone.
10. **Handedness** conclusion (E-0001) rests on a handful of images.
11. **Converter verification** uses random-noise inputs for the max-abs-diff figures (the
    end-to-end bit-identity on real clips in E-0005c is the stronger evidence).
12. **Track identity in the harness** is a simple position-gated assignment; "tracks created" is
    sensitive to its gate.
13. **Frames are decoded from H.264 and downsized to 1280 px** before any tracker; on the phone the
    tracker will see uncompressed sensor frames at native resolution.
14. **EgoHand facts** were gathered by a delegated agent (Claude Opus 5.5) from source and model
    cards and spot-checked; nothing was executed.
15. **Camera capture is entirely unmeasured**: sustained frame delivery, delivery delay, exposure,
    heat. The capture probe and its scripted mode are written and build, but have never run with
    camera permission, so they are untested code.
16. **Nothing downstream exists**: transport, clock sync, filtering, pinch state machine, event
    injection, and therefore any end-to-end latency number.
