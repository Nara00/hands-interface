"""Does the precision gain make a slow drag move in fits and starts? Drawn speed against the hand's speed."""
import sys, numpy as np
sys.path.insert(0,str(__import__("pathlib").Path(__file__).resolve().parents[2]/"scripts"))
import pointer_bench as B
rng=np.random.default_rng(0)
def run(est,take,label):
    s=B.series(take,label,"mp-coreml-ane")
    if s is None: return None
    t,x=s; arrive=t+B.delays("cable",len(t),t,rng,None)
    T,d=B.show(est,t,x,arrive,0.012,0.0)
    r=B.reference(t,x)(T)
    vr=np.linalg.norm(np.diff(r,axis=0),axis=1)*B.DISPLAY_HZ; vd=np.linalg.norm(np.diff(d,axis=0),axis=1)*B.DISPLAY_HZ
    return vr,vd
rows=[("demo3d-a","pinch_drag_slow"),("demo3d-a","pinch_hold_still"),("air-v1-a","pinch_drag"),("air-v1-a","slow_move"),("air-room","slow_move")]
ests=[("no gain",lambda: B.Kalman(q=1500,r=0.6,fade=80)),("gain 60-250 (shipped)",lambda: B.Kalman(q=1500,r=0.6,fade=80,still=60,moving=250)),("gain 30-120",lambda: B.Kalman(q=1500,r=0.6,fade=80,still=30,moving=120)),("gain 20-80",lambda: B.Kalman(q=1500,r=0.6,fade=80,still=20,moving=80))]
print("hand speed bands in px/s of a 1080-line image (60 px/s is about 2 cm/s at 25 cm). Per band: share of the time, then drawn speed over hand speed (median), and how uneven the drawn speed is (its frame-to-frame change over the hand's own, median)")
for take,label in rows:
    print(f"\n{take}/{label}")
    for name,mk in ests:
        o=run(mk(),take,label)
        if o is None: continue
        vr,vd=o; line=f"  {name:22s}"
        for lo,hi in ((20,60),(60,150),(150,400)):
            m=(vr>=lo)&(vr<hi)
            if m.sum()<30: line+=f" | {lo:3d}-{hi:3d}: -"; continue
            ratio=np.median(vd[m]/vr[m]); m2=m[1:]&m[:-1]
            uneven=np.median(np.abs(np.diff(vd))[m2])/max(np.median(np.abs(np.diff(vr))[m2]),1e-6)
            line+=f" | {lo:3d}-{hi:3d}: {100*m.mean():3.0f}% of time, drawn/hand {ratio:.2f}, unevenness x{uneven:.1f}"
        print(line)
