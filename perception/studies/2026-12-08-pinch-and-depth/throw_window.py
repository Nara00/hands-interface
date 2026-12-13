"""Where should the window that a throw's velocity is read from end, and how long should it be?
The 19 scripted throws of take demo3d-a, both tracker streams, direction error against the spoken direction.
Development observation: the same 19 throws by one person; nothing here is a validation."""
import sys
sys.path.insert(0, "scripts")
import eval_throws as E

def stats(spec, extra):
    r = E.run(spec, extra)
    a = [t["angle_from_asked_deg"] for t in r["throws"] if "angle_from_asked_deg" in t]
    sp = [t["speed_m_s"] for t in r["throws"] if "speed_m_s" in t]
    by = {}
    for t in r["throws"]:
        if "angle_from_asked_deg" in t: by.setdefault(t["segment"], []).append(t["angle_from_asked_deg"])
    return len(a), sum(a) / len(a), max(a), sorted(a)[len(a) // 2], sum(sp) / len(sp), {k: round(sum(v) / len(v), 1) for k, v in by.items()}

if __name__ == "__main__":
    for window in (0.10, 0.15, 0.20):
        for lead in (0.0, 0.01, 0.02, 0.03, 0.04, 0.06):
            row = []
            for spec in ("demo3d-a:track-swift-ane.acrec", "demo3d-a"):
                n, mean, worst, med, speed, by = stats(spec, ["--set", f"releaseLead={lead}", "--set", f"releaseWindow={window}"])
                row.append(f"n {n} mean {mean:5.1f} median {med:5.1f} worst {worst:5.1f} speed {speed:.2f}")
            print(f"window {window*1000:3.0f} ms  lead {lead*1000:2.0f} ms | swift: {row[0]} | python: {row[1]}", flush=True)
    n, mean, worst, med, speed, by = stats("demo3d-a:track-swift-ane.acrec", [])
    print("default by direction:", by)
    n, mean, worst, med, speed, by = stats("demo3d-a:track-swift-ane.acrec", ["--set", "releaseLead=0.02"])
    print("lead 20 by direction:", by)
