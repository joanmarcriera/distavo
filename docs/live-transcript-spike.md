# Live transcript spike

Goal: rolling text at most 5-8 s behind speech while the built-in recorder runs, in English, Catalan and
Spanish, with bounded memory over an 8-hour day. It must not touch the recording or the final transcript, which
the pipeline still makes from the finished file.

Measured 2026-12-04 on an Apple Silicon Mac with 48 GB of memory and 15 cores, using the owner's own recordings
read-only (R1..R5 below; no text, names or file names leave the measurement).

## Recommendation

**Verdict:**

- **Live text in English** (and the other Parakeet languages): good enough. It is built as `LiveTranscriber` +
  `ParakeetLiveDecoder`.
- **Live text in Catalan:** not built.
  - Whisper turbo pinned to `ca` can meet the delay (shown p95 7.2 s) only by spending about 0.75-0.8 CPU cores
    per side. Its GPU-side objects stayed flat over a 2-hour real-time run (see "Long runs"); 8 hours is
    still unmeasured.
  - BSC cannot keep up, and Parakeet has no Catalan.
  - The engine choice and delays below apply to English.

- **Engine:** NVIDIA Parakeet TDT v3 through FluidAudio, the "Fast" model already on disk. One model is loaded
  per recording and released at stop. It runs on the Neural Engine, never the GPU, so it is outside the Whisper
  GPU-decoder leak.
- **Window scheme:** fixed windows. Every 3 s, decode the newest 14 s, starting 6 s before the committed time.
  Words become final once they are 3 s old; newer words are shown as tentative and replaced by the next window.
  The two sides (microphone, system) take turns on the one model.
- **Expected delay:** shown text trails speech by a median of about 2 s, p95 about 5 s, worst case about 6 s.
  Final text trails by a median of about 4.5 s.
- **Expected cost:** about 0.03-0.05 CPU cores and a real-time factor of about 0.03 for two sides. Each window
  decodes in about 0.1 s.
- **Expected memory:** the Parakeet model plus a 30 s ring per side (about 4 MB). Over 30 minutes with two
  sides, the process footprint rose 7 MB and flattened after minute 10. There are no `MPSNDArray` objects, and
  `IOSurface` went down. A linear extrapolation to 8 hours stays under 100 MB.
  - Resident memory (RSS) did rise, by 100 MB in 30 minutes, while the footprint stayed flat. Those are clean
    pages (see the memory section).
  - An 8-hour run at real time (two sides, synthetic speech) has since passed: see "Long runs".
- **Agreement with the final transcript:** recall 0.92-0.94 and precision 0.93-0.97 against the final transcript.
  The whole-excerpt Parakeet ceiling is 0.97-0.99, so the live text is a usable aid but not the record. That
  holds by design: the final transcript is untouched.
- **Spanish:** no real Spanish-dominant recording exists in the data. On synthetic Spanish speech with the
  `es` hint the live text has a WER of 0.5-0.7% and English-like delays (see "Long runs"); real speech is
  still unmeasured.
- **Catalan:** Parakeet has no Catalan, so live Catalan through it gives recall of 0.05-0.17: text in the wrong
  language.
  - Recommendation: start live text only when the meeting is known not to be Catalan, meaning its language is
    set or the owner's "Languages I speak" leaves Catalan out. Otherwise show "live text is not available for
    Catalan".
  - If a slower Catalan aid is still wanted, turbo pinned to `ca` is the candidate. Its windows would need a
    decoder that fits a 3 s hop, and it needs an 8-hour `IOSurface` soak first. It is not built here.
- **Mixed meetings** (Catalan with English): the same rule applies. A live engine that is not told the language
  writes Catalan stretches as wrong-language text.

## Numbers

Method:

- Harness: `apple/DistavoEmbedded/Tests/DistavoEmbeddedTests/LiveTranscriptSpikeLiveTests.swift`, skipped
  unless `DISTAVO_LIVE_SPIKE_PLAN` names a plan JSON kept outside the repo. It prints numbers only.
- Models are APFS clones of the models folder in a scratch directory. Nothing was written under the Distavo
  folders.
- "Live" uses a virtual clock:
  - Audio second t becomes available at clock t.
  - A decode starts when the one decoder is free and the planner asks for it.
  - It takes its measured wall time, and its words appear at the clock when it ends.
  - Both sides of a stereo file share the decoder, alternating.
- **Shown delay:** clock when a word first appears, tentative or final, minus the word's end. **Committed delay:**
  clock when it becomes final, minus its end. **Changed:** share of tentative words shown that no final word
  matched (same text, start within 0.5 s).
- **Recall / precision:** multiset word overlap with the final transcript's timed words (`.segments.json`) in the
  same span. Recall is shared / reference words; precision is shared / live words.
- **Agreement is not accuracy.** The reference is whatever engine made the final transcript.
  - On R2, offline Parakeet matches it at 0.99, so the English references were very likely made by Parakeet.
  - The Catalan reference was likely made by a BSC model, which explains BSC's 0.976 precision.
  - A lower score for Whisper on English therefore means "differs from Parakeet", not "is wrong".
  - The recommendation rests on delay, cost and memory. Agreement only shows whether the live text is the same
    text as the final note.
- **CPU cores:** process CPU seconds per audio second, which equals the load when run at real time. The Neural
  Engine's time is not CPU time.
- **MB:** `phys_footprint`, sampled every 60 s of audio. Peak includes the 16 kHz copy of the excerpt that the
  harness holds (about 38 MB per 10 minutes per side). Growth is from the second sample to the last.
- The "variants" rows ran while other measurements were running, so their decode times include some
  contention. Their recall figures do not depend on timing.
- Load time: the first load of Parakeet took 12.9 s, which includes the Core ML compile. Later loads from the
  cache took under 0.2 s.

Recordings:

- **R1:** English, stereo (microphone and system kept as two sides), first 10 minutes.
- **R2:** English, mono, first 10 minutes.
- **R3:** Catalan, 16 kHz mono work WAV, minutes 10-20.
- **R4:** Catalan, quiet (32 reference words in 10 minutes), minutes 10-20.
- **R5:** English, stereo, first 30 minutes (soak).

Schemes:

