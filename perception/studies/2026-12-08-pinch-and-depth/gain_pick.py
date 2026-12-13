import sys, numpy as np
sys.path.insert(0,str(__import__("pathlib").Path(__file__).resolve().parents[2]/"scripts"))
import pointer_bench as B
takes=["air-flash","air-room","demo3d-a","air-v1-a"]
cands=[("no gain",dict()),("60-250 (shipped)",dict(still=60,moving=250)),("40-160",dict(still=40,moving=160)),("30-120",dict(still=30,moving=120)),("30-150",dict(still=30,moving=150)),("20-80",dict(still=20,moving=80)),("30-120 recover 0.1",dict(still=30,moving=120,recover=0.1))]
print("rest labels:",B.REST,"move labels:",B.MOVE)
print(f"{'gain':22s} rest step  wander | error px: "+"  ".join(f"{m[:14]:>14s}" for m in B.MOVE))
for name,kw in cands:
    r=B.evaluate(lambda: B.Kalman(q=1500,r=0.6,fade=80,**kw),takes,"mp-coreml-ane","cable",0.012,None,seeds=(0,))
    print(f"{name:22s} {np.mean(r.step):8.3f} {np.mean(r.wander):7.2f} |           "+"  ".join(f"{np.mean(r.err[m]) if m in r.err else float('nan'):14.2f}" for m in B.MOVE))
