"""Prototype of pinch rule v2 on recorded tracks (main hand only, one-hand segments)."""
import numpy as np, json, sys, itertools
tracker=sys.argv[1] if len(sys.argv)>1 else "mp-coreml-ane"
TAKES=["air-flash","air-room","demo3d-a"]
ASKED={  # pinches asked for per segment (0: none should fire). None: free.
 "hover_still":0,"hover_braced":0,"slow_move":0,"fast_move":0,"height":0,"pinch_slow":8,"pinch_fast":10,"pinch_drag":4,"fist":0,
 "rotate_palm":0,"exit_reenter":0,
 "pinch_hold_still":1,"release_small":6,"fist_hold":0,"fist_open_pinch":4,"flip":0,"flip_browse":0,"flip_pinch":4,
 "height_steps":0,"reach_steps":0,"pinch_lift":3,"throw_forward":4,"throw_left":3,"throw_right":3,"throw_up":3,"throw_down":3,"throw_back":3,"wrist_roll":0}
def load(take):
    z=np.load(f"../bench/results/G0-target-geometry/{take}/{tracker}/every_frame/frames.npz")
    A=json.load(open(f"../data/captures/{take}/annotations.json"))["segments"]
    t=z["t_capture_s"]; lm=z["landmarks_px"].astype(float); valid=z["valid"]; hd=z["handedness"].astype(float)
    n=len(t); L=np.full((n,21,2),np.nan); H=np.zeros(n)
    # main hand per frame: the valid slot nearest to the previous main hand (identity by proximity, like the engine)
    prev=None
    for i in range(n):
        v=np.where(valid[i])[0]
        if len(v)==0: prev=None if prev is None else prev; continue
        if prev is None or len(v)==1: k=v[0] if prev is None else v[np.argmin([np.linalg.norm(lm[i,j,[0,5,9,13,17]].mean(0)-prev) for j in v])]
        else: k=v[np.argmin([np.linalg.norm(lm[i,j,[0,5,9,13,17]].mean(0)-prev) for j in v])]
        L[i]=lm[i,k]; H[i]=hd[i,k]; prev=L[i,[0,5,9,13,17]].mean(0)
    d=lambda a,b: np.linalg.norm(L[:,a]-L[:,b],axis=1)
    palm=np.maximum.reduce([d(0,5),d(5,17),d(17,0)])
    ap=d(4,8)/palm; idxw=d(8,0)/d(5,0)
    outer=sum((d(tip,0)>1.25*d(mcp,0)).astype(int) for tip,mcp in ((12,9),(16,13),(20,17)))
    a=L[:,5]-L[:,0]; b=L[:,17]-L[:,0]
    cross=(a[:,0]*b[:,1]-a[:,1]*b[:,0])/(np.linalg.norm(a,axis=1)*np.linalg.norm(b,axis=1)+1e-9)
    # sticky handedness: sign of a slow average
    hs=np.sign(np.convolve(np.nan_to_num(H),np.ones(241)/241,mode="same")+1e-9)
    inview=(np.nanmin(L[:,[4,8],0],axis=1)>=0)&(np.nanmax(L[:,[4,8],0],axis=1)<=1920)&(np.nanmin(L[:,[4,8],1],axis=1)>=0)&(np.nanmax(L[:,[4,8],1],axis=1)<=1080)
    return dict(t=t,ap=ap,idxw=idxw,outer=outer,palmup=cross*hs/0.6,inview=inview,segs=A)