- **offline:** the whole excerpt at once (ceiling).
- **fixed hH wW lL mM:** hop H s, window up to W s, left context L s, commit margin M s (default 1.5).
- **pause:** decode a speech segment once when a 0.4 s pause or 12 s closes it.
- **fluid:** FluidAudio's own `SlidingWindowAsrManager`, with chunk + right context as given.

### A. Parakeet, own windows (fixed and pause) and offline

| Run | Scheme | Audio s x sides | RTF | Decode med / max s | Shown delay med / p95 / max s | Committed delay med / p95 / max s | Changed | Recall / precision | CPU cores | MB peak / growth | Load s |
|---|---|---|---|---|---|---|---|---|---|---|---|
| R1 en, stereo | offline | 600 x 2 | 0.005 | 1.96 / 3.5 | - | - | - | 0.969 / 0.965 | 0.02 | 135.4 / - | 0.14 |
| R1 en, stereo | fixed h2 w12 l4 | 600 x 2 | 0.035 | 0.07 / 0.17 | 1.42 / 3 / 3.96 | 2.59 / 3.51 / 5.31 | 17% | 0.877 / 0.919 | 0.06 | 105.5 / 4.9 | 0.07 |
| R1 en, stereo | fixed h1 w8 l3 m1.2 | 600 x 2 | 0.069 | 0.07 / 0.17 | 0.85 / 2.02 / 2.79 | 1.78 / 2.26 / 3.03 | 26% | 0.832 / 0.905 | 0.11 | 107.5 / 4.6 | 0.16 |
| R1 en, stereo | fixed h2 w12 l4 m2.5 | 600 x 2 | 0.04 | 0.08 / 0.33 | 1.39 / 3.7 / 5.36 | 3.58 / 4.52 / 6.47 | 16% | 0.889 / 0.913 | 0.07 | 123.9 / 2.2 | 0.11 |
| R1 en, stereo | fixed h2 w14 l5 m3 | 600 x 2 | 0.043 | 0.08 / 0.17 | 1.46 / 4.27 / 5.45 | 4.13 / 5.03 / 5.61 | 19% | 0.887 / 0.927 | 0.08 | 123.6 / 2 | 0.09 |
| R1 en, stereo | fixed h2 w14 l8 m2.5 | 600 x 2 | 0.045 | 0.09 / 0.16 | 1.4 / 3.62 / 4.59 | 3.61 / 4.51 / 5.18 | 14% | 0.892 / 0.931 | 0.08 | 114.4 / 8.4 | 0.08 |
| **R1 en, stereo** | **fixed h3 w14 l6 m3 (chosen)** | 600 x 2 | 0.031 | 0.09 / 0.27 | 1.96 / 4.99 / 6.2 | 4.54 / 5.97 / 6.36 | 12% | 0.915 / 0.934 | 0.06 | 125.6 / -9.9 | 0.09 |
| R1 en, stereo | pause max12 | 600 x 2 | 0.009 | 0.07 / 0.14 | 2.77 / 8.02 / 10.73 | same | 0% | 0.853 / 0.917 | 0.02 | 125.7 / 6.4 | 0.1 |
| R2 en, mono | offline | 600 x 1 | 0.006 | 3.46 | - | - | - | 0.99 / 0.985 | 0.01 | 80.1 / - | 0.09 |
| R2 en, mono | fixed h2 w12 l4 | 600 x 1 | 0.045 | 0.08 / 0.23 | 1.33 / 2.82 / 3.66 | 2.6 / 3.51 / 3.96 | 12% | 0.935 / 0.965 | 0.04 | 82.7 / 10.8 | 0.07 |
| R2 en, mono | fixed h1 w8 l3 m1.2 | 600 x 1 | 0.083 | 0.08 / 0.24 | 0.81 / 1.89 / 2.47 | 1.79 / 2.26 / 4.08 | 25% | 0.868 / 0.968 | 0.07 | 73.3 / -0.4 | 0.14 |
| R2 en, mono | fixed h2 w12 l4 m2.5 | 600 x 1 | 0.049 | 0.1 / 0.16 | 1.35 / 3.32 / 4.42 | 3.62 / 4.53 / 6.27 | 11% | 0.936 / 0.965 | 0.04 | 111.9 / -32.4 | 0.08 |
| R2 en, mono | fixed h2 w14 l5 m3 | 600 x 1 | 0.049 | 0.1 / 0.19 | 1.37 / 3.99 / 5.31 | 4.08 / 5.02 / 6.22 | 11% | 0.941 / 0.973 | 0.05 | 86.1 / 6 | 0.11 |
| R2 en, mono | fixed h2 w14 l8 m2.5 | 600 x 1 | 0.051 | 0.1 / 0.15 | 1.35 / 3.32 / 4.91 | 3.58 / 4.52 / 5.62 | 11% | 0.938 / 0.966 | 0.05 | 74.7 / 2.9 | 0.08 |
| **R2 en, mono** | **fixed h3 w14 l6 m3 (chosen)** | 600 x 1 | 0.033 | 0.1 / 0.16 | 1.86 / 4.44 / 6.21 | 4.6 / 5.96 / 8.18 | 8% | 0.937 / 0.966 | 0.03 | 68.3 / 1.3 | 0.12 |
| R2 en, mono | pause max12 | 600 x 1 | 0.016 | 0.07 / 0.15 | 2.83 / 8.4 / 11.45 | same | 0% | 0.853 / 0.962 | 0.02 | 93.2 / 1.9 | 0.1 |
| R3 ca | offline | 600 x 1 | 0.012 | 7.23 | - | - | - | 0.049 / 0.165 | 0.02 | 89.5 / - | 0.08 |
| R3 ca | fixed h2 w12 l4 | 600 x 1 | 0.04 | 0.08 / 0.27 | 2.19 / 3.45 / 5.36 | 2.57 / 3.53 / 5.36 | 74% | 0.07 / 0.247 | 0.04 | 70.4 / 5 | 0.08 |
| R3 ca | fixed h1 w8 l3 m1.2 | 600 x 1 | 0.081 | 0.08 / 0.21 | 1.57 / 2.28 / 3.54 | 1.81 / 2.31 / 3.54 | 72% | 0.153 / 0.365 | 0.07 | 72 / 4.1 | 0.09 |
| R3 ca | pause max12 | 600 x 1 | 0.024 | 0.08 / 0.12 | 1.86 / 6.48 / 11.47 | same | 0% | 0.153 / 0.319 | 0.02 | 104.6 / -4.8 | 0.09 |
| R4 ca, quiet | offline | 600 x 1 | 0.008 | 4.9 | - | - | - | 0.207 / 0.273 | 0.01 | 101.5 / - | 0.08 |
| R4 ca, quiet | fixed h2 w12 l4 | 600 x 1 | 0.041 | 0.08 / 0.18 | 2.57 / 3.57 / 4.29 | 2.67 / 3.57 / 4.29 | 95% | 0.069 / 0.059 | 0.03 | 108.1 / 3.5 | 0.08 |
| R4 ca, quiet | fixed h1 w8 l3 m1.2 | 600 x 1 | 0.08 | 0.08 / 0.21 | 1.8 / 2.47 / 2.64 | same | 94% | 0.172 / 0.263 | 0.06 | 101.2 / -0.5 | 0.09 |
| R4 ca, quiet | pause max12 | 600 x 1 | 0.02 | 0.08 / 0.1 | 0.31 / 0.87 / 1.96 | same | 0% | 0.103 / 0.094 | 0.02 | 113.5 / -19.6 | 0.09 |

