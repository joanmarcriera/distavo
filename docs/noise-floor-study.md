# Background noise: would a calibration at setup help? (5 Dec 2026)

Question: record 12 hours, learn the room's background noise, and make that a setup step for new users.
Answer: no. Measured on the 70 recordings already on the owner's Mac (54 hours, 17 Nov to 4 Dec 2026),
one RMS value per second and channel, numbers only. Scripts: `tools/noise-study/` (`levels.py` first, the
others read its output).

## What the recordings say

1. **The noise floor is not a property of the Mac or the room.** The quietest 5% of seconds of a recording
   lies between 0.0002 and 0.0128 RMS: a factor of 61 (36 dB) on one Mac in under three weeks. 34 recordings sit under
   0.001, 15 over the fixed gate of 0.003 (`StereoBalancer.noiseGate`). It follows the microphone in use and
   its processing, not the day. A number measured once at setup is wrong for most later recordings.
2. **A short measurement does not predict even its own recording.** The quietest 10 s of the first minute is
   within 6 dB of the recording's floor in 59% of recordings; in one in ten it is 19 dB or more too high.
3. **Forgotten endings are not hidden by noise.** Six recordings end with more than 5 minutes without clear
   sound (nothing over 0.015 RMS), 1.2 hours of 54. In those endings 88 to 98% of the seconds are under the
   fixed gate. What stops `SilenceMonitor` from seeing them is a single second over the gate (a key, a chair):
   the longest unbroken run under the gate is 39 to 385 s in endings of 6 to 21 minutes.
4. **By level alone, a forgotten ending looks like a pause inside a meeting.** Six rules replayed over all
   70 recordings, stop after 5 minutes of quiet ("wrong" = 30 s or more of clear sound came after the stop):

   | Rule | Stops | Right | Long endings caught (of 6) | Wrong | Clear sound lost |
   |---|---|---|---|---|---|
   | Today: fixed gate, no interruptions allowed | 2 | 0 | 0 | 2 | 2 min |
   | Gate, noises of 2 s allowed | 13 | 5 | 2 | 8 | 68 min |
   | Threshold follows the recording (as the day cutter) | 4 | 2 | 1 | 2 | 5 min |
   | Follows the recording, noises of 2 s allowed | 16 | 7 | 2 | 9 | 73 min |

   At 10 minutes the best rule catches 2 of the 6 endings and still loses 5 minutes of a real recording; at
   2 minutes today's rule already makes 5 wrong stops (56 minutes lost, the worst one 40 minutes).

## Decisions

- No calibration step, no 12-hour measurement, no stored noise profile.
- `SilenceMonitor` keeps its rule. A rule that catches more forgotten endings stops more real meetings; the
  prize is 2% of recorded time, and a silent ending costs disk only (`TrailingSilence` and compaction).
  The suggestion (a notice, nothing stops) is the right default; auto-stop under 10 minutes is risky on
  these recordings whatever the threshold.
- `DaySessionCutter` keeps the threshold that follows the day and the 2 s allowance: a wrong cut there loses
  nothing, it only splits a session in two. That difference is why the two may not share one rule.

## Limits of this measurement

One owner, one Mac, mostly calls. "Clear sound" is a level (0.015 RMS), nobody listened. The recordings of
3 and 4 Dec include day-mode takes, which were already cut on silence.
