# usage: cd <out dir of levels.py> && uv run --with numpy python <repo>/tools/noise-study/floor.py
# How much the microphone noise floor differs between recordings and inside one. Numbers only.
import glob, numpy as np, math
fs = sorted(glob.glob("lv*.npy"))
A = [np.load(f) for f in fs]
tot = sum(len(a) for a in A)/3600
print("files", len(A), "hours %.1f" % tot)
# system channel sanity
st = [a for a in A if a.shape[1] > 1]
print("stereo files", len(st), "max system level", max(float(a[:,1].max()) for a in st), "files with system>0.003 ever", sum(1 for a in st if (a[:,1] > .003).any()))
fl = np.array([np.percentile(a[:,0], 5) for a in A])
print("floor (p05) across recordings: min %.4f median %.4f max %.4f, ratio %.0fx = %.0f dB" % (fl.min(), np.median(fl), fl.max(), fl.max()/fl.min(), 20*math.log10(fl.max()/fl.min())))
for lo, hi in [(0,.0005),(.0005,.001),(.001,.003),(.003,.008),(.008,1)]:
    print("  floor %.4f-%.4f: %d recordings" % (lo, hi, ((fl>=lo)&(fl<hi)).sum()))
# does the quietest 10 s of the first minute predict the floor of the whole recording?
r = []
for a in A:
    m = a[:,0]
    if len(m) < 600: continue
    first = np.sort(m[:60])[:10].mean()
    r.append(20*math.log10(max(first,1e-6)/max(np.percentile(m,5),1e-6)))
r = np.array(r)
print("first-minute quietest 10 s vs whole-recording floor, dB: median %.1f, p10 %.1f, p90 %.1f, within 6 dB: %.0f%%" % (np.median(r), np.percentile(r,10), np.percentile(r,90), 100*np.mean(np.abs(r)<6)))
# drift inside a recording: floor of each 10-min block vs the recording floor
d = []
for a in A:
    m = a[:,0]
    b = [np.percentile(m[i:i+600],5) for i in range(0, len(m)-599, 600)]
    if len(b) >= 3: d.append(20*math.log10(max(b)/max(min(b),1e-6)))
d = np.array(d)
print("floor drift between 10-min blocks of one recording, dB: median %.1f, p90 %.1f, over 12 dB in %d of %d" % (np.median(d), np.percentile(d,90), (d>12).sum(), len(d)))
# quiet runs: fixed gate vs the two-meetings rule (geometric mean of p10 and p90 when p90 >= 4 p10)
def longest(m, t):
    best = cur = 0
    for v in m:
        cur = cur+1 if v < t else 0
        best = max(best, cur)
    return best
never = 0; rows = []
for a in A:
    m = a[:,0]; p10, p90 = np.percentile(m,10), np.percentile(m,90)
    thr = math.sqrt(p10*p90) if p90 >= 4*p10 else None
    g = longest(m, .003)
    ad = longest(m, min(max(thr, .003), .008)) if thr else g
    rows.append((g, ad))
    if np.mean(m < .003) < .05: never += 1
rows = np.array(rows)
print("recordings where under 5%% of seconds are under the fixed gate: %d of %d" % (never, len(A)))
print("longest quiet run, s: fixed gate median %d; bounded adaptive median %d; recordings with a 60 s run: gate %d, adaptive %d" % (np.median(rows[:,0]), np.median(rows[:,1]), (rows[:,0]>=60).sum(), (rows[:,1]>=60).sum()))
# tail: last 120 s all under gate? (a forgotten recording)
print("recordings ending with 120 s under the gate: %d; under 0.008: %d" % (sum(1 for a in A if len(a)>120 and (a[-120:,0] < .003).all()), sum(1 for a in A if len(a)>120 and (a[-120:,0] < .008).all())))
