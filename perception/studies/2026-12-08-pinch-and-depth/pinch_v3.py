"""Pinch rule prototype, third pass: windowed glitch gate, refractory re-arm, split metric."""
import numpy as np, json, sys
sys.path.insert(0,str(__import__("pathlib").Path(__file__).parent))
import pinch_proto as P, pinch_v2 as V
tracker=sys.argv[1] if len(sys.argv)>1 else "mp-coreml-ane"
P.tracker=tracker; V.tracker=tracker
def detect(D,enter=0.25,leave=0.32,hold=0.02,arm=0.5,refractory=0.10,gate=True,jump=25.0,merged=0.30,clear=0.38,tmax=0.5,curl=1.08,fast=None):
    t,ap,idxw,inview,im=D["t"],D["ap"],D["idxw"],D["inview"],D["idxmid"]
    ev=[]; pin=False; armed=False; t0=0; last_seen=None
    since=None          # time the aperture first went above leave in the current run
    maxrate=0.0; minmerge=9.0; prev=None
    suspect=None; clear_since=None
    released_at=-9.0; reopened=False; nsus=0
    for i in range(len(t)):
        a=ap[i]
        if np.isnan(a):
            if last_seen is not None and t[i]-last_seen>0.1:
                if pin: ev.append((t0,t[i],"lost")); pin=False
                armed=False; since=None; suspect=None; prev=None
            continue
        last_seen=t[i]
        if not pin:
            if a>arm: armed=True
            if a>leave: reopened=True
            ok_again = armed and (released_at<0 or (t[i]-released_at>=refractory and reopened))
            if a<enter and ok_again and idxw[i]>curl and inview[i]:
                pin=True; t0=t[i]; since=None; suspect=None; prev=(t[i],a)
            continue
        rate=(a-prev[1])/max(t[i]-prev[0],1e-4) if prev else 0.0
        prev=(t[i],a)
        if a<=leave:
            since=None; suspect=None; maxrate=0.0; minmerge=9.0; clear_since=None; continue
        if since is None: since=t[i]; maxrate=rate; minmerge=im[i]
        else: maxrate=max(maxrate,rate); minmerge=min(minmerge,im[i])
        if suspect is not None:
            if im[i]>clear:
                clear_since=clear_since or t[i]
                if t[i]-clear_since>=hold: suspect=None        # the index is plainly away from the middle finger: a real opening
            else: clear_since=None
            if suspect is not None and t[i]-suspect>=tmax: suspect=None
            if suspect is not None: continue
            pin=False
        elif t[i]-since>=hold:
            if gate and maxrate>jump and minmerge<merged:
                suspect=since; clear_since=None; nsus+=1; continue
            pin=False
        if not pin:
            ev.append((t0,since,"released")); released_at=t[i]; reopened=True; since=None; maxrate=0.0; minmerge=9.0
    D["_suspects"]=nsus
    return ev
def splits(ev,gap=0.15):
    return sum(1 for a,b in zip(ev,ev[1:]) if a[2]=="released" and 0<=b[0]-a[1]<gap)
if __name__=="__main__":
    data={k:V.load(k) for k in P.TAKES}
    variants=[("v1 0.30/0.70 hold35 outer",None),
              ("0.25/0.32 h20 refr100, no gate",dict(gate=False)),
              ("0.25/0.32 h20 refr100 gate j25 m.30",dict()),
              ("0.25/0.32 h25 refr100 gate j25 m.30",dict(hold=0.025)),
              ("0.25/0.32 h20 refr100 gate j20 m.35",dict(jump=20,merged=0.35,clear=0.42)),
              ("0.25/0.35 h20 refr100 gate j25 m.30",dict(leave=0.35)),
              ("0.22/0.32 h20 refr100 gate j25 m.30",dict(enter=0.22)),
              ("0.25/0.32 h20 refr100 gate tmax .8",dict(tmax=0.8)),
              ]
    labs=[(k,s["label"]) for k in P.TAKES for s in data[k]["segs"] if s["label"] in P.ASKED]
    table={}; extra={}
    for name,kw in variants:
        for k in P.TAKES:
            ev=[(a,b,"released") for (a,b) in P.detect(data[k],enter=0.30,leave=0.70,hold=0.035,fast=0.95,fist_rule="outer")] if kw is None else detect(data[k],**kw)
            extra[(name,k)]=(splits(ev),data[k].get("_suspects",0) if kw else 0,len(ev))
            for lab,asked,n in P.score(data[k],ev): table[(name,k,lab)]=n
    print(f"tracker {tracker}. Pinches counted per segment (asked in brackets); * marks a difference")
    print(f"{'take/segment':28s}"+"".join(f"{i:>5d}" for i in range(len(variants))))
    for k,lab in labs:
        asked=P.ASKED[lab]; vals=[table[(n,k,lab)] for n,_ in variants]
        if all(v==asked for v in vals): continue
        print(f"{k[:9]+'/'+lab:25s}[{asked:2d}]"+"".join(f"{v:>4d}{'*' if v!=asked else ' '}" for v in vals))
    print("wrong segments:      "+"".join(f"{sum(1 for (k,lab) in labs if table[(n,k,lab)]!=P.ASKED[lab]):>5d}" for n,_ in variants))
    print("excess / missing:    "+"".join(f" {sum(max(table[(n,k,lab)]-P.ASKED[lab],0) for (k,lab) in labs)}/{sum(max(P.ASKED[lab]-table[(n,k,lab)],0) for (k,lab) in labs)}" for n,_ in variants))
    for k in P.TAKES: print(f"re-pinch < 150 ms {k[:9]:9s}"+"".join(f"{extra[(n,k)][0]:>5d}" for n,_ in variants))
    print("gate activations:    "+"".join(f"{sum(extra[(n,k)][1] for k in P.TAKES):>5d}" for n,_ in variants))
    for i,(n,_) in enumerate(variants): print(i,n)