Notes:

- Committed text never changes. "Changed" counts only tentative words.
- The short windows (h1 w8) are faster but lose 5-7 recall points.
- A larger commit margin and more left context won back 2-4 points on R1.
- The pause scheme makes no revisions, but its delay follows the length of the utterance: p95 8 s, worst case
  11 s. It is over the goal.
- R1 and R2 both lose 3-8 points of recall against offline. That is the price of 14 s of context instead of the
  whole meeting.

### B. FluidAudio's own streaming API

The checked-out FluidAudio (revision 41540ea) offers four streaming paths:

- `SlidingWindowAsrManager`: Parakeet TDT v3, the model on disk.
- `StreamingNemotronAsrManager`: English only, int8 encoder of about 564 MB, a new download.
- `StreamingNemotronMultilingualAsrManager`: en, es, fr, it, pt, de, zh and ja, with no Catalan. Its README
  says it is converted locally on Linux with CUDA; Models.md mentions a Hugging Face repo.
- `StreamingUnifiedAsrManager`: English only.

Only the first needs no new model, so only it was measured. The others are listed under "Not measured".

| Run | Scheme | Audio s x sides | RTF | Decode med / max s | Delay med / p95 / max s | Recall / precision | CPU cores | MB peak / growth |
|---|---|---|---|---|---|---|---|---|
| R1 en, stereo | fluid c4 r1.5 | 600 x 2 | 0.035 | 0.13 / 0.45 | 3.92 / 11.59 / 13.19 | 0.961 / 0.502 | 0.05 | 135.8 / -0.6 |
| R1 en, stereo | fluid default 11+2 | 600 x 2 | 0.008 | 0.08 / 0.14 | 5.7 / 10.7 / 12.57 | 0.914 / 0.913 | 0.01 | 217.3 / -60.8 |
| R2 en, mono | fluid c4 r1.5 | 600 x 1 | 0.022 | 0.09 / 0.11 | 5.27 / 11.91 / 13.12 | 0.985 / 0.407 | 0.02 | 73.9 / 0.2 |
| R2 en, mono | fluid default 11+2 | 600 x 1 | 0.008 | 0.09 / 0.13 | 5.38 / 10.62 / 12.97 | 0.941 / 0.954 | 0.01 | 106.1 / -10 |
| R3 ca | fluid c4 r1.5 | 600 x 1 | 0.026 | 0.1 / 0.15 | 3.6 / 10.63 / 12.97 | 0.068 / 0.178 | 0.03 | 103.6 / -36 |
| R3 ca | fluid default 11+2 | 600 x 1 | 0.009 | 0.1 / 0.14 | 5.38 / 11.46 / 12.73 | 0.032 / 0.172 | 0.01 | 136 / -51.8 |
| R4 ca, quiet | fluid c4 r1.5 | 600 x 1 | 0.027 | 0.11 / 0.19 | 5.7 / 13.05 / 13.16 | 0.276 / 0.143 | 0.03 | 141.3 / -39.5 |
| R4 ca, quiet | fluid default 11+2 | 600 x 1 | 0.01 | 0.11 / 0.16 | 3.98 / 12.71 / 12.75 | 0.069 / 0.222 | 0.01 | 137.3 / -68.6 |

Why B is not chosen:

- It emits a chunk only after chunk + right context, so p95 delay is 10-13 s with the default 11+2. That is over
  the goal.
- With a 4 s chunk, precision falls to 0.4-0.5: the same words are emitted twice across windows.
- `accumulatedTokens` grows for the whole session and is passed to every window.
- `streamAudio` feeds an unbounded `AsyncStream`, so nothing pushes back on the producer.

### C. WhisperKit on windows (Catalan's only option)

Setup:

- The language was pinned (`en` / `ca`) and the text decoder ran on the CPU (the leak rule); the encoder used
  WhisperKit's default.
- Windows: hop 3 s, up to 12 s, left context 4 s, margin 1.5 s.
- WhisperKit's own `AudioStreamTranscriber` was not used. It is tied to its microphone recorder, keeps every
  sample of the session, and re-decodes from the last confirmed segment, so neither its input nor its memory is
  bounded.
- Load times include the first Core ML compile of each copied model: 18 s for small, 111 s for turbo and 93 s
  for BSC. A cached load takes 0.5-1.5 s.

| Run | Model | Audio s | RTF | Decode med / max s | Shown delay med / p95 / max s | Committed delay med / p95 / max s | Changed | Recall / precision | CPU cores | MB peak / growth | Skipped |
|---|---|---|---|---|---|---|---|---|---|---|---|
| R2 en | small | 300 | 0.229 | 0.7 / 1.16 | 2.56 / 4.38 / 5.35 | 3.74 / 5.11 / 5.55 | 21% | 0.794 / 0.926 | 0.3 | 155.7 / -1.8 | 0 |
| R2 en | turbo | 300 | 0.34 | 1.22 / 2.05 | 3.49 / 6.88 / 9.12 | 4.65 / 8.2 / 9.55 | 16% | 0.852 / 0.957 | 0.38 | 389.6 / 54.7 | 0 |
| R3 ca | small | 300 | 0.369 | 0.99 / 7.52 | 3.76 / 13.15 / 17.45 | 4.59 / 13.15 / 17.45 | 41% | 0.715 / 0.834 | 0.52 | 396.3 / 0.5 | 9.8 s |
| R3 ca | turbo | 300 | 0.407 | 1.8 / 12.29 | 5.2 / 10.84 / 16.33 | 6.33 / 11.13 / 16.33 | 32% | 0.807 / 0.913 | 0.51 | 303.8 / 0 | 3.6 s |
| R3 ca | BSC Catalan 3370 h | 180 | 0.574 | 6.49 / 45.15 | 12.73 / 18.11 / 48.65 | same | 95% | 0.529 / 0.976 | 0.83 | 180.1 / -0.1 | 77.6 s |

