"""Pinch rule v2 prototype with the occluded-index gate."""
import numpy as np, json, sys
sys.path.insert(0,str(__import__("pathlib").Path(__file__).parent))
import pinch_proto as P
tracker=sys.argv[1] if len(sys.argv)>1 else "mp-coreml-ane"
P.tracker=tracker
def load(take):
    D=P.load(take)
    z=np.load(f"../bench/results/G0-target-geometry/{take}/{tracker}/every_frame/frames.npz")
    t=z["t_capture_s"]; lm=z["landmarks_px"].astype(float); valid=z["valid"]
    n=len(t); L=np.full((n,21,2),np.nan); prev=None
    for i in range(n):
        v=np.where(valid[i])[0]
        if len(v)==0: continue
        k=v[0] if prev is None else v[np.argmin([np.linalg.norm(lm[i,j,[0,5,9,13,17]].mean(0)-prev) for j in v])]
        L[i]=lm[i,k]; prev=L[i,[0,5,9,13,17]].mean(0)
    d=lambda a,b: np.linalg.norm(L[:,a]-L[:,b],axis=1)
    palm=np.maximum.reduce([d(0,5),d(5,17),d(17,0)])
    D["idxmid"]=d(8,12)/palm; D["thumb"]=d(4,5)/palm       # index tip to middle tip; thumb tip to index knuckle
    return D
def detect(D,enter=0.25,leave=0.32,hold=0.02,fast=0.5,arm=0.5,gate=True,jump=30.0,merged=0.25,thumb_move=0.12,tmax=0.6,up_enter=None,up_leave=None,curl=1.08):
    t,ap,idxw,pu,inview,im,th=D["t"],D["ap"],D["idxw"],D["palmup"],D["inview"],D["idxmid"],D["thumb"]
    ev=[]; pin=False; armed=False; since=None; t0=0; last_seen=None
    suspect=None   # (time it began, thumb value before)
    hist=[]        # recent (t, ap, thumb) while pinching
    nsus=0
    for i in range(len(t)):
        a=ap[i]
        if np.isnan(a):
            if last_seen is not None and t[i]-last_seen>0.1:
                if pin: ev.append((t0,t[i],"lost")); pin=False
                armed=False; since=None; suspect=None
            continue
        last_seen=t[i]
        up=pu[i]>0.3
        e=up_enter if (up and up_enter) else enter
        l=up_leave if (up and up_leave) else leave
        if not pin:
            if a>arm: armed=True
            if a<e and armed and idxw[i]>curl and inview[i]: pin=True; t0=t[i]; since=None; suspect=None; hist=[]
            continue
        hist.append((t[i],a,th[i])); hist=[h for h in hist if t[i]-h[0]<=0.03]
        if a<=l:
            since=None; suspect=None; continue
        # above the leave threshold
        if gate and suspect is None and since is None:
            # did the aperture get here by a jump, with the index tip landing on the middle fingertip and the thumb where it was?
            prev=[h for h in hist if h[1]<=l]
            if prev:
                p=prev[-1]; rate=(a-p[1])/max(t[i]-p[0],1e-4)
                if rate>jump and im[i]<merged and abs(th[i]-p[2])<thumb_move: suspect=(t[i],p[2]); nsus+=1
        if suspect is not None:
            still_merged=im[i]<merged and abs(th[i]-suspect[1])<thumb_move
            if still_merged and t[i]-suspect[0]<tmax: continue     # hold through the glitch
            suspect=None
        if a>fast or hold<=0: pin=False
        elif since is None: since=t[i]
        elif t[i]-since>=hold: pin=False
        if not pin: ev.append((t0,t[i],"released")); armed=True; since=None
    D["_suspects"]=nsus
    return ev
if __name__=="__main__":
    data={k:load(k) for k in P.TAKES}
    variants=[("v1 0.30/0.70 hold35 (outer-finger fist rule)",None),
              ("0.25/0.32 hold20, no gate",dict(enter=0.25,leave=0.32,gate=False)),
              ("0.25/0.32 hold20 + gate",dict(enter=0.25,leave=0.32)),
              ("0.25/0.35 hold20 + gate",dict(enter=0.25,leave=0.35)),
              ("0.22/0.32 hold20 + gate",dict(enter=0.22,leave=0.32)),
              ("0.25/0.32 hold30 + gate",dict(enter=0.25,leave=0.32,hold=0.03)),
              ("0.25/0.32 hold20 + gate, jump20",dict(enter=0.25,leave=0.32,jump=20)),
              ("0.25/0.32 hold20 + gate, palm-up .35/.48",dict(enter=0.25,leave=0.32,up_enter=0.35,up_leave=0.48)),
              ]
    labs=[(k,s["label"]) for k in P.TAKES for s in data[k]["segs"] if s["label"] in P.ASKED]
    table={}; sus={}
    for name,kw in variants:
        for k in P.TAKES:
            ev=P.detect(data[k],enter=0.30,leave=0.70,hold=0.035,fast=0.95,fist_rule="outer") if kw is None else detect(data[k],**kw)
            sus[(name,k)]=data[k].get("_suspects",0) if kw else 0
            for lab,asked,n in P.score(data[k],ev): table[(name,k,lab)]=n
    print(f"tracker {tracker}. Pinches counted per segment (asked in brackets); * marks a difference")
    print(f"{'take/segment':28s}"+"".join(f"{i:>5d}" for i in range(len(variants))))
    for k,lab in labs:
        asked=P.ASKED[lab]
        vals=[table[(n,k,lab)] for n,_ in variants]
        if all(v==asked for v in vals): continue
        print(f"{k[:9]+'/'+lab:25s}[{asked:2d}]"+"".join(f"{v:>4d}{'*' if v!=asked else ' '}" for v in vals))
    print("(segments where every variant matches are not listed)")
    print("wrong segments:      "+"".join(f"{sum(1 for (k,lab) in labs if table[(n,k,lab)]!=P.ASKED[lab]):>5d}" for n,_ in variants))
    print("excess / missing:    "+"".join(f" {sum(max(table[(n,k,lab)]-P.ASKED[lab],0) for (k,lab) in labs)}/{sum(max(P.ASKED[lab]-table[(n,k,lab)],0) for (k,lab) in labs)}" for n,_ in variants))
    print("gate activations:    "+"".join(f"{sum(sus[(n,k)] for k in P.TAKES):>5d}" for n,_ in variants))
    for i,(n,_) in enumerate(variants): print(i,n)
