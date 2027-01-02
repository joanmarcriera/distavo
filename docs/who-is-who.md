# Who is who in a note

"Good morning, Daniel" is said to Daniel. The note model often took the speaker for Daniel, and then gave each person the
other one's tasks. `Greetings` reads the greetings in the transcript and puts the answer in the prompt:

- two speakers: the one greeted is the other one, and a note owner with a real name can only be the one left;
- more speakers: only who a speaker is not;
- a speaker who greets two names, or two speakers who greet the same name: nothing.

It belongs to `summarise.name_check`, which is on for new installs. Greetings are known in English, Catalan, Spanish,
French, German, Dutch, Italian and Portuguese. A greeted name with the owner's first letter may be a misheard owner
("Mark" for "Marc"), so then nothing is said about the owner.

## Measured on 2 January 2027

`gemma4:12b` in Ollama with the app's own options (context 16,384), facts-first prompt, invented two-person meetings.

| Meetings | | Tasks | Wrong person | No named owner |
|---|---|---|---|---|
| The one that failed, 6 notes | before | 20 | 19 | 0 |
| | greetings | 20 | 0 | 0 |
| Nine others in eight languages, 18 notes | before | 29 | 8 | 14 |
| | greetings and owner | 31 | 1 | 4 |

The rule about the owner was added after the Catalan meeting among the nine, where nobody greets the owner. The one
mistake left is a job for a dealer who is not in the meeting. Not measured: real recordings, other models, and meetings
with more than two people.