For comparison, Parakeet on R3 reached recall 0.05-0.15 (table A).

Findings:

- **On English, Parakeet beats Whisper on cost and delay:** Whisper costs about 7-10 times more and is further
  behind. Its lower agreement (0.79-0.85 against 0.94) mostly means it differs from a Parakeet-made reference;
  see the caveat under Method.
- **Catalan:**
  - turbo pinned to `ca` gives the best live Catalan: recall 0.81 and precision 0.91.
  - Its median delay is 5.2 s, but p95 is 10.8 s and the worst case 16 s.
  - The tail comes from a few windows that take up to 12 s to decode (temperature fallbacks and repetition),
    after which the planner skips audio.
- **BSC large-v3:** with the decoder on the CPU, it cannot keep up. Decodes take a median of 6.5 s per window,
  and 78 of 180 s were skipped.

Follow-up: turbo with the window decode capped (no temperature fallback, at most 96 tokens), and the chosen
windows (14 s, left context 6 s, margin 3 s):

| Run | Model / scheme | Audio s | RTF | Decode med / max s | Shown delay med / p95 / max s | Committed delay med / p95 / max s | Changed | Recall / precision | CPU cores | Skipped |
|---|---|---|---|---|---|---|---|---|---|---|
| R3 ca | turbo h3, no fallback, 96 tokens | 300 | 0.366 | 2.06 / 3.61 | 5.66 / 9.96 / 16 | 7.97 / 11.02 / 16 | 27% | 0.792 / 0.895 | 0.46 | 1.2 s |
| R3 ca | turbo h4, no fallback, 96 tokens | 300 | 0.331 | 2.03 / 2.96 | 6.33 / 13.22 / 15.63 | 8.06 / 13.34 / 15.63 | 29% | 0.795 / 0.86 | 0.42 | 4.9 s |
| R4 ca, quiet | turbo h3, no fallback, 96 tokens | 300 | 0.174 | 0.52 / 0.72 | no words | no words | - | 0 / 0 | 0.11 | 0 |
| R2 en | turbo h3, no fallback, 96 tokens | 300 | 0.332 | 1.46 / 2.11 | 4.53 / 8.63 / 10.99 | 6.86 / 10.37 / 11.01 | 18% | 0.828 / 0.967 | 0.39 | 0 |

| R3 ca | turbo, hop held at 3 s (maxHop 3), no fallback, 96 tokens | 300 | 0.597 | 1.8 / 3.5 | 3.97 / 7.23 / 9.25 | 6.32 / 8.1 / 9.41 | 23% | 0.802 / 0.901 | 0.74 | 0 |

What changed:

- **Capping the decode** removed the 12-16 s windows; the worst decode is now 3.5-3.6 s.
- **Widened hop in the first two rows:** a 2 s decode is more than half of a 3 s hop, so `LiveWindowPlanner`
  doubled the hop and the text fell further behind.
- **Hop held at 3 s (last row):** shown p95 is 7.2 s and the worst case 9.3 s, so the delay goal is met. The
  cost is 0.74 CPU cores.
- **No queueing either way:** the planner asks for a window only after the previous decode ends. Widening the
  hop is a choice to spend less CPU, at the price of more delay.
- **Quiet Catalan excerpt:** turbo wrote nothing (the reference has a few words). It also invented nothing.

**Catalan verdict: possible, but not built.**

- **Delay can be met:** turbo pinned to `ca`, with decodes capped and the hop held at 3 s, gives shown text
  p95 7.2 s and agreement 0.80 / 0.90.
- **It is still not built, for three reasons:**
  1. It needs about 0.75 CPU cores for one side for the whole meeting, and twice that for two sides.
  2. Its memory over hours was unproven: in the 30-minute turbo soak, `IOSurface` rose from 66 to 253 and the
     footprint swung by 60 MB. A later 2-hour real-time run held `IOSurface` at 64-72 (see "Long runs");
     8 hours is still unmeasured.
  3. Its last-resort widening raises the delay past the goal whenever the Mac is busy.
- **Before building it:** run an 8-hour real-time soak with `heap` counts, then add a `WhisperLiveDecoder` with
  `maxHop` equal to `hop`. The windowing, stitching and seam are shared and need no changes.
- **The other engines:** BSC is far too slow with its decoder on the CPU, and Parakeet has no Catalan at all.

### Memory over 30 minutes

All three runs below used R5 (English), 1,800 s of audio, with one model kept loaded for the whole run.
Footprint was sampled every minute of audio. `heap` counts were taken after about 2 minutes and at the end.

| Engine / scheme | Sides | Footprint min 1 → min 30 | Range | `heap` MPSNDArray / IOSurface / AGX at ~2 min → end | Shown delay med / p95 / max s | Recall / precision |
|---|---|---|---|---|---|---|
| Parakeet fixed h3 w14 l6 m3 (chosen) | 2 | 252.6 → 259.7 MB | 252.6-261.1 | 0 / 548 / 26 → 0 / 400 / 26 | 1.89 / 4.42 / 6.06 | 0.947 / 0.970 |
| FluidAudio `SlidingWindowAsrManager` c4 r1.5 | 1 (mixed) | 392.3 → 394.3 MB | 392.3-396.2 | not taken | 4.48 / 11.83 / 13.12 | 0.989 / 0.466 |
| Whisper turbo h3 w12 l4, decoder on CPU | 1 (mixed) | 270.3 → 296.2 MB | 232.8-296.2, alternating | 61 / 66 / 152 → 61 / 253 / 152 | 3.44 / 7.21 / 24.01 | 0.818 / 0.956 |

A second Parakeet soak repeated this run in a process that had just run and released turbo, so its baseline is
higher. It added resident memory (`resident_size`) and the RSS of the Neural Engine daemon `aned`:

