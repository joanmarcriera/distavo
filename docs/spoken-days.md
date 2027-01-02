# Which Thursday?

"Harbor Street started on Thursday" is about last week, "send it by Thursday" about the next one. Until 1.28.0 the prompt
listed the recording day and the seven days after it and told the model to look every spoken day up there. A day already
past therefore got a date after the meeting.

Now the model writes only "last Thursday (before the meeting)" or "coming Thursday (after the meeting)", and `SpokenDays`
turns that into a date. The due day of a task still goes through `SpokenDue`.

## Measured on 2 January 2027

`gemma4:12b` in Ollama with the app's own options (context 16,384), facts-first prompt, invented meetings, two seeds each.
A wrong day is a date in January that no one in the meeting meant, counted once per note.

| Prompt | Notes | Wrong days |
|---|---|---|
| Calendar of the coming days (1.28.0) | 16 | 18 |
| Calendar, plus fixed words for past weekdays | 16 | 9 |
| No calendar, fixed words, dates by the app (this one) | 16 | 1 |

Eight meetings: English (3), Catalan, Spanish, French, German and Dutch. The wording was chosen on them. Three later ones
(Italian, Portuguese, English, another weekday) went through the finished code: six notes, one wrong day in both Portuguese
notes, where "Entregamos na terça-feira" can mean "we delivered" or "we deliver".

Not measured: other models, among them `gemma4:e4b`, and real recordings.

## After the review, 2 January 2027

A review found cases the first version got wrong; each has a test in `SpokenDaysTests`. A part of the day may stand before the
bracket, "the day after tomorrow" is two days, a contradiction ("coming Thursday (before the meeting)") stays as written, a
`due:` field gets the date alone, a quote in the facts list never gets a date, and a past day in a task is no longer read as the coming one.

Measured again with `gemma4:12b` on the eight meetings with known days, two notes each, names from greetings on as well: one wrong day in
16 notes (the model wrote "last Wednesday" for "yesterday"). In four notes (Spanish and Dutch) some days kept the words that were
said and got no date.
