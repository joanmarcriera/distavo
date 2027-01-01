# The first note, without Ollama

A person who installs Distavo and has no Ollama gets a transcript and no note. They must meet one way out without
looking for it:

1. **Apple Intelligence is ready:** the Processing Queue offers it (`OnDeviceNotesOffer`).
2. **Anything else, with Ollama expected on this Mac:** the queue shows what to install, with the command for the model
   this Mac can run (`OllamaSetup`). If Apple Intelligence is off or still downloading, one line says so.

The queue opens by itself once, the first time a transcript waits and no note exists yet, and never while recording.
After that the menu line, the notification and the empty Notes window lead to it.

A new install asks Ollama for `gemma4:e4b` under 24 GB of memory, `gemma4:12b` from 24 GB and `gemma4:26b` from 32 GB,
the same as the table on distavo.com/setup/. Before 1.29.0 it asked for `gemma4:26b` (17 GB) on every Mac. A
configuration that exists already keeps its model.

## What the first note opens with

A facts-first answer writes its facts ledger before the summary, because that order makes better notes. New installs now
get the ledger as the last section (`notes.facts_at_end`, `FactsAtEnd`), so the note opens with its summary. An existing
configuration keeps its order; the switch is in Settings > Notes.
