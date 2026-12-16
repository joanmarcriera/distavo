"""Usage: python daymap.py <YYYY-MM-DD>
Density rule on every recorder take of that day (numbers only, no audio content printed).
active second = mic or system over its threshold; share of active seconds in a centred 5-min window;
a conversation block opens at share >= 0.50 and closes at share <= 0.25 (hysteresis), min 5 min;
remaining time with any activity = solo; no activity for >= 10 min = silence.
Then, where a transcript exists, voices (>= 30 s talk in the block) and questions per 10 min."""
import sys,os,glob,json,re,subprocess,numpy as np
day=sys.argv[1]; REC=os.path.expanduser("~/Documents/Distavo/recordings"); WORK=os.path.expanduser("~/Library/Application Support/Distavo/work")
def hm(s): s=int(s); return f"{s//3600:02d}:{s%3600//60:02d}"
def levels(src):
    out="lv_"+re.sub(r"\W","_",os.path.basename(src))+".npz"
    if not os.path.exists(out):
        SR=8000; p=subprocess.Popen(["ffmpeg","-v","error","-i",src,"-ar",str(SR),"-ac","2","-f","s16le","-"],stdout=subprocess.PIPE)
        L=[];R=[]
        while True:
            b=p.stdout.read(SR*4)
            if len(b)<SR*4: break
            a=np.frombuffer(b,dtype=np.int16).reshape(-1,2).astype(np.float32)/32768
            L.append(np.sqrt((a[:,0]**2).mean()));R.append(np.sqrt((a[:,1]**2).mean()))
        np.savez(out,L=np.array(L),R=np.array(R))
    d=np.load(out); return d["L"],d["R"]
takes=[]
for f in sorted(glob.glob(f"{REC}/Meeting {day} *.wav")):
    if os.stat(f).st_gid!=20: continue   # skip pieces not saved by the recorder (group wheel)
    m=re.search(r"(\d\d)\.(\d\d)\.(\d\d)\.wav$",f); t0=int(m[1])*3600+int(m[2])*60+int(m[3])
    L,R=levels(f); takes.append((t0,L,R,f))
a0=takes[0][0]; a1=max(t0+len(L) for t0,L,R,f in takes); n=a1-a0
L=np.full(n,np.nan);R=np.full(n,np.nan)
for t0,l,r,f in takes: L[t0-a0:t0-a0+len(l)]=l; R[t0-a0:t0-a0+len(r)]=r
rec=~np.isnan(L)
def thr(x):
    v=x[rec]; p10,p90=np.percentile(v,10),np.percentile(v,90)
    return None if (p90<0.003 or p90<4*max(p10,1e-6)) else max(0.003,float(np.sqrt(max(p10,1e-6)*p90)))
tL,tR=thr(L),thr(R)
act=np.zeros(n,bool)
if tL: act|=np.nan_to_num(L)>tL
if tR: act|=np.nan_to_num(R)>tR
print(f"{day}: {len(takes)} takes, {hm(a0)}-{hm(a1)}, recorded {rec.sum()/3600:.1f} h, thresholds mic {tL} sys {tR}, sys active {((np.nan_to_num(R)>0.003).sum()/max(rec.sum(),1))*100:.0f}%")
W=300; c=np.cumsum(np.concatenate([[0],act.astype(float)])); 
share=np.array([(c[min(n,i+W//2)]-c[max(0,i-W//2)])/W for i in range(n)])
blocks=[];i=0;on=False
for i in range(n):
    if not on and share[i]>=0.5: on=True;s=i
    elif on and share[i]<=0.25: on=False; blocks.append([s,i])
if on: blocks.append([s,n])
# trim each block to its first/last active second, drop short ones
conv=[]
for s,e in blocks:
    idx=np.where(act[s:e])[0]
    if len(idx) and idx[-1]-idx[0]>=300: conv.append((s+idx[0],s+idx[-1]))
# timeline
ev=[];p=0
for s,e in conv:
    if s>p: ev.append(("rest",p,s))
    ev.append(("CONVERSATION",s,e)); p=e
if p<n: ev.append(("rest",p,n))
# transcripts
segs=[]
for t0,l,r,f in takes:
    b=os.path.basename(f)[:-4].replace(" ","_"); j=f"{WORK}/{b}.segments.json"
    if os.path.exists(j):
        d=json.load(open(j)); d=d["segments"] if isinstance(d,dict) else d
        for x in d: segs.append((t0-a0+x["start"],min(x["end"]-x["start"],30),x.get("speaker","?"),x.get("text","").count("?")))
def stats(s,e):
    sp={};q=0
    for t,d,k,qq in segs:
        if s<=t<e: sp[k]=sp.get(k,0)+d; q+=qq
    v=sorted(sp.values(),reverse=True)
    return sum(1 for x in v if x>=30), q/max((e-s)/600,0.1), (v[1]/sum(v) if len(v)>1 else 0)
print("kind           from-to        min  active  voices  q/10min  2nd-voice-share")
for k,s,e in ev:
    a=act[s:e].mean() if e>s else 0
    if k=="rest":
        if (e-s)<60: continue
        k="silence" if act[s:e].sum()<20 else "solo/rest"
    vo,q,sh=stats(s,e) if segs else (0,0,0)
    print(f"{k:13s} {hm(a0+s)}-{hm(a0+e)} {(e-s)/60:6.0f} {a*100:6.0f}% {vo:6d} {q:8.1f} {sh*100:8.0f}%")