- Footprint: 569.8 → 572.2 MB (+1.3 MB after warm-up).
- `MPSNDArray` 4 → 4, `IOSurface` 563 → 411, `AGX` 124 → 124.
- Process RSS: 377 MB at about 2 minutes, 476 MB at 30 minutes.
- `aned` RSS: 2 MB → 2 MB.

The RSS rise with a flat footprint is clean or shared pages: mapped model files and pages faulted back in.
Clean pages can be dropped under pressure. Dirty memory (footprint) did not grow. The ANE program does not show
up as `aned` RSS. An 8-hour run at real time with RSS sampling is still the check to make before shipping.

Reading:

- **Parakeet** keeps one loaded model for the whole recording. In 30 minutes its footprint rose 7 MB, about
  0.2 MB per minute, and the trend flattens after minute 10.
  - No `MPSNDArray` objects exist. `IOSurface` went down and `AGX` stayed flat. Nothing shows the GPU-decoder
    leak pattern.
  - A straight-line extrapolation to 8 hours is under 100 MB. The live test asserts less than 100 MB of growth
    after the first minute.
  - The 250 MB baseline includes the harness's own 16 kHz copy of both sides (about 230 MB for 30 minutes x 2).
    Production holds a 30 s ring per side (about 4 MB).
- **Turbo with the CPU decoder:** `MPSNDArray` is flat (61), so the GPU leak is absent. `IOSurface` rose from 66
  to 253 in 28 minutes. Before turbo is used for hours, that would need a longer run to show whether it levels
  off.
- **All three:** CPU load at real time was 0.05 cores for Parakeet (two sides), 0.02 for FluidAudio (one side)
  and 0.35 for turbo (one side).

## The built transcriber on a real file, at real time

`LiveTranscriberLiveTests` (`DISTAVO_LIVE_TRANSCRIPT=1`) pushes a file in 100 ms blocks at wall-clock pace
through `LiveTranscriber` + `ParakeetLiveDecoder` with the default settings. Run of 2026-12-04 on R1, 180 s,
two sides:

| Measure | Value |
|---|---|
| Decodes / failures / skipped audio | 116 / 0 / 0 s |
| Decode time, mean / max | 0.091 / 0.212 s |
| Model load (cached) | 0.14 s |
| Lag of the shown text each time it moves on, median / p95 / max | 0.39 / 1.60 / 2.01 s |
| Final-line delay, median / p95 | 5.69 / 7.85 s |
| Footprint, first / last minute; growth after the first minute | 98.0 / 99.2 MB; -0.4 MB |

How to read the two delay rows:

- **Final-line delay** is longer than word delay because a line becomes final only when the next line starts
  (after a pause of 1 s or more) and its words are 3 s old.
- **Shown-text lag** counts the tentative words at the edge of each window.

The test asserts a median lag under 5 s, p95 under 8 s, no failures, no skipped audio at real time, and under
100 MB of growth.

## Where the tap goes (not wired)

What the recorder exposes today:

- `MeetingRecorder` has one IOProc block running on its serial `queue` (`AudioDeviceCreateIOProcIDWithBlock`,
  QoS user-initiated, not a real-time thread).
- `writeMixed` builds a non-interleaved stereo `AVAudioPCMBuffer` (`out`): channel 0 is the microphone and
  channel 1 is the system audio, at the tap's rate (48 kHz).
- It then writes that buffer to the `.part` file. Nothing else is public apart from `drainLevels()`.

Recommendation: tap `out` in `writeMixed`, right after the two channels are mixed and before `file.write`.

- Copy the two channels into a preallocated single-producer ring (lock-free, or the same short lock
  `LiveTranscriber.push` uses).
- Resample 48 kHz to 16 kHz and call `push(_:side:)` from a separate utility-QoS consumer. The recorder's queue
  then does only a memcpy.

Two rules for whoever wires it:

- **`replaceFrom` is per side.** An update replaces only the lines of its own `side` that start at or after
  `replaceFrom`. A log that applies "replace everything after T" to both sides would wipe the other side's
  lines. Convert to the live-assist lane's lines as `.microphone` = me, `.system` = them, `.mixed` = unknown.
- **Every stop path must call `finish()` or `cancel()`:** stop, discard, quit (`stopForQuit`), the
  "Was this two meetings?" split, a failed input switch, and the day-mode take ends.
  - The worker task keeps the transcriber, and so the loaded model, alive until one of them is called.
  - Discard and quit should call `cancel()`.
  - If the live text should stay on screen until the end, call `finish()`; it decodes the tail first.

Do not read the tail of the growing `.part` file:

- `AVAudioFile` writes the WAV length when the file is closed, so a reader has to guess where the valid data
  ends.
