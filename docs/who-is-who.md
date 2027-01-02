# Who is who in a note

"Good morning, Daniel" is said to Daniel. The note model often took the speaker for Daniel, and then gave each person the
other one's tasks. `Greetings` reads the greetings in the transcript and puts the answer in the prompt:

- two speakers: the one greeted is the other one, but only when the greeting opens the meeting. Later, "Oh, hi Ana!" may be
  for somebody who walked in;
- the note owner, if in the call, is then the one left. Left out when the app already knows the owner's voice, or when the
  greeted name may be the owner's ("Mark" for "Marc", "Bob" for "Robert");
- more speakers: only who a speaker is not. A long meeting cut into parts is read whole;
- nothing at all when labels are names or unknown voices, when a speaker greets two names, when two greet the same one, or when the
  name is followed by another name ("Guten Tag, Müller, Firma Weber").

When two speakers open the meeting by greeting each other, both names are settled, and the finished note gets them in place of
`SPEAKER_00` and `SPEAKER_01` (`Greetings.naming`, the last step). The Speakers section keeps the label beside the name. A note
that pairs them the other way round stays as it is.

It belongs to `summarise.name_check`, which is on for new installs. Greetings are known in English, Catalan, Spanish,
French, German, Dutch, Italian and Portuguese.

## Measured on 2 January 2027

`gemma4:12b` in Ollama with the app's own options (context 16,384), facts-first prompt, invented two-person meetings.

| Meetings | | Tasks | Wrong person | No named owner |
|---|---|---|---|---|
| The one that failed, 6 notes | before | 20 | 19 | 0 |
| | greetings | 20 | 0 | 0 |
| Nine others in eight languages, 18 notes | before | 29 | 8 | 14 |
| | greetings and owner | 31 | 1 | 4 |

The rule about the owner was added after the Catalan meeting among the nine, where nobody greets the owner. The one
mistake left is a job for a dealer who is not in the meeting. Not measured: real recordings, other models.

After a review made the rules stricter the same day, twelve meetings were run again with the date rule on as well (24 notes):
no task went to the wrong person. Tasks of people outside the meeting say "unassigned".

Three invented meetings with three people (two in English, one in Spanish), two notes each, the same day: no task went to the wrong
person. In the Spanish one every task said "unassigned", because with three people the greetings only say who a speaker is not.
