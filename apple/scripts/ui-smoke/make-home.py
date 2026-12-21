#!/usr/bin/env python3
"""make-home.py: build an invented Distavo test home for the UI smoke check (run.sh).

usage: make-home.py <empty-folder> [--config '<json>'] [--no-notes] [--day YYYY-MM-DD]

Writes, under <empty-folder> (which must already exist and be empty; it is the DISTAVO_TEST_HOME):
  Library/Application Support/Distavo/watcher-config.json     the given JSON (default {}); "@HOME@" and "@VAULT@" in it
                                                              are replaced by the folder and <folder>/vault (created)
  Library/Application Support/Distavo/work/<base>.*           segments, clean transcript, speaker names of three notes
  Documents/Distavo/notes/<base>.md                            three invented notes dated --day (default today)
  Documents/Distavo/recordings/                                empty
Everything is invented: made-up names, made-up lines. The note for 00:50 has open "- [ ]" tasks and two speakers, one
named ("Anna Example") and one not (SPEAKER_01, who speaks first); 00:10 is a solo note; 00:30 has two named speakers.
"""
import datetime
import json
import os
import sys


def main():
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        return 2
    home = os.path.abspath(args[0])
    config = "{}"
    notes = True
    day = datetime.date.today().isoformat()
    i = 1
    while i < len(args):
        if args[i] == "--config":
            config = args[i + 1]; i += 2
        elif args[i] == "--no-notes":
            notes = False; i += 1
        elif args[i] == "--day":
            day = args[i + 1]; i += 2
        else:
            print("unknown argument", args[i]); return 2
    if not os.path.isdir(home) or os.listdir(home):
        print("not an existing empty folder:", home); return 2

    support = os.path.join(home, "Library", "Application Support", "Distavo")
    work = os.path.join(support, "work")
    notes_dir = os.path.join(home, "Documents", "Distavo", "notes")
    for d in (support, work, notes_dir, os.path.join(home, "Documents", "Distavo", "recordings"), os.path.join(home, "vault")):
        os.makedirs(d, exist_ok=True)

    config = config.replace("@HOME@", home).replace("@VAULT@", os.path.join(home, "vault"))
    json.loads(config)  # refuse invalid JSON up front
    with open(os.path.join(support, "watcher-config.json"), "w", encoding="utf-8") as f:
        f.write(config)
    if not notes:
        return 0

    # (time, title, speakers as written in the segments, names mapping, tasks, lines)
    sessions = [
        ("00.50.00", "Planning call with Anna Example", ["Anna Example", "SPEAKER_01"], {"SPEAKER_00": "Anna Example"},
         ["Send the Example Ltd invoice to Anna", "Book the Tuesday review room"],
         [(0, "SPEAKER_01", "Good morning, shall we start with the invoice for Example Ltd?"),
          (1, "Anna Example", "Yes please. I will send it today and book the review room for Tuesday."),
          (2, "SPEAKER_01", "Great. The review needs the draft numbers by Monday."),
          (3, "Anna Example", "Understood. I will have them ready by Friday afternoon.")]),
        ("00.30.00", "Weekly sync with Pere Sample", ["Pere Sample", "Marta Test"], {"SPEAKER_00": "Pere Sample", "SPEAKER_01": "Marta Test"},
         [],
         [(0, "Pere Sample", "The sample report is finished and uploaded."),
          (1, "Marta Test", "Good. Then we can close the sample project this week.")]),
        ("00.10.00", "Solo planning for the afternoon", ["SPEAKER_00"], {},
         ["Write the draft numbers for the review"],
         [(0, "SPEAKER_00", "Today I want to write the draft numbers and tidy the folder."),
          (1, "SPEAKER_00", "After that I will read the sample report once more.")]),
    ]
    for t, title, speakers, names, tasks, lines in sessions:
        base = f"Meeting {day} {t}"
        body = f"# {title}\n\n## Summary\n\nAn invented meeting used only by the UI smoke check.\n\n## Tasks\n\n"
        body += "".join(f"- [ ] {task}\n" for task in tasks) if tasks else "None.\n"
        with open(os.path.join(notes_dir, base + ".md"), "w", encoding="utf-8") as f:
            f.write(body)
        segments = []
        for n, who, text in lines:
            segments.append({"start": n * 6.0, "end": n * 6.0 + 5.0, "text": text, "speaker": who})
        with open(os.path.join(work, base + ".segments.json"), "w", encoding="utf-8") as f:
            json.dump({"version": 1, "segments": segments}, f, indent=1)
        with open(os.path.join(work, base + ".transcript.clean.txt"), "w", encoding="utf-8") as f:
            f.write("\n\n".join(f"{who}:\n{text}" for _, who, text in lines) + "\n")
        if names:
            with open(os.path.join(work, base + ".speaker-names.json"), "w", encoding="utf-8") as f:
                json.dump({"version": 1, "names": names}, f)
    return 0


if __name__ == "__main__":
    sys.exit(main())
