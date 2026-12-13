"""Which hand-size measure stays constant when the hand turns in place (so that it can stand for distance)?"""
import numpy as np, json, sys
tracker="swift-ane"
def main_hand(take):
    z=np.load(f"../bench/results/G0-target-geometry/{take}/{tracker}/every_frame/frames.npz")
    t=z["t_capture_s"]; lm=z["landmarks_px"].astype(float); valid=z["valid"]; zr=z["z_rel_px"].astype(float)
    n=len(t); L=np.full((n,21,3),np.nan); prev=None
    for i in range(n):
        v=np.where(valid[i])[0]
        if len(v)==0: continue
        k=v[0] if prev is None else v[np.argmin([np.linalg.norm(lm[i,j,[0,5,9,13,17]].mean(0)-prev) for j in v])]
        L[i,:,:2]=lm[i,k]; L[i,:,2]=zr[i,k]; prev=lm[i,k][[0,5,9,13,17]].mean(0)
    return t,L
def sizes(L):
    d2=lambda a,b: np.linalg.norm(L[:,a,:2]-L[:,b,:2],axis=1)
    d3=lambda a,b: np.linalg.norm(L[:,a]-L[:,b],axis=1)
    P=[(0,5),(5,17),(17,0)]
    B=[(0,5),(0,9),(0,13),(0,17),(5,9),(9,13),(13,17)]
    out={}
    out["max of 3, image (now)"]=np.maximum.reduce([d2(a,b) for a,b in P])
    out["max of 3, with depth"]=np.maximum.reduce([d3(a,b) for a,b in P])
    out["palm bones sum, image"]=sum(d2(a,b) for a,b in B)
    out["palm bones sum, with depth"]=sum(d3(a,b) for a,b in B)
    # area of the palm quadrilateral 0-5-9-13-17 in the image (shoelace): falls with tilt as cos
    pts=L[:,[0,5,9,13,17],:2]; x=pts[:,:,0]; y=pts[:,:,1]
    out["sqrt palm area, image"]=np.sqrt(np.abs(0.5*np.sum(x*np.roll(y,-1,1)-np.roll(x,-1,1)*y,axis=1)))
    # rms distance of the five palm points from their centre, with depth
    c=L[:,[0,5,9,13,17]]; c=c-c.mean(1,keepdims=True); out["palm rms radius, with depth"]=np.sqrt((c**2).sum(2).mean(1))
    c2=c[:,:,:2]; out["palm rms radius, image"]=np.sqrt((c2**2).sum(2).mean(1))
    return out
rows={}
for take,labs in (("demo3d-a",["hover_still","flip","flip_browse","wrist_roll","pinch_hold_still","release_small","fist_open_pinch"]),("air-v1-a",["hover_still","rotate_palm","pinch_fast","fist","pinch_curled"])):
    t,L=main_hand(take); S=sizes(L)
    for s in json.load(open(f"../data/captures/{take}/annotations.json"))["segments"]:
        if s["label"] not in labs: continue
        m=(t>=s.get("t_go_s",s["t_start_s"])+0.5)&(t<s.get("t_stop_s",s["t_end_s"])-0.5)
        for k,v in S.items():
            x=np.log(v[m]); x=x[np.isfinite(x)]
            if len(x)<50: continue
            p=np.percentile(x,[5,95])
            rows.setdefault(k,[]).append((take[:6]+"/"+s["label"],100*(np.exp(p[1]-p[0])-1)))
names=[r[0] for r in next(iter(rows.values()))]
print("spread of each hand-size measure while the hand stays where it is (95th over 5th percentile, in %; smaller is better)")
print(f"{'measure':30s}"+"".join(f"{n[:15]:>16s}" for n in names))
for k,v in rows.items(): print(f"{k:30s}"+"".join(f"{x:16.1f}" for _,x in v))
