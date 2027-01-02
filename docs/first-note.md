# The first note, without Ollama

A person who installs Distavo and has no Ollama gets a transcript and no note. They must meet one way out without
looking for it:

1. **Apple silicon and 16 GB of memory or more** (Direct and App Store): the Processing Queue offers to download the
   note model, Gemma 4 e4b, about 5 GB once. Apple Intelligence is the second button where it is ready.
2. **Apple Intelligence is ready, and the model above can't run:** the queue offers Apple's (`OnDeviceNotesOffer`).
3. **Anything else, or "Use Ollama Instead", with Ollama expected on this Mac:** the queue shows what to install, with the command for the model
   this Mac can run (`OllamaSetup`). If Apple Intelligence is off or still downloading, one line says so.

The queue opens by itself once, the first time a transcript waits and no note exists yet, and never while recording.
After that the menu line, the notification and the empty Notes window lead to it.

The steps follow the Ollama that would be used (server, this Mac, or the local fallback). One on another computer gets a
line with its address instead of a command. The steps go away while Distavo writes a waiting note. Only Distavo's own
notes count as "a note": a notes folder may hold other Markdown, such as an Obsidian vault.

A new install asks Ollama for `gemma4:e2b` under 16 GB of memory, with a warning (no Mac that small was tried),
`gemma4:e4b` under 24 GB of memory, `gemma4:12b` from 24 GB and `gemma4:26b` from 32 GB,
the same as the table on distavo.com/setup/. Before 1.29.0 it asked for `gemma4:26b` (17 GB) on every Mac. A
configuration that exists already keeps its model.

## The downloaded model in the App Store edition

It was held back until Metal inside the App Sandbox was checked. On 1 January 2027 a small app, signed ad hoc with
`Distavo-AppStore.entitlements` and the hardened runtime, on an M5 Pro with macOS 27.2:

- loaded MLX's `default.metallib` (232 kernels) and made 60 of 60 compute pipelines tried;
- compiled a kernel from source while running, as MLX does, and got the right result from it;
- allocated a 6 GB Metal buffer.

On 2 January 2027 an unsigned copy of the app downloaded the real model (4.8 GB, interrupted once and continued) on an M5 Pro
with 48 GB, and wrote notes of one invented two-person meeting in English, Spanish, French and Catalan:

- 33 to 70 seconds a note, with other programs using much of the memory;
- two of eight notes held the model's thinking and the whole note a second time. Since that was fixed: none of nine;
- in those nine, every task had the right owner or its label, except one "unassigned", and the right due date. Five used labels only;
  the app now fills in greeted names itself (`docs/who-is-who.md`);
- Catalan is weak: in most notes of the Catalan meeting "the shop that throws away most" became the busiest one, and some Catalan words are wrong.
  The offer says so.

**Still to do before this ships:** download the real model in a signed App Store build, write one note with it, and time
it on a Mac with 16 GB of memory. The model comes from `mlx-community` at a pinned revision: if that copy is deleted,
new downloads stop working, so a copy under our own account is safer.