- The sample format depends on `recording.storage_format` (Float32 or Int16, #6670).
- Every window would add disk I/O on a file that may be in a synced folder.
- The data is already in memory one call earlier.

## Not measured

- **Spanish on real speech:** no Spanish-dominant recording in the data (synthetic Spanish: see "Long runs").
- **Nemotron streaming (English, and multilingual without Catalan) and Parakeet Unified streaming (English):**
  these need new model downloads, over 500 MB or built by local conversion, and none covers Catalan.
- **The Neural Engine Whisper decoder:** it truncated Catalan (#2158) and is not allowed.
- **The real recorder path:** TCC, the aggregate device, and the resampling cost on the recorder's queue. The
  spike fed finished files.
- **Diarisation within a side:** two people on the same side share one stream.
- **Microphone echo of the system side:** on loudspeakers it can show the other side's words twice.
- **Contention with a pipeline job:** the pipeline running Parakeet on another recording on the same Neural
  Engine at the same time was not tested.

## Long runs (5-6 Dec 2026)

Questions left open above: does `LiveTranscriber` + Parakeet stay bounded over an 8-hour day at real time; how
good and how fast is Parakeet on Spanish; and does Whisper turbo pinned to `ca` keep adding `IOSurface` objects.

Pass/fail rules, written before the data came in:

- **Footprint:** `phys_footprint` at the last sample minus at the first sample after 10 minutes (minute 12) is
  under 300 MB over 8 hours.
- **Leak markers** (`heap` counts of `MPSNDArray` and `IOSurface`): no monotonic rise. Pass when no count in the
  last hour is more than 10% above the highest count of the first hour, and the series does not rise at every
  step.

Harness: `LiveSoakLiveTests` (`apple/DistavoEmbedded/Tests/DistavoEmbeddedTests/LiveSoakLiveTests.swift`), skipped
unless `DISTAVO_LIVE_SOAK_PLAN` names a plan JSON. It pushes a file through the BUILT `LiveTranscriber` in 100 ms
blocks at real time, looping it, and appends one numbers-only line per interval. An outside script samples the
same process with `ps`, `footprint` and `heap` (each `heap` takes 1-3 s and suspends the process meanwhile).
Debug build of the test bundle, as in the spike. Models were APFS clones in a scratch folder; nothing was written
under the Distavo folders.

All audio here is **synthetic speech made with macOS `say`** from text written for the purpose, so the reference
text is exact and no recording of anyone is involved. Synthetic speech is clean, evenly paced and free of
crosstalk: **it is much easier than a real meeting**, so the error rates below are a floor, not what a real
call will give.

### Spanish and Catalan (synthetic)

Files: Spanish, 29 sentences (408 words) read by Mónica (es_ES, 147 s) and by Paulina (es_MX, 177 s); Catalan,
33 sentences (474 words) read by Montse (ca_ES, 190 s). One side each, real time, default `LiveTranscriber`
settings. WER = word-level edit distance against the written text after lower-casing and dropping punctuation
(apostrophes and hyphens split words). "Overlap" is the spike's multiset recall / precision, for comparison with
table A.

| Run (all synthetic) | Hint | WER | WER, accents ignored | Overlap recall / precision | Shown lag med / p95 / max s | Final-line delay med / p95 s | Decode mean / max s | Skipped | CPU cores |
|---|---|---|---|---|---|---|---|---|---|
| es Mónica, offline (whole file) | es | 0.007 | 0.005 | 0.993 / 0.995 | - | - | 0.62 s for 147 s | - | - |
| es Mónica, offline | none | 0.007 | 0.005 | 0.993 / 0.995 | - | - | - | - | - |
| es Paulina, offline | es | 0.005 | 0.002 | 0.995 / 0.995 | - | - | - | - | - |
| **es Mónica, live** | **es** | **0.007** | 0.007 | 0.993 / 0.998 | 0.20 / 0.52 / 1.12 | 5.24 / 6.57 | 0.123 / 0.224 | 0 | 0.05 |
| es Mónica, live | none | 0.037 | 0.034 | 0.963 / 0.995 | 0.19 / 0.59 / 1.19 | 4.94 / 6.25 | 0.133 / 0.872 | 0 | 0.05 |
| **es Paulina, live** | **es** | **0.005** | 0.002 | 0.995 / 0.995 | 0.18 / 0.43 / 1.27 | 5.53 / 6.10 | 0.124 / 0.459 | 0 | 0.05 |
| ca Montse, offline | none | 0.844 | 0.829 | 0.211 / 0.312 | - | - | - | - | - |
| ca Montse, offline | es | 0.844 | 0.829 | 0.211 / 0.312 | - | - | - | - | - |
| ca Montse, live | none | 0.838 | 0.823 | 0.200 / 0.329 | 0.18 / 2.15 / 3.41 | 6.04 / 13.21 | 0.109 / 0.142 | 0 | 0.04 |
| ca Montse, live | es | 0.829 | 0.816 | 0.228 / 0.350 | 0.19 / 1.12 / 1.99 | 6.19 / 12.65 | 0.108 / 0.148 | 0 | 0.04 |

Reading:

- **Spanish works, on clean speech, and the live windows cost nothing in accuracy:** with the `es` hint the live
  text has a WER of 0.5-0.7%, the same as one whole-file decode. Of Mónica's three errors, one is "diez" written
  as "10" ("a las 10 y media"): Parakeet writes numbers as digits, which a word-level comparison counts as wrong.
- **Give it the hint.** Without it, one live window lost a 12-word stretch (WER 3.7%); the whole-file decode
  did not. The delays match English: each time the shown text moves on, its end is a median 0.2 s and at most
  1.3 s behind the audio clock; final lines arrive a median 5-5.5 s, p95 6-6.6 s, after they end.
- **Catalan is as bad as the spike found, also on clean synthetic speech:** WER 0.83-0.84, overlap recall
  0.20-0.23 (spike, real Catalan: 0.05-0.17). The text is in the wrong language, a mix of Spanish, Italian and
  English words. An `es` hint does not rescue it. The rule stands: no live Parakeet text for Catalan.
- Catalan final-line p95 of 12-13 s: lines of wrong-language words with long pauses inside them; not a measure
  of anything useful.

### 8 hours of Parakeet, two sides, real time

Audio: an English conversation in four `say` voices, two per side (left = microphone, right = system), 124
utterances, 657.6 s, looped 44 times for 28,800 s. Built `LiveTranscriber` + `ParakeetLiveDecoder`, default
settings, one model for the whole run. 4 Dec 22:09 to 5 Dec 06:09 UTC. Columns: in-process numbers for the
10 minutes before each sample; footprint, RSS and `heap` counts from the outside sampler at the same minute.

| Minute | Decodes | Decode mean / p95 / max s | Skipped s (running) | Lag med raw / corrected s | Lag p95 raw s | Final-line delay med raw / corrected / p95 raw s | CPU cores | Footprint MB | RSS MB | MPSNDArray / IOSurface / AGX |
|---|---|---|---|---|---|---|---|---|---|---|
| 2 | 78 | 0.097 / 0.121 / 0.127 | 2.7 | 0.20 / 0.20 | 3.01 | 6.19 / 6.19 / 18.8 | 0.067 | 252 | 244 | 0 / 168 / 26 |
| 12 | 396 | 0.109 / 0.127 / 0.161 | 3.4 | 0.23 / 0.23 | 2.47 | 6.26 / 6.26 / 17.8 | 0.079 | 256 | 116 | 0 / 208 / 26 |
| 62 | 386 | 0.108 / 0.127 / 0.141 | 13.7 | 0.45 / 0.22 | 3.27 | 6.65 / 6.42 / 18.4 | 0.077 | 146 | 115 | 0 / 178 / 26 |
| 122 | 392 | 0.113 / 0.129 / 0.203 | 25.0 | 0.67 / 0.24 | 3.54 | 6.55 / 6.12 / 19.1 | 0.082 | 146 | 98 | 0 / 182 / 26 |
| 182 | 388 | 0.100 / 0.126 / 0.158 | 37.2 | 0.99 / 0.22 | 3.78 | 7.06 / 6.29 / 18.6 | 0.070 | 146 | 99 | 0 / 180 / 26 |
| 242 | 392 | 0.107 / 0.126 / 1.155 | 55.4 | 1.22 / 0.22 | 3.72 | 7.04 / 6.04 / 18.7 | 0.074 | 117 | 91 | 0 / 210 / 26 |
| 302 | 383 | 0.116 / 0.130 / 0.147 | 78.6 | 1.47 / 0.22 | 3.71 | 7.58 / 6.33 / 19.8 | 0.084 | 120 | 94 | 0 / 180 / 26 |
| 362 | 387 | 0.115 / 0.128 / 0.183 | 101.1 | 1.75 / 0.24 | 3.85 | 7.74 / 6.23 / 19.1 | 0.084 | 114 | 92 | 0 / 174 / 26 |
| 422 | 389 | 0.113 / 0.128 / 0.339 | 116.5 | 2.10 / 0.22 | 4.77 | 8.54 / 6.66 / 20.0 | 0.081 | 120 | 91 | 0 / 192 / 26 |
| 472-480 (end) | 312 | 0.101 / 0.125 / 0.175 | 130.4 | 2.32 / 0.25 | 5.06 | 8.51 / 6.44 / 19.8 | 0.071 | 119 | 94 | 0 / 188 / 26 |

Whole run: 18,703 decodes, 0 failures, decode mean 0.106 s (max 1.27 s, twice over 1 s in 8 hours), CPU 0.075
cores on average, 6,051 final lines. The Neural Engine daemon `aned` stayed under 1 MB RSS apart from three
short blips (2-13 MB).

**The lag and final-line delay columns need a correction, and it is a harness fault, not the transcriber's.**
The harness cut its 100 ms block short at the end of the file on every loop, so the audio clock fell behind
the wall clock by a deterministic amount per loop. Simulating that push loop exactly with the file's frame count
gives 2.07 s by the end of the 8 hours (and 1.90 s for the 2-hour turbo run); "corrected" subtracts
the simulated deficit at the middle of each interval. What is left is flat within a few tenths of a second, so
this run shows no delay drift that can be told apart from zero. The decode times, which need no correction,
are flat on their own: 0.090-0.116 s mean per interval from the first hour to the last. The harness now pushes
whole blocks across the wrap (`loopedBlock`, with a test); the runs were not repeated with it.

**Final-line p95 of 18-20 s, from minute 2 on (before any loop), is not drift but the stitcher's rule:** a
line becomes final only once the same side starts its next line, so a side's last line waits through the
other side's turn. In this synthetic conversation each side speaks two sentences in four; the spike's real
R1 stereo file gave p95 7.85 s. Whoever wires Live Assist should expect the tentative text, not the final
text, to carry the 'live' feel in two-sided calls.

Pass/fail (rules written before the data):

- **Footprint: PASS.** It fell from 256 MB at minute 12 to 119 MB at the end (-137 MB), against a limit of
  +300 MB. It dropped by about 110 MB between minutes 12 and 22 and by about 30 MB around minute 200. After
  that it stayed between 111 and 123 MB.
- **Leak markers: PASS.**
  - `MPSNDArray` was 0 at every sample.
  - `AGX` was 26 at every sample.
  - `IOSurface` moved between 148 and 214 with no trend. The first-hour maximum was 208 and the last-hour
    maximum 192.
- **Resident memory plateaus.** The 30-minute spike saw RSS rise by 100 MB. Here RSS fell from 244 MB to 116 MB
  in the first 12 minutes, then settled between 88 and 121 MB until the end.

One thing the 8 hours did show: **skipped audio.** Over the run, 130 s of side-audio was planned past without
being decoded. That is 0.23% of the 57,600 side-seconds, or about 16 s an hour, at a steady rate. 2.7 s of it
came in the first 2 minutes, so it does not build up with time. Decoding never fell behind (decodes took about
0.1 s against a 3 s hop), so the planner's "fell behind" explanation does not fit.

Shorter runs skipped nothing: the one-sided Spanish, Catalan and turbo runs, and two-sided runs of 90-180 s
(a 90 s trial of this file, and the spike's 180 s real stereo R1).

**Cause (found 5 Dec by replaying the same audio and model faster than real time, `LiveSkipReplayLiveTests`,
about 75 s for 1,400 s of audio; not the loop seam, not decoding behind): a sentence-final word stretched over the
pause after it.** Parakeet emits the "." (or ",") of a sentence late, at the end of the audio it was given or
when the next word arrives, and `buildWordTimings` glues it onto the word before it. The last word of a sentence
then ended at the window end, window after window, for as long as its side stayed silent. Example from the
replay (microphone, file time 595-612 s, synthetic text): `year.` starts 595.32; its end is 599.64 in the window
ending at 600, 602.84 at 603, 605.76 at 606. It is always past the commit cut, so it stays tentative and the
stitcher holds `committedUntil` at its start (595.4). When the other side talks for 12 s, `committedUntil` falls
14 s behind, the next window starts at the newest 14 s (598) and the planner reports 2.6 s skipped. Only
punctuated words stretch: unpunctuated words were at most 0.96 s long in the replay, punctuated ones up to
11.8 s (271 of 1,698 over 1.5 s). The replay skipped at file times 273, 390 and 612 s of the first loop (0.12,
0.32, 2.6 s), none at the loop end (657.6 s); 2.7 s of the soak's skipped audio already came in its first 2
minutes.

**Text was lost, not only counted.** The stretched word is shown tentative, and when the planner skips past it
nothing ever commits it, so the next update removes it: the sentence's last word and its full stop vanish from
the final lines. The new unit test (`testASentenceEndBeforeALongPauseIsNeverSkippedOrLost`, a fake decoder with
this behaviour, the engine's planner and stitcher settings) failed before the fix with 6.4 s skipped and
`[hello, again, last.]` committed instead of all seven words. Lines also ended at the stretched time, which fed
the final-line delay.

**Fix:** `LiveTranscriptStitcher.Settings.maxWordSeconds` (default 3): a word's end is capped at its start plus
that, before commit and display. A stretched word is then decided once the cut passes its capped end, so
`committedUntil` is never more than the commit margin plus 3 s (6 s) behind, and the 14 s skip cannot happen
while decoding keeps up. Words are still committed exactly once, memory is unchanged, and a word cut by the margin
is still decided by the next window (the existing stitcher tests pass unchanged).

**Re-measured:** the same 1,400 s replay (two sides, engine settings, 932 windows) skipped 3.16 s and committed
3,477 words before the fix; after it, 0 s and 3,488 words, and the largest gap between a window's end and
`committedUntil` fell from 13.6 s to 5.9 s. **Not re-measured:** the 8-hour real-time run (the table above is the
unfixed code; its skipped column is this fault), the lag and final-line columns after the fix, and Whisper (its
words are short, so it is expected not to stretch, but that was not checked). The replay is a copy of the engine's
loop on a simulated clock, with decodes done in turn and no timing pressure, not the engine itself.

### 2 hours of Whisper turbo pinned to `ca`, one side, real time

Audio: the 190 s synthetic Catalan file (Montse), looped 38 times. Built `LiveTranscriber` with a test-only
Whisper window decoder: large-v3 turbo, language `ca`, text decoder on the CPU, no temperature fallback, at most
96 tokens per window, hop held at 3 s (`maxHop` 3), windows of up to 14 s with 6 s left context, commit margin
3 s. These are the settings of the spike's last turbo row. 5 Dec 06:11 to 08:11 UTC, two minutes after the
Parakeet run ended in its own process.

| Minute | Decodes | Decode mean / p95 / max s | Skipped s | Lag med raw / corrected s | Final-line delay med raw / corrected / p95 raw s | CPU cores | Footprint MB | RSS MB | MPSNDArray / IOSurface / AGX |
|---|---|---|---|---|---|---|---|---|---|
| 2 | 38 | 2.009 / 2.349 / 2.404 | 0 | 1.98 / 1.98 | 8.43 / 8.43 / 9.6 | 0.76 | 91 | 508 | 61 / 64 / 152 |
| 12 | 194 | 2.068 / 2.493 / 2.932 | 0 | 2.12 / 1.95 | 8.48 / 8.31 / 10.0 | 0.80 | 96 | 494 | 61 / 64 / 152 |
| 62 | 194 | 2.118 / 2.462 / 3.812 | 0 | 2.94 / 2.09 | 9.07 / 8.22 / 10.5 | 0.83 | 93 | 482 | 61 / 64 / 152 |
| 92 | 194 | 2.057 / 2.432 / 3.444 | 0 | 3.38 / 2.07 | 9.60 / 8.29 / 11.2 | 0.81 | 82 | 473 | 61 / 72 / 152 |
| 112-120 (end) | 157 | 2.090 / 2.494 / 3.272 | 0 | 3.89 / 2.09 | 9.99 / 8.19 / 11.8 | 0.82 | 146 | 478 | 61 / 66 / 152 |

Whole run: 2,333 decodes, 0 failures, 0 skipped, decode mean 2.08 s (max 3.81 s), CPU 0.82 cores for one side.
The footprint took two levels, about 82-96 MB and about 145 MB, with no growth.

- **Leak markers: PASS.**
  - `IOSurface` stayed between 64 and 72 for two hours.
  - `MPSNDArray` (61) and `AGX` (152) did not move at all.
- **The spike's rise (66 to 253 in 30 minutes) did not recur.** That run differed in three ways: English real
  speech, the spike's own window loop (hop 3, window 12, context 4), and a process that had already run other
  engines. This run does not say which of those mattered. It does say that the configuration a Catalan live
  decoder would use holds its GPU-side objects flat over two hours.
- **Memory is no longer the obstacle for live Catalan through turbo.** Cost and delay are:
  - 0.8 CPU cores for ONE side, so two sides would need about 1.6;
  - corrected shown lag of about 2 s, but final lines arrive a median of about 8.2-8.4 s (corrected) and a p95 of 9.6-11.8 s (raw) after they end.
    That is over the 5-8 s goal for final text, though shown text meets it.
- **Seen in a 60 s trial before the long run:** turbo sometimes gives word timestamps up to 26 s past the audio
  that exists. Whisper pads every window to 30 s, and the stitcher trusts word times. In that trial, shown text
  claimed to end in the future. A `WhisperLiveDecoder` would have to clamp word times to its window.

### Still unmeasured after these runs

- **Real speech.** All three results here are on synthetic `say` voices:
  - Spanish WER on a real meeting will be higher than 0.5-0.7%;
  - over 8 hours, real crosstalk and noise may change the skip rate.
- **Real-recorder path, as listed above:** TCC, the aggregate device, resampling on the recorder's queue, and
  contention with a pipeline job on the same Neural Engine.
- **The cause of the skipped audio** in the two-sided Parakeet run, and whether those seconds contained speech.
- **Two-sided turbo `ca`** (about 1.6 cores) and turbo over a full 8 hours.
- **A release build:** the harness runs a debug test bundle. Decodes are bounded by the Neural Engine or Core ML,
  but the CPU figures include debug overhead in the Swift code around them.

### A line is final as soon as nothing can join it (5 Dec 2026)

The 8-hour run showed final lines arriving a p95 of 18-20 s after they ended: a line was final only when the same
side's next committed word started another line, so the other side's last line stayed tentative through one's own
whole answer. Cue cards match final lines of the other side only, so a card for "what does it cost?" came after the
answer. `LiveTranscriptStitcher.openLineIsSettled` now closes the open line when its last committed word ends a
sentence, when it is full, or when this side's committed time is past the line by more than the line gap plus
half a longest word (2.5 s). A tentative word after a gap does not close a line: the next window may still hear a
word in between (independent review, 5 Dec; the numbers below are the same with that stricter rule). The same
review found that a word straddling the cut was dropped when the next decode placed it slightly earlier; it is now
recognised by its text and start.

Measured with the fast replay (`LiveSkipReplayLiveTests`, the soak's English two-sided file, 1,400 s, 932 windows,
simulated clock, so decode time is not in these numbers):

| | Before | After |
|---|---|---|
| Final-line delay, median | 6.2 s | 4.5 s |
| Final-line delay, p95 | 18.6 s | 6.0 s |
| Final-line delay, max | 27.9 s | 8.2 s |
| Committed words | 3,488 | 3,488 |
| Skipped seconds | 0 | 0 |

Not re-measured: the real-time engine, real speech, and how many more (shorter) lines the panel now shows.
