"""Pinch rule prototype, fifth pass: v4 + two-level entry, entry guards for a hand leaving the view, gate episodes logged."""
import numpy as np, json, sys
sys.path.insert(0,str(__import__("pathlib").Path(__file__).parent))
import pinch_proto as P, pinch_v2 as V, pinch_v3 as V3
tracker=sys.argv[1] if len(sys.argv)>1 else "mp-coreml-ane"
P.tracker=tracker; V.tracker=tracker
TAKES=[k for k in ["air-flash","air-room","demo3d-a","air-v1-a"] if __import__("os").path.exists(f"../bench/results/G0-target-geometry/{k}/{tracker}/every_frame/frames.npz")]
P.TAKES=TAKES
P.ASKED.update({"pinch_curled":6,"half_pinch":0})
def load(take):
    D=V.load(take)
    z=np.load(f"../bench/results/G0-target-geometry/{take}/{tracker}/every_frame/frames.npz")
    t=z["t_capture_s"]; lm=z["landmarks_px"].astype(float); valid=z["valid"]; pr=z["presence"].astype(float)
    n=len(t); L=np.full((n,21,2),np.nan); PR=np.full(n,np.nan); prev=None
    for i in range(n):
        v=np.where(valid[i])[0]
        if len(v)==0: continue
        k=v[0] if prev is None else v[np.argmin([np.linalg.norm(lm[i,j,[0,5,9,13,17]].mean(0)-prev) for j in v])]
        L[i]=lm[i,k]; PR[i]=pr[i,k]; prev=L[i,[0,5,9,13,17]].mean(0)
    d=lambda a,b: np.linalg.norm(L[:,a]-L[:,b],axis=1)
    palm=np.maximum.reduce([d(0,5),d(5,17),d(17,0)])
    D["palm"]=palm; D["presence"]=PR
    # how far the palm's anchor points and the two fingertips are inside the image, in palm sizes (negative: outside)
    K=[0,5,17,4,8]
    D["inside"]=np.minimum.reduce([L[:,K,0].min(1),1920-L[:,K,0].max(1),L[:,K,1].min(1),1080-L[:,K,1].max(1)])/palm
    D["inside_all"]=np.minimum.reduce([L[:,:,0].min(1),1920-L[:,:,0].max(1),L[:,:,1].min(1),1080-L[:,:,1].max(1)])/palm
    # relative change of the palm's apparent size over the last 50 ms
    lp=np.log(palm); k=12; r=np.full(n,np.nan); r[k:]=np.abs(lp[k:]-lp[:-k])/(t[k:]-t[:-k]); D["sizerate"]=r
    return D
def detect(D,enter=0.25,deep=0.20,dwell=0.02,leave=0.32,hold=0.02,arm=0.5,refractory=0.10,jump=25.0,merged=0.30,clear=0.38,tmax=0.5,
           curl=1.08,fist_index=1.30,cancel_index=1.15,cancel_window=0.15,gate=True,min_inside=None,max_sizerate=None,min_presence=None,log=None):
    t,ap,idxw,outer,inview,im=D["t"],D["ap"],D["idxw"],D["outer"],D["inview"],D["idxmid"]
    ev=[]; pin=False; armed=False; t0=0; last_seen=None
    since=None; maxrate=0.0; minmerge=9.0; prev=None; suspect=None; clear_since=None
    released_at=-9.0; reopened=False; below=None
    for i in range(len(t)):
        a=ap[i]
        if np.isnan(a):
            if last_seen is not None and t[i]-last_seen>0.1:
                if pin: ev.append((t0,t[i],"lost")); pin=False
                armed=False; since=None; suspect=None; prev=None; below=None
            continue
        last_seen=t[i]
        if not pin:
            if a>arm: armed=True
            if a>leave: reopened=True
            ok_again = armed and (released_at<0 or (t[i]-released_at>=refractory and reopened))
            fisting = outer[i]==0 and idxw[i]<fist_index
            sane = inview[i] and (min_inside is None or D["inside"][i]>=min_inside) and (max_sizerate is None or not (D["sizerate"][i]>max_sizerate)) and (min_presence is None or D["presence"][i]>=min_presence)
            cand = a<enter and ok_again and idxw[i]>curl and not fisting and sane
            if not cand: below=None; continue
            if below is None: below=t[i]
            if a<deep or dwell<=0 or t[i]-below>=dwell:
                pin=True; t0=below; since=None; suspect=None; prev=(t[i],a); below=None
            continue
        if t[i]-t0<=cancel_window and outer[i]==0 and idxw[i]<cancel_index:
            pin=False; ev.append((t0,t[i],"fist")); released_at=t[i]; reopened=False; armed=False; since=None; continue
        rate=(a-prev[1])/max(t[i]-prev[0],1e-4) if prev else 0.0
        prev=(t[i],a)
        if a<=leave:
            if suspect is not None and log is not None: log.append((suspect,t[i]-suspect,"returned"))
            since=None; suspect=None; maxrate=0.0; minmerge=9.0; clear_since=None; continue
        if since is None: since=t[i]; maxrate=rate; minmerge=im[i]
        else: maxrate=max(maxrate,rate); minmerge=min(minmerge,im[i])
        if suspect is not None:
            why=None
            if im[i]>clear:
                clear_since=clear_since or t[i]
                if t[i]-clear_since>=hold: why="cleared"
            else: clear_since=None
            if why is None and t[i]-suspect>=tmax: why="timeout"
            if why is None: continue
            if log is not None: log.append((suspect,t[i]-suspect,why))
            suspect=None; pin=False
        elif t[i]-since>=hold:
            if gate and maxrate>jump and minmerge<merged:
                suspect=since; clear_since=None; continue
            pin=False
        if not pin:
            ev.append((t0,since,"released")); released_at=t[i]; reopened=True; since=None; maxrate=0.0; minmerge=9.0
    return ev