def detect(D,enter,leave,hold,fast,fist_rule,arm=None,up_enter=None,up_leave=None):
    """Returns list of (t_begin,t_end). fist_rule: 'outer' (v1), 'index' (index curled blocks), 'none'."""
    t,ap,idxw,outer,pu,inview=D["t"],D["ap"],D["idxw"],D["outer"],D["palmup"],D["inview"]
    arm=leave if arm is None else arm
    ev=[]; pin=False; armed=False; since=None; t0=0; last_seen=None
    for i in range(len(t)):
        a=ap[i]
        if np.isnan(a):
            if last_seen is not None and t[i]-last_seen>0.1:
                if pin: ev.append((t0,t[i])); pin=False
                armed=False; since=None
            continue
        last_seen=t[i]
        up=pu[i]>0.3
        e=up_enter if (up and up_enter) else enter
        l=up_leave if (up and up_leave) else leave
        if not pin:
            if a>arm: armed=True
            ok = True if fist_rule=="none" else (outer[i]>=1 if fist_rule=="outer" else idxw[i]>1.08)
            if a<e and armed and ok and inview[i]: pin=True; t0=t[i]; since=None
        else:
            if a>l:
                if a>fast or hold<=0: pin=False
                elif since is None: since=t[i]
                elif t[i]-since>=hold: pin=False
                if not pin: ev.append((t0,t[i])); armed=True; since=None
            else: since=None
    return ev
def score(D,ev,show=False):
    rows=[]
    for s in D["segs"]:
        lab=s["label"]
        if lab not in ASKED: continue
        a=s["t_start_s"]; b=s["t_end_s"]
        n=sum(1 for e in ev if a<=e[0]<b)
        rows.append((lab,ASKED[lab],n))
    return rows
if __name__=="__main__":
    data={k:load(k) for k in TAKES}
    variants=[("v1: 0.30/0.70 hold35 outer",dict(enter=0.30,leave=0.70,hold=0.035,fast=0.95,fist_rule="outer")),
              ("0.30/0.70 hold35 index",dict(enter=0.30,leave=0.70,hold=0.035,fast=0.95,fist_rule="index")),
              ("0.25/0.35 hold20 index",dict(enter=0.25,leave=0.35,hold=0.020,fast=0.50,fist_rule="index",arm=0.5)),
              ("0.22/0.32 hold20 index",dict(enter=0.22,leave=0.32,hold=0.020,fast=0.50,fist_rule="index",arm=0.5)),
              ("0.22/0.30 hold15 index",dict(enter=0.22,leave=0.30,hold=0.015,fast=0.45,fist_rule="index",arm=0.5)),
              ("0.20/0.30 hold20 index",dict(enter=0.20,leave=0.30,hold=0.020,fast=0.45,fist_rule="index",arm=0.5)),
              ("0.22/0.32 hold0 index",dict(enter=0.22,leave=0.32,hold=0.0,fast=0.45,fist_rule="index",arm=0.5)),
              ("0.22/0.32 hold20 index up .33/.45",dict(enter=0.22,leave=0.32,hold=0.020,fast=0.50,fist_rule="index",arm=0.5,up_enter=0.33,up_leave=0.45)),
              ]
    labs=[]
    for k in TAKES:
        for s in data[k]["segs"]:
            if s["label"] in ASKED: labs.append((k,s["label"]))
    table={}
    for name,kw in variants:
        for k in TAKES:
            ev=detect(data[k],**kw)
            for lab,asked,n in score(data[k],ev): table[(name,k,lab)]=(asked,n)
    print(f"tracker {tracker}. Pinches counted per segment (asked in brackets); * marks a difference")
    print(f"{'take/segment':28s}"+"".join(f"{i:>5d}" for i in range(len(variants))))
    for k,lab in labs:
        asked=ASKED[lab]
        print(f"{k[:9]+'/'+lab:25s}[{asked:2d}]"+"".join(f"{table[(n,k,lab)][1]:>4d}{'*' if table[(n,k,lab)][1]!=asked else ' '}" for n,_ in variants))
    print("wrong segments:      "+"".join(f"{sum(1 for (k,lab) in labs if table[(n,k,lab)][1]!=ASKED[lab]):>5d}" for n,_ in variants))
    print("excess / missing:    "+"".join(f" {sum(max(table[(n,k,lab)][1]-ASKED[lab],0) for (k,lab) in labs)}/{sum(max(ASKED[lab]-table[(n,k,lab)][1],0) for (k,lab) in labs)}" for n,_ in variants))
    for i,(n,_) in enumerate(variants): print(i,n)
