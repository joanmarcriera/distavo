"""Usage: python tocsv.py <out.csv> <npz>...  -- per-second mic,system levels of consecutive takes as CSV."""
import sys,numpy as np
with open(sys.argv[1],"w") as o:
    for f in sys.argv[2:]:
        d=np.load(f)
        for l,r in zip(d["L"],d["R"]): o.write(f"{l:.6f},{r:.6f}\n")
