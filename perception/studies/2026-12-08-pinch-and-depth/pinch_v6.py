"""Pinch rule prototype, sixth pass: the gate holds a pinch only if the thumb stayed where it was (palm frame)."""
import numpy as np, json, sys
sys.path.insert(0,str(__import__("pathlib").Path(__file__).parent))
import pinch_proto as P, pinch_v2 as V, pinch_v3 as V3, pinch_v5 as V5
tracker=sys.argv[1] if len(sys.argv)>1 else "mp-coreml-ane"
P.tracker=tracker; V.tracker=tracker; V5.tracker=tracker
TAKES=V5.TAKES
def load(take):
    D=V5.load(take)
    z=np.load(f"../bench/results/G0-target-geometry/{take}/{tracker}/every_frame/frames.npz")
    t=z["t_capture_s"]; lm=z["landmarks_px"].astype(float); valid=z["valid"]
    n=len(t); L=np.full((n,21,2),np.nan); prev=None
    for i in range(n):
        v=np.where(valid[i])[0]
        if len(v)==0: continue
        k=v[0] if prev is None else v[np.argmin([np.linalg.norm(lm[i,j,[0,5,9,13,17]].mean(0)-prev) for j in v])]
        L[i]=lm[i,k]; prev=L[i,[0,5,9,13,17]].mean(0)
    ex=(L[:,17]-L[:,5]); ex/=np.linalg.norm(ex,axis=1)[:,None]+1e-9
    ey=np.stack([-ex[:,1],ex[:,0]],1); R=L[:,4]-L[:,5]
    D["thumbpos"]=np.stack([(R*ex).sum(1),(R*ey).sum(1)],1)/D["palm"][:,None]   # thumb tip in the palm's own frame
    return D
def detect(D,enter=0.25,deep=0.20,dwell=0.02,leave=0.32,hold=0.02,arm=0.5,refractory=0.10,jump=25.0,merged=0.30,clear=0.38,tmax=1.0,
           thumb_still=0.25,curl=1.08,fist_index=1.30,cancel_index=1.15,cancel_window=0.15,gate=True,max_sizerate=3.0,log=None):
    t,ap,idxw,outer,inview,im,tp,sr=D["t"],D["ap"],D["idxw"],D["outer"],D["inview"],D["idxmid"],D["thumbpos"],D["sizerate"]
    ev=[]; pin=False; armed=False; t0=0; last_seen=None
    since=None; maxrate=0.0; minmerge=9.0; prev=None; suspect=None; clear_since=None; moved_since=None
    released_at=-9.0; reopened=False; below=None; ref=None
    for i in range(len(t)):
        a=ap[i]
        if np.isnan(a):
            if last_seen is not None and t[i]-last_seen>0.1:
                if pin: ev.append((t0,t[i],"lost",t[i])); pin=False
                armed=False; since=None; suspect=None; prev=None; below=None
            continue
        last_seen=t[i]
        if not pin:
            if a>arm: armed=True
            if a>leave: reopened=True
            ok_again = armed and (released_at<0 or (t[i]-released_at>=refractory and reopened))
            fisting = outer[i]==0 and idxw[i]<fist_index
            sane = inview[i] and not (max_sizerate is not None and sr[i]>max_sizerate)
            cand = a<enter and ok_again and idxw[i]>curl and not fisting and sane
            if not cand: below=None; continue
            if below is None: below=t[i]
            if a<deep or dwell<=0 or t[i]-below>=dwell:
                pin=True; t0=below; since=None; suspect=None; prev=(t[i],a); below=None; ref=tp[i].copy()
            continue
        if t[i]-t0<=cancel_window and outer[i]==0 and idxw[i]<cancel_index:
            pin=False; ev.append((t0,t[i],"fist",t[i])); released_at=t[i]; reopened=False; armed=False; since=None; continue
        rate=(a-prev[1])/max(t[i]-prev[0],1e-4) if prev else 0.0
        prev=(t[i],a)
        if a<=leave:
            if suspect is not None and log is not None: log.append((suspect,t[i]-suspect,"returned"))
            since=None; suspect=None; maxrate=0.0; minmerge=9.0; clear_since=None; moved_since=None
            ref=ref+(tp[i]-ref)*min(1.0,(1/240)/0.03)      # where the thumb sits while the fingers are together
            continue
        moved=float(np.linalg.norm(tp[i]-ref))
        if since is None: since=t[i]; maxrate=rate; minmerge=im[i]
        else: maxrate=max(maxrate,rate); minmerge=min(minmerge,im[i])
        if suspect is not None:
            why=None
            if im[i]>clear:
                clear_since=clear_since or t[i]
                if t[i]-clear_since>=hold: why="cleared"
            else: clear_since=None
            if why is None and thumb_still is not None and moved>thumb_still: why="thumb"
            if why is None and t[i]-suspect>=tmax: why="timeout"
            if why is None: continue
            if log is not None: log.append((suspect,t[i]-suspect,why))
            suspect=None; pin=False
        elif t[i]-since>=hold:
            if gate and maxrate>jump and minmerge<merged and (thumb_still is None or moved<=thumb_still):
                suspect=since; clear_since=None; continue
            pin=False
        if not pin:
            ev.append((t0,since,"released",t[i])); released_at=t[i]; reopened=True; since=None; maxrate=0.0; minmerge=9.0
    return ev
