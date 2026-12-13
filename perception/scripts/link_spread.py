"""Spread of the phone-to-Mac trip in a live recording (data/captures/live-*): send time (phone clock) against
arrival time (Mac clock), minus the best trip of each 10 s block, so the unknown clock offset and slow drift
cancel. Only the spread is read, never the trip length.  Usage: link_spread.py <live folder>...  (ledger W-1)"""
import struct, sys
import numpy as np
for d in sys.argv[1:]:
    raw = open(d + "/track.acrec", "rb").read(); assert raw[:4] == b"ACR1"
    o, seqs, sends = 4, [], []
    while o + 4 <= len(raw):
        n = struct.unpack_from("<I", raw, o)[0]; o += 4
        if o + n > len(raw): break
        p = raw[o:o + n]; o += n
        seq, cap, snd = struct.unpack_from("<IQQ", p, 8); seqs.append(seq); sends.append(snd)
    arr = np.frombuffer(open(d + "/arrivals.bin", "rb").read(), "<u8")
    m = min(len(arr), len(sends)); arr = arr[:m].astype(np.int64); snd = np.array(sends[:m], np.int64)
    dd = (arr - snd) / 1e6                      # ms, includes the unknown clock offset
    ta = (arr - arr[0]) / 1e9
    # excess over the best packet within ±5 s (removes offset and slow drift)
    blocks = (ta // 10).astype(int); ex = dd.copy()
    for b in np.unique(blocks):
        k = blocks == b; ex[k] = dd[k] - dd[k].min()
    gaps = np.diff(ta) * 1000
    q = lambda a, p: np.percentile(a, p)
    print(f"{d.split('/')[-1]}: {m} packets over {ta[-1]:.0f} s; transit above the best of its 10 s: "
          f"P50 {q(ex,50):.2f} P90 {q(ex,90):.2f} P99 {q(ex,99):.2f} max {ex.max():.0f} ms; "
          f"gaps between arrivals >20 ms: {(gaps>20).sum()}, >50 ms: {(gaps>50).sum()}, longest {gaps.max():.0f} ms; "
          f"seq lost: {int((np.diff(np.array(seqs[:m],np.int64))-1).clip(0).sum())}")
