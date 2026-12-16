# Transcript sidecar: `<base>.segments.json`

Written by `Pipeline.processOne` right after transcription (Vikunja #2943), in the work dir
(`~/Library/Application Support/Distavo/work`) beside `<base>.transcript.clean.txt`. It is the
timed, speaker-labelled twin of the clean transcript. Exports (SRT, WebVTT, JSON, HTML, DOCX, PDF)
read it; planned features (speaker rename #2944, transcript viewer #2951, bookmarks #2950,
search #2942) are meant to read it too.

- **Key:** `<base>` is the processing base: the note's file stem, so a variant run
  (`Process a recording with…`) has its own file, `<base>@<suffix>.segments.json`, matching
  `<base>@<suffix>.md`. Subfolder-aware bases come from `DistavoState.baseFor`.
- **Best effort:** a failure to write it is logged and ignored; it never fails a recording.
  It is not written when the engine returned no timed segments (a text-only server response).
  Recordings processed before 1.17 have no sidecar.
- **Local only,** no config key. Re-processing a recording overwrites it.

## Format (version 1)

```json
{
  "version": 1,
  "segments": [
    {
      "start": 0.0,
      "end": 2.5,
      "text": "Hello there.",
      "speaker": "SPEAKER_00",
      "words": [
        { "word": "Hello",  "start": 0.0, "end": 0.9 },
        { "word": "there.", "start": 1.0, "end": 2.5 }
      ]
    }
  ]
}
```

| Field | Type | Notes |
|---|---|---|
| `version` | int | `1`. Readers ignore unknown keys, so additive fields do not bump it. |
| `segments[].start` / `end` | seconds (double) | Rounded to milliseconds. |
| `segments[].text` | string | Whitespace-normalised, never empty. |
| `segments[].speaker` | string, optional | `SPEAKER_00`-style. Absent when diarisation was off or unsure (`SPEAKER_UNKNOWN` is stored as absent). |
| `segments[].words` | array, optional | Per-word timings from the engine (WhisperKit word timestamps, Parakeet, WhisperX `words`). |
| `words[].word` / `start` / `end` | string / seconds | Word text is trimmed. |
| `words[].speaker` | string, optional | Only when the engine gave a per-word speaker (WhisperX). |

Swift API (DistavoCore): `TranscriptSegments` (`Codable`), `TranscriptSegments.load(workDir:base:)`,
`save(workDir:base:)`, `init?(whisperXResult:)`. Export: `TranscriptExportFormat.render(_:title:)`.

## Replacements (custom vocabulary)

When `transcribe.replacements` is non-empty, the same rules that correct the clean transcript are applied
before the sidecar is saved, so exports match the note. `segments[].text` is corrected, and a `words[].word`
is corrected when a rule matches inside that single word. A multi-word phrase rule corrects the segment
text only: word tokens are left as heard (words are never re-timed or merged), and cue splitting that
works from word tokens can therefore still show the original spelling. Speakers and times are never
touched. With no replacements the file is byte-identical to before.

## Silence phrases (#4025)

A whole segment that is a stock Whisper silence phrase ("Thank you for watching", "you you you", an
Amara.org credit; `TranscriptCleaner.isSilenceHallucination`) is not written to the sidecar, the same rule
the clean transcript applies, so the viewer and the exports do not show it. Other segments keep their text,
times, words and speakers. Sidecars written before this change still contain such segments.

## Edits (transcript viewer, #2951)

Saving an edit in the viewer rewrites `<base>.segments.json` and `<base>.transcript.clean.txt` together
(all-or-nothing) and keeps one pristine copy of each from before the first edit:
`<base>.segments.orig.json` and `<base>.transcript.clean.orig.txt` (never overwritten; neither name
ends in `.transcript.clean.txt`, so the search index ignores them). Editing a segment's text drops that
segment's `words` and keeps its `start`/`end`; timings are never edited. Reprocessing the recording
deletes the originals along with the old sidecar. The note is only rewritten by Re-summarise.