if __name__=="__main__":
    data={k:load(k) for k in TAKES}
    variants=[("v1 0.30/0.70 hold35 outer",None),
              ("v4 (enter 0.25 at once)",dict(dwell=0)),
              ("v5: deep 0.20 / shallow 0.25 after 20 ms",dict()),
              ("v5 + gate timeout 1.0 s",dict(tmax=1.0)),
              ("v5 + t1.0 + inside >= 0.10 palm",dict(tmax=1.0,min_inside=0.10)),
              ("v5 + t1.0 + size rate < 3/s",dict(tmax=1.0,max_sizerate=3.0)),
              ("v5 + t1.0 + inside 0.10 + size rate 3",dict(tmax=1.0,min_inside=0.10,max_sizerate=3.0)),
              ("v5 + t1.0 + presence >= 0.9",dict(tmax=1.0,min_presence=0.9)),
              ]
    labs=[(k,s["label"]) for k in TAKES for s in data[k]["segs"] if s["label"] in P.ASKED]
    table={}; extra={}; logs={}
    for name,kw in variants:
        for k in TAKES:
            lg=[]
            ev=[(a,b,"released") for (a,b) in P.detect(data[k],enter=0.30,leave=0.70,hold=0.035,fast=0.95,fist_rule="outer")] if kw is None else detect(data[k],log=lg,**kw)
            real=[e for e in ev if e[2]!="fist"]; logs[(name,k)]=lg
            extra[(name,k)]=(V3.splits(real),sum(1 for e in ev if e[2]=="fist"),sum(1 for e in real if (e[1] or e[0])-e[0]<0.03))
            for lab,asked,n in P.score(data[k],real): table[(name,k,lab)]=n
    print(f"tracker {tracker}. Pinches counted per segment (asked in brackets); * marks a difference")
    print(f"{'take/segment':28s}"+"".join(f"{i:>5d}" for i in range(len(variants))))
    for k,lab in labs:
        asked=P.ASKED[lab]; vals=[table[(n,k,lab)] for n,_ in variants]
        if all(v==asked for v in vals): continue
        print(f"{k[:9]+'/'+lab:25s}[{asked:2d}]"+"".join(f"{v:>4d}{'*' if v!=asked else ' '}" for v in vals))
    print("wrong segments:      "+"".join(f"{sum(1 for (k,lab) in labs if table[(n,k,lab)]!=P.ASKED[lab]):>5d}" for n,_ in variants))
    print("excess / missing:    "+"".join(f" {sum(max(table[(n,k,lab)]-P.ASKED[lab],0) for (k,lab) in labs)}/{sum(max(P.ASKED[lab]-table[(n,k,lab)],0) for (k,lab) in labs)}" for n,_ in variants))
    print("re-pinch < 150 ms:   "+"".join(f"{sum(extra[(n,k)][0] for k in TAKES):>5d}" for n,_ in variants))
    print("pinches < 30 ms:     "+"".join(f"{sum(extra[(n,k)][2] for k in TAKES):>5d}" for n,_ in variants))
    print("cancelled as fist:   "+"".join(f"{sum(extra[(n,k)][1] for k in TAKES):>5d}" for n,_ in variants))
    for i,(n,_) in enumerate(variants): print(i,n)
    n=variants[3][0]
    print("\ngate episodes with a 1.0 s timeout (how long the pinch was held past the jump, and how it ended):")
    for k in TAKES:
        lg=logs[(n,k)]; seg_of=lambda x: next((s["label"] for s in data[k]["segs"] if s["t_start_s"]<=x<s["t_end_s"]),"?")
        by={}
        for (ts,dur,why) in lg: by.setdefault(why,[]).append((int(dur*1000),seg_of(ts)))
        print(f"  {k}: "+"; ".join(f"{w} {len(v)} "+(str(sorted(v)) if w!='returned' else f"(ms: median {int(np.median([d for d,_ in v]))}, max {max(d for d,_ in v)})") for w,v in by.items()))
