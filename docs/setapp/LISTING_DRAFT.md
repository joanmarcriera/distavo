# Distavo on Setapp: the listing

Written on 31 Dec 2026 for 1.28.0. Each block goes into the field of the same name in Setapp > Apps > Distavo > version page.
Do not write "no telemetry" here: Setapp's framework reports usage to Setapp.

## Key benefits (80 characters, internal)

Private meeting notes: record, transcribe and summarise on your own Mac.

## Description (3,000 characters, plain text)

Distavo turns your meetings into clean, structured notes, on your own Mac.

Record a meeting with one click, or drop any audio or video file into a watched folder. Distavo transcribes the conversation, tells the speakers apart, and writes a Markdown note with a summary, the decisions and the action points. File it wherever you keep your notes.

Your recordings, transcripts and notes stay on the machines you choose. Transcription runs on your Mac. Summaries come from an Ollama server that you run yourself, on the same Mac or on your network. There is no Distavo account and no Distavo cloud.

What you get:
- A built-in recorder that captures the other participants and your microphone. It works with any meeting app, with nothing to install in your browser.
- Speaker labels, so you know who said what.
- A Fast engine for English, French, German, Italian, Portuguese and 20 other European languages.
- Two models from the Barcelona Supercomputing Center for Catalan, Spanish, Galician and Basque.
- Automatic mode, which listens for the language and picks the engine.
- Folder watching: every new recording becomes a note by itself.
- Search in your notes and transcripts, and action items you can tick off.

Good for consultants, researchers, lawyers, journalists and anybody whose meetings should not end up on somebody else's server.

Requires macOS 14 or later and an Apple Silicon Mac for on-device transcription. The recorder needs macOS 14.4 or later. The Catalan and Spanish models need 16 GB of memory. Summaries need an Ollama server, which is free to install.

## Release notes (5,000 characters, Markdown)

**New**
- First release on Setapp.
- Record a meeting with one click, or drop a recording into a watched folder, and get a Markdown note with a summary, decisions and action points.
- Transcription on your Mac, with speaker labels, in 25 European languages with the Fast engine, and with dedicated models for Catalan, Spanish, Galician and Basque.
- Due dates such as "Friday afternoon" or "by the end of the month" become the right day.

## Comments for review team (2,000 characters)

Distavo is a menu-bar app: look for its icon at the top right after launch. It is sold as a single app (one-time purchase), agreed with Anya Shevchenko.

1. Transcription works out of the box on Apple Silicon (macOS 14+). On first use the app downloads a model from Hugging Face (about 460 MB to 632 MB); progress is in Settings, Transcription.

2. Summaries come from an Ollama server the user runs. To test it:
- brew install ollama, then: ollama serve
- ollama pull llama3.2
- in Distavo, Settings, set the Ollama URL to http://127.0.0.1:11434 and the model to llama3.2, then Save.
Then choose Record meeting, or put a short audio file in the watched folder. The note appears in the notes folder.

Without Ollama the recording is still transcribed and waits for a server. That is intended.

The recorder needs the microphone and system-audio permissions that macOS asks for on first use (macOS 14.4+). Local network access is used only to reach the user's own servers. Calendar and Reminders are optional and off until the user allows them.

This edition has no updater, no in-app purchase, no licence key and no donation link.

## Links

- Promo URL: https://distavo.com/
- Support: https://distavo.com/support/
- Privacy policy: https://distavo.com/privacy/
- Terms of use: https://github.com/joanmarcriera/distavo/blob/main/LICENSE
