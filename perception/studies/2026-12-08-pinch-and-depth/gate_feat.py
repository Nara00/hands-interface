"""What separates a real fast release (fingers together) from the occluded-index glitch? Features at every gate trigger."""
import numpy as np, sys
sys.path.insert(0,str(__import__("pathlib").Path(__file__).parent))
import pinch_proto as P, pinch_v2 as V, pinch_v5 as V5
tracker=sys.argv[1] if len(sys.argv)>1 else "mp-coreml-ane"
P.tracker=tracker; V.tracker=tracker; V5.tracker=tracker
def hand(take):
    z=np.load(f"../bench/results/G0-target-geometry/{take}/{tracker}/every_frame/frames.npz")
    t=z["t_capture_s"]; lm=z["landmarks_px"].astype(float); valid=z["valid"]
    n=len(t); L=np.full((n,21,2),np.nan); prev=None
    for i in range(n):
        v=np.where(valid[i])[0]
        if len(v)==0: continue
        k=v[0] if prev is None else v[np.argmin([np.linalg.norm(lm[i,j,[0,5,9,13,17]].mean(0)-prev) for j in v])]
        L[i]=lm[i,k]; prev=L[i,[0,5,9,13,17]].mean(0)
    return L
def palmframe(L):
    """Landmarks in a frame fixed to the palm: origin index knuckle, x toward the pinky knuckle, unit = palm size."""
    d=lambda a,b: np.linalg.norm(L[:,a]-L[:,b],axis=1)
    palm=np.maximum.reduce([d(0,5),d(5,17),d(17,0)])
    ex=(L[:,17]-L[:,5]); ex/=np.linalg.norm(ex,axis=1)[:,None]+1e-9
    ey=np.stack([-ex[:,1],ex[:,0]],1)
    R=L-L[:,5:6]
    return np.stack([(R*ex[:,None]).sum(2),(R*ey[:,None]).sum(2)],2)/palm[:,None,None], palm
rows=[]
for k in V5.TAKES:
    D=V5.load(k); lg=[]; V5.detect(D,log=lg,tmax=1.0)
    L=hand(k); H,palm=palmframe(L); t=D["t"]
    c=L[:,[0,5,9,13,17]].mean(1)
    seg=lambda x: next((s["label"] for s in D["segs"] if s["t_start_s"]<=x<s["t_end_s"]),"?")
    for (ts,dur,why) in lg:
        i=int(np.searchsorted(t,ts)); 
        if i<8 or i+24>=len(t): continue
        b=slice(i-8,i-3)                      # before the jump: 33..12 ms earlier
        ref=np.nanmedian(H[b],axis=0)
        def disp(j,o): return float(np.linalg.norm(H[i+o,j]-ref[j]))
        speed=float(np.linalg.norm(c[i+2]-c[i-4])/(t[i+2]-t[i-4])/np.nanmedian(palm[i-4:i+3]))
        aps=D["ap"][i+2:i+26]
        rows.append(dict(take=k,seg=seg(ts),t=ts,why=why,dur=dur*1000,
            thumb8=disp(4,2),thumb25=disp(4,6),thumb50=disp(4,12),thumb100=disp(4,24),index25=disp(8,6),
            speed=speed,plateau=float(np.nanstd(aps)),apmax=float(np.nanmax(aps))))
print(f"tracker {tracker}: every gate trigger. Displacements are in the palm's own frame, in palm sizes.")
print(f"{'take':9s} {'segment':16s} {'outcome':9s} {'held':>5s} | thumb moved by +8 +25 +50 +100 ms | index +25 | palm speed/s | ap sd | ap max")
for r in sorted(rows,key=lambda r:(r['why'],r['thumb50'])):
    print(f"{r['take'][:9]:9s} {r['seg'][:16]:16s} {r['why']:9s} {r['dur']:5.0f} |  {r['thumb8']:.2f}  {r['thumb25']:.2f}  {r['thumb50']:.2f}  {r['thumb100']:.2f} | {r['index25']:.2f} | {r['speed']:5.1f} | {r['plateau']:.2f} | {r['apmax']:.2f}")
