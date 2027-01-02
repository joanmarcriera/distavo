# Third-party notices

Distavo bundles the following open-source software in its built-in (on-device)
transcription engine. Distavo itself is MIT-licensed; nothing here is GPL.

## argmax-oss-swift (WhisperKit + SpeakerKit)

- Source: https://github.com/argmaxinc/argmax-oss-swift
- License: MIT — Copyright © Argmax, Inc.
- Used for: on-device speech-to-text (WhisperKit, running OpenAI Whisper
  CoreML models) and speaker diarization (SpeakerKit, running the pyannote
  community CoreML models).
- The package vendors portions of Hugging Face `swift-transformers`
  (Apache-2.0); see the `NOTICES` file inside the package for details.

## AudioCap (meeting recorder reference implementation)

- Source: https://github.com/insidegui/AudioCap
- License: BSD-2-Clause — Copyright © 2024 Guilherme Rambo
- Used for: the Core Audio process-tap + aggregate-device sequence in
  Distavo's built-in meeting recorder (`apple/Sources/Distavo/Capture/`) is
  adapted from AudioCap. Its private-TCC permission probe is deliberately not
  included.

## FluidAudio (Parakeet runtime)

- Source: https://github.com/FluidInference/FluidAudio
- License: Apache-2.0 — Copyright © Fluid Inference
- Used for: running NVIDIA Parakeet TDT 0.6B v3 on the Neural Engine (the "Fast"
  built-in engine). Linked without its text-normalisation binary.

## mlx-swift, mlx-swift-lm, swift-transformers (local summary runtime)

- Sources: https://github.com/ml-explore/mlx-swift,
  https://github.com/ml-explore/mlx-swift-lm,
  https://github.com/huggingface/swift-transformers
- License: MIT (mlx-swift, mlx-swift-lm — Copyright © Apple Inc.) and Apache-2.0
  (swift-transformers — Copyright © Hugging Face)
- Used for: running Gemma on the GPU for the optional local summaries.

## Gemma 4 e4b (model, downloaded at runtime, opt-in)

- Source: https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit (MLX 4-bit
  conversion of Google's Gemma 4; pinned revision in the app)
- License: Apache-2.0 — Copyright © Google LLC (stated at https://huggingface.co/google/gemma-4-E4B-it; the page of
  the converted copy carries the label "gemma")
- Used for: optional on-device meeting summaries, including Catalan and Spanish
  notes. Not bundled; downloaded only when the user selects it.

## NVIDIA Parakeet TDT 0.6B v3 (model, downloaded at runtime)

- Source: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 (Core ML conversion:
  https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml)
- License: CC-BY-4.0 — © NVIDIA Corporation. Attribution: "Parakeet TDT 0.6B v3 by NVIDIA".

## Barcelona Supercomputing Center — Catalan Whisper models (downloaded at runtime)

- Source: https://huggingface.co/BSC-LT/whisper-large-v3-LoS and
  https://huggingface.co/BSC-LT/whisper-large-v3-ca-punctuated-3370h, converted to
  Core ML by Distavo (https://huggingface.co/Joanmarcriera/distavo-whisperkit-coreml).
- License: Apache-2.0 — © Language Technologies Unit, Barcelona Supercomputing Center,
  within Projecte AINA (Generalitat de Catalunya).

## Language packs — community Whisper fine-tunes (downloaded at runtime, opt-in)

Each pack is a Whisper checkpoint published by its authors on Hugging Face and
converted to Core ML by Distavo (https://huggingface.co/Joanmarcriera/distavo-whisperkit-coreml).
Nothing is downloaded until the pack is switched on in Settings.

- **Hebrew** — https://huggingface.co/ivrit-ai/whisper-large-v3-turbo — License: Apache-2.0 — © ivrit.ai.
- **Thai** — https://huggingface.co/biodatlab/whisper-th-large-v3-combined — License: Apache-2.0 —
  © Biomedical and Data Lab, Mahidol University (Thonburian Whisper).
- **Tamil** — https://huggingface.co/vasista22/whisper-tamil-large-v2 — License: Apache-2.0 —
  © Speech Lab, IIT Madras (Vasista Sai Lodagala).
- **Norwegian (Bokmål and Nynorsk)** — https://huggingface.co/NbAiLab/nb-whisper-large-verbatim — License: Apache-2.0 —
  © Nasjonalbiblioteket (National Library of Norway), NB AI Lab.
- **Welsh** — https://huggingface.co/techiaith/whisper-large-ft-cy-en — License: Apache-2.0 —
  © Uned Technolegau Iaith (Language Technologies Unit), Bangor University.

## Models downloaded at runtime (with your consent, on first use)

The app itself ships no models. When a built-in engine is selected, it
downloads models from Hugging Face into
`~/Library/Application Support/Distavo/models` (shown, with a "Remove
downloaded models" button, in Settings):

- **Whisper CoreML models** — https://huggingface.co/argmaxinc/whisperkit-coreml
  (converted from OpenAI Whisper, MIT), including `openai/whisper-tiny` (used only
  to detect the meeting's spoken language when "Automatic" is selected).
- **SpeakerKit pyannote CoreML models** — https://huggingface.co/argmaxinc/speakerkit-coreml
  (derived from the pyannote community diarization pipeline, MIT).
- **Voice model for "Recognise remembered voices"** (optional, downloaded only when that setting is
  used) — https://huggingface.co/FluidInference/speaker-diarization-coreml, the `pyannote_segmentation`
  and `wespeaker_v2` Core ML files: conversions of `pyannote/segmentation-3.0` (MIT, © CNRS) and
  `pyannote/wespeaker-voxceleb-resnet34-LM` (CC-BY-4.0; WeSpeaker ResNet34 trained on VoxCeleb).
- **NVIDIA Parakeet TDT 0.6B v3** and the **Barcelona Supercomputing Center Catalan
  Whisper models** — see above.

The Whisper tokenizer is fetched from `openai/whisper-large-v3` regardless of which
Whisper variant is running.

Audio is processed entirely on this Mac by these components. Distavo has no
cloud transcription or summarisation path.
