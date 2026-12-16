# usage: cd <out dir of levels.py> && uv run --with numpy python <repo>/tools/noise-study/endings.py
# Levels in the long endings without clear sound (over 0.015 RMS). Numbers only.
import glob, numpy as np
A = [np.load(f) for f in sorted(glob.glob("lv*.npy"))]
def run(x):
    best = cur = 0
    for v in x:
        cur = cur+1 if v else 0; best = max(best, cur)
    return best
print("tail_min | mic p10 p50 p90 max | share<.003 <.008 | longest run <.003 <.008 (s) | recording floor p05 | sys max in tail")
for a in A:
    m = a[:,0]; s = a[:,1] if a.shape[1]>1 else np.zeros(len(m))
    idx = np.nonzero((m > .015) | (s > .015))[0]
    t = len(a) - 1 - (idx[-1] if len(idx) else 0)
    if t <= 300: continue
    x = m[-t:]
    print("%5.1f | %.4f %.4f %.4f %.4f | %.2f %.2f | %4d %4d | %.4f | %.4f" % (t/60, *np.percentile(x,[10,50,90]), x.max(), np.mean(x<.003), np.mean(x<.008), run(x<.003), run(x<.008), np.percentile(m,5), s[-t:].max()))
