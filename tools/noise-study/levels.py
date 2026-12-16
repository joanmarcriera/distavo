# usage: uv run --with soundfile --with numpy python levels.py <recordings dir> <out dir>
# Per-second RMS per channel of every WAV; prints numbers only (files are numbered, never named).
import sys, os, glob, numpy as np, soundfile as sf
src, out = sys.argv[1], sys.argv[2]
files = sorted(glob.glob(os.path.join(src, "**", "*.wav"), recursive=True), key=os.path.getmtime)
def run_under(x, t):
    best = cur = 0
    for v in x:
        cur = cur + 1 if v < t else 0
        best = max(best, cur)
    return best
print("n mtime ch sr min | mic p05 p10 p50 p90 <.003 <.008 run<.003 | sys p10 p90 <.003")
for i, f in enumerate(files):
    try:
        info = sf.info(f)
        sr, ch = info.samplerate, info.channels
        rows = []
        with sf.SoundFile(f) as h:
            while True:
                b = h.read(sr, dtype="float32", always_2d=True)
                if len(b) == 0: break
                rows.append(np.sqrt((b.astype(np.float64) ** 2).mean(axis=0)))
        a = np.array(rows)
        np.save(os.path.join(out, f"lv{i:02d}.npy"), a)
        m = a[:, 0]; s = a[:, 1] if ch > 1 else np.zeros(len(m))
        import time
        q = lambda x, p: np.percentile(x, p)
        print(f"{i:02d} {time.strftime('%d-%H:%M', time.localtime(os.path.getmtime(f)))} {ch} {sr} {len(m)/60:5.1f} | "
              f"{q(m,5):.4f} {q(m,10):.4f} {q(m,50):.4f} {q(m,90):.4f} {np.mean(m<.003):.2f} {np.mean(m<.008):.2f} {run_under(m,.003):4d} | "
              f"{q(s,10):.4f} {q(s,90):.4f} {np.mean(s<.003):.2f}")
    except Exception as e:
        print(f"{i:02d} error {type(e).__name__}")
