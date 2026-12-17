# usage: cd <out dir of levels.py> && uv run --with numpy python <repo>/tools/noise-study/rules.py
# Replays six silence rules over the per-second levels: stops, right stops, clear sound lost. Numbers only.
import glob, numpy as np, math
A = [np.load(f) for f in sorted(glob.glob("lv*.npy"))]
GATE, CEIL = .003, .008
def thr(levels):
    s = np.sort(levels); lo, hi = s[int((len(s)-1)*.1)], s[int((len(s)-1)*.9)]
    ad = math.sqrt(lo*hi) if hi >= GATE and hi >= 4*lo else 2*hi
    return min(max(ad, GATE), CEIL)
def sim(a, wait, adaptive=False, blip=0, blipmax=None, share=.8):
    """index of the first stop, or None. Quiet stretch as in DaySessionCutter rule 4."""
    m = a[:,0]; s = a[:,1] if a.shape[1] > 1 else np.zeros(len(m))
    tm = ts = GATE; quiet = 0; loudin = 0; run = 0; heard = False
    for i in range(len(m)):
        if adaptive and i % 60 == 0 and i >= 60: tm, ts = thr(m[:i]), thr(s[:i])
        q = m[i] < tm and s[i] < ts
        if q:
            quiet += 1; run = 0
        else:
            run += 1
            small = blip and run <= blip and quiet > 0 and (blipmax is None or max(m[i], s[i]) < blipmax)
            if small: quiet += 1; loudin += 1
            else:
                if quiet > 0 and blip and run > blip: pass
                quiet = 0; loudin = 0; heard = True
                continue
        if heard and quiet >= wait and loudin <= (1-share)*quiet: return i
    return None
tails = []
for a in A:
    loud = (a[:,0] > .015) | ((a[:,1] > .015) if a.shape[1]>1 else False)
    idx = np.nonzero(loud)[0]; tails.append(len(a)-1-(idx[-1] if len(idx) else 0))
total_tail = sum(t for t in tails if t > 300)
variants = [("A today: fixed gate", dict()), ("B gate + 2 s blips", dict(blip=2)), ("C gate + 2 s blips under 0.015", dict(blip=2, blipmax=.015)),
            ("D adaptive", dict(adaptive=True)), ("E adaptive + 2 s blips under 0.015", dict(adaptive=True, blip=2, blipmax=.015)),
            ("F gate + 3 s blips under 0.015, 90% quiet", dict(blip=3, blipmax=.015, share=.9))]
for wait in (120, 300, 600):
    print("--- stop after %d min of quiet" % (wait/60))
    for name, kw in variants:
        stops = wrong = caught = 0; lost = 0; saved = 0; worst = 0
        for a, t in zip(A, tails):
            i = sim(a, wait, **kw)
            if i is None: continue
            stops += 1
            after = a[i+1:]
            l = int(((after[:,0] > .015) | ((after[:,1] > .015) if a.shape[1]>1 else False)).sum())
            if l >= 30: wrong += 1; lost += l; worst = max(worst, l)
            else:
                saved += len(after)
                if t > 300: caught += 1
        print("%-42s stops %2d | right (nothing clear after) %2d, of the 6 long endings %d, silence saved %4.0f min | wrong %2d, clear sound lost %4.0f min, worst %3.0f min"
              % (name, stops, stops-wrong, caught, saved/60, wrong, lost/60, worst/60))