if __name__=="__main__":
    P.TAKES=TAKES; P.ASKED.update({"pinch_curled":6,"half_pinch":0})
    data={k:load(k) for k in TAKES}
    variants=[("v1 0.30/0.70 hold35 outer",None),
              ("no gate at all",dict(gate=False)),
              ("gate without the thumb test (v5)",dict(thumb_still=None)),
              ("v6: gate + thumb still 0.25",dict()),
              ("v6 thumb 0.20",dict(thumb_still=0.20)),
              ("v6 thumb 0.30",dict(thumb_still=0.30)),
              ("v6 without the size-rate guard",dict(max_sizerate=None)),
              ("v6 timeout 0.5",dict(tmax=0.5)),
              ]
    labs=[(k,s["label"]) for k in TAKES for s in data[k]["segs"] if s["label"] in P.ASKED]
    table={}; extra={}; logs={}; late={}
    for name,kw in variants:
        for k in TAKES:
            lg=[]
            ev=[(a,b,"released",b) for (a,b) in P.detect(data[k],enter=0.30,leave=0.70,hold=0.035,fast=0.95,fist_rule="outer")] if kw is None else detect(data[k],log=lg,**kw)
            real=[e for e in ev if e[2]!="fist"]; logs[(name,k)]=lg
            extra[(name,k)]=(V3.splits([e[:3] for e in real]),sum(1 for e in ev if e[2]=="fist"),sum(1 for e in real if (e[1] or e[0])-e[0]<0.03))
            late[(name,k)]=[(e[3]-e[1])*1000 for e in real if e[2]=="released" and e[1] is not None]
            for lab,asked,n in P.score(data[k],[e[:3] for e in real]): table[(name,k,lab)]=n
    print(f"tracker {tracker}. Pinches counted per segment (asked in brackets); * marks a difference")
    print(f"{'take/segment':28s}"+"".join(f"{i:>5d}" for i in range(len(variants))))
    for k,lab in labs:
        asked=P.ASKED[lab]; vals=[table[(n,k,lab)] for n,_ in variants]
        if all(v==asked for v in vals): continue
        print(f"{k[:9]+'/'+lab:25s}[{asked:2d}]"+"".join(f"{v:>4d}{'*' if v!=asked else ' '}" for v in vals))
    f=lambda g: "".join(f"{g(n):>5}" for n,_ in variants)
    print("wrong segments:      "+f(lambda n: sum(1 for (k,lab) in labs if table[(n,k,lab)]!=P.ASKED[lab])))
    print("excess:              "+f(lambda n: sum(max(table[(n,k,lab)]-P.ASKED[lab],0) for (k,lab) in labs)))
    print("missing:             "+f(lambda n: sum(max(P.ASKED[lab]-table[(n,k,lab)],0) for (k,lab) in labs)))
    print("re-pinch < 150 ms:   "+f(lambda n: sum(extra[(n,k)][0] for k in TAKES)))
    print("pinches < 30 ms:     "+f(lambda n: sum(extra[(n,k)][2] for k in TAKES)))
    print("cancelled as fist:   "+f(lambda n: sum(extra[(n,k)][1] for k in TAKES)))
    al=lambda n: np.array(sum((late[(n,k)] for k in TAKES),[]))
    print("release reported late by (ms after the fingers opened):")
    print("  median             "+f(lambda n: int(np.median(al(n)))))
    print("  worst              "+f(lambda n: int(al(n).max())))
    print("  count over 60 ms   "+f(lambda n: int((al(n)>60).sum())))
    print("  count over 250 ms  "+f(lambda n: int((al(n)>250).sum())))
    for i,(n,_) in enumerate(variants): print(i,n)
    n=variants[3][0]
    print("\ngate episodes, variant 3:")
    for k in TAKES:
        lg=logs[(n,k)]; seg_of=lambda x: next((s["label"] for s in data[k]["segs"] if s["t_start_s"]<=x<s["t_end_s"]),"?")
        by={}
        for (ts,dur,why) in lg: by.setdefault(why,[]).append((int(dur*1000),seg_of(ts)))
        print(f"  {k}: "+"; ".join(f"{w} {len(v)} "+(str(sorted(v)) if w!='returned' else f"(ms: median {int(np.median([d for d,_ in v]))}, max {max(d for d,_ in v)})") for w,v in by.items()))
    print("\npinches shorter than 30 ms, variant 3:")
    for k in TAKES:
        D=data[k]; seg_of=lambda x: next((s["label"] for s in D["segs"] if s["t_start_s"]<=x<s["t_end_s"]),"?")
        for e in detect(D):
            if e[2]!="fist" and (e[1] or e[0])-e[0]<0.03:
                i=int(np.searchsorted(D["t"],e[0])); j=int(np.searchsorted(D["t"],e[1] or e[0]))
                print(f"  {k} {seg_of(e[0])} t={e[0]:.2f} {e[2]} {((e[1] or e[0])-e[0])*1000:.0f}ms minap {np.nanmin(D['ap'][i:j+1]):.2f} idxw {D['idxw'][i]:.2f} outer {D['outer'][i]} up {D['palmup'][i]:+.2f} idxmid {D['idxmid'][i]:.2f} inside {D['inside'][i]:.2f}")
