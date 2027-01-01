// Coaching transcript formatter and checker for distavo.com/coaching-transcript/
// Everything runs in the browser: no network request is made and nothing is stored.
// Pure functions first (tested by tests/test.js), page wiring last.
'use strict';

/** "1:02:03", "02:03", "00:02:03.400" or "00:02:03,400" -> seconds; null if not a time. */
function toSeconds(text) {
  const m = /^(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?:[.,]\d{1,3})?$/.exec(text.trim());
  return m ? (+(m[1] || 0)) * 3600 + (+m[2]) * 60 + (+m[3]) : null;
}

/** Seconds -> HH:MM:SS. */
function clock(s) {
  const n = Math.floor(s), p = (x) => String(x).padStart(2, '0');
  return p(Math.floor(n / 3600)) + ':' + p(Math.floor(n / 60) % 60) + ':' + p(n % 60);
}

const TIME = '\\d{1,2}:\\d{2}(?::\\d{2})?(?:[.,]\\d{1,3})?';
const NAME = "[\\p{L}\\d_][\\p{L}\\p{M}\\d_ .'’()-]{0,48}?";

/** "Name: words" -> [name, words]; otherwise [null, text]. */
function splitName(text) {
  const m = new RegExp('^(' + NAME + '):\\s+(.*)$', 'us').exec(text);
  return m && m[1].trim().split(/\s+/).length <= 5 ? [m[1].trim(), m[2].trim()] : [null, text.trim()];
}

/** Subtitle files (.vtt and .srt): Zoom, Teams, Google Meet, Distavo. */
function parseCues(text) {
  const out = [];
  for (const block of text.split(/\n\s*\n/)) {
    const lines = block.split('\n').map((l) => l.trim()).filter(Boolean);
    const at = lines.findIndex((l) => l.includes('-->'));
    if (at < 0) continue;
    const start = toSeconds(lines[at].split('-->')[0]);
    const end = toSeconds(lines[at].split('-->')[1].trim().split(/\s+/)[0]);
    const voice = /<v(?:\.[^ >]*)?\s+([^>]+)>/.exec(lines[at + 1] || '');          // Teams: <v Name>words</v>
    const words = lines.slice(at + 1).join(' ').replace(/<[^>]+>/g, '').trim();
    if (!words) continue;
    const [name, said] = voice ? [voice[1].trim(), words] : splitName(words);
    out.push({ start, end, speaker: name, text: said });
  }
  return out;
}

/** Plain text or Word text. Knows these headers, each followed by the words on the same or the next lines:
 *  "Name  0:03" (Otter), "Name  [0:03]" (Distavo), "[Name] 00:00:03" (Zoom text), "[00:00:03] Name: words", "00:00:03 Name: words",
 *  "Name: words" (no time). */
function parseLines(text) {
  const nameTime = new RegExp('^\\[?(' + NAME + ')\\]?,?\\s*[\\[(]?(' + TIME + ')[\\])]?:?\\s*$', 'u');
  const nameTimeWords = new RegExp('^(' + NAME + ')\\s*[\\[(](' + TIME + ')[\\])]:?\\s+(.+)$', 'u');
  const timeName = new RegExp('^[\\[(]?(' + TIME + ')[\\])]?\\s*[-–]?\\s*(.*)$', 'u');
  const out = [];
  let last = null;
  const push = (start, speaker, words) => { last = { start, end: null, speaker, text: words }; out.push(last); };
  for (const raw of text.split('\n')) {
    const line = raw.replace(/\t/g, '  ').trim();
    if (!line) continue;
    let m;
    if ((m = nameTime.exec(line))) { push(toSeconds(m[2]), m[1].trim(), ''); continue; }
    if ((m = nameTimeWords.exec(line))) { push(toSeconds(m[2]), m[1].trim(), m[3].trim()); continue; }
    if ((m = timeName.exec(line)) && toSeconds(m[1]) !== null) {
      const [name, words] = splitName(m[2] + (/:$/.test(m[2]) ? ' ' : ''));
      if (name) push(toSeconds(m[1]), name, words);
      else if (/^[^:]+:$/.test(m[2])) push(toSeconds(m[1]), m[2].slice(0, -1).trim(), '');
      else push(toSeconds(m[1]), null, words);
      continue;
    }
    const [name, words] = splitName(line);
    if (name) push(null, name, words);
    else if (last) last.text = (last.text + ' ' + line).trim();      // the words under a header
  }
  return out.filter((c) => c.text);
}

/** Any supported text -> cues. A cue without a speaker belongs to the previous one. */
function parseTranscript(text) {
  const t = text.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n');
  const cues = t.includes('-->') ? parseCues(t) : parseLines(t);
  let who = null;
  for (const c of cues) { if (c.speaker) who = c.speaker; else c.speaker = who; }
  return cues;
}

/** Joins neighbouring cues of one role. `roles` maps a speaker name to "Coach", "Client" or "" (leave out). */
function toTurns(cues, roles) {
  const turns = [];
  for (const c of cues) {
    const role = roles[c.speaker ?? ''];
    if (!role) continue;
    const last = turns[turns.length - 1];
    if (last && last.role === role) last.text += ' ' + c.text;
    else turns.push({ role, start: c.start, text: c.text });
  }
  return turns;
}

/** First guess: the speaker who asks the larger share of questions is the coach. */
function guessRoles(cues) {
  const share = {};
  for (const c of cues) {
    const s = share[c.speaker ?? ''] ??= { q: 0, n: 0, words: 0 };
    s.q += (c.text.match(/\?/g) || []).length; s.n += 1; s.words += c.text.split(/\s+/).length;
  }
  const main = Object.keys(share).sort((a, b) => share[b].words - share[a].words);
  const two = main.slice(0, 2).sort((a, b) => share[b].q / share[b].words - share[a].q / share[a].words);
  const roles = {};
  for (const n of main) roles[n] = '';
  if (two[0] !== undefined) roles[two[0]] = 'Coach';
  if (two[1] !== undefined) roles[two[1]] = 'Client';
  for (const n of main) if (/^coach$/i.test(n)) { for (const k of main) if (roles[k] === 'Coach') roles[k] = 'Client'; roles[n] = 'Coach'; }
  return roles;
}

/** The checks a file can show. Each: {ok: true | false | null (look yourself), text}. */
function checkTurns(turns, cues) {
  const out = [], add = (ok, text) => out.push({ ok, text });
  const roles = new Set(turns.map((t) => t.role));
  add(roles.has('Coach') && roles.has('Client'), 'Coach and client are both labelled');
  const untimed = turns.filter((t) => t.start === null).length;
  add(turns.length > 0 && untimed === 0, untimed ? untimed + ' of ' + turns.length + ' changes of speaker have no time' : 'A time at every change of speaker');
  let back = 0;
  for (let i = 1; i < turns.length; i++) if (turns[i].start !== null && turns[i - 1].start !== null && turns[i].start < turns[i - 1].start) back++;
  if (back) add(false, 'Times go backwards in ' + back + (back === 1 ? ' place' : ' places'));
  const ends = cues.map((c) => c.end ?? c.start).filter((x) => x !== null);
  if (ends.length) {
    const end = Math.max(...ends);
    if (end > 3600) add(false, 'The transcript runs past 60 minutes (' + clock(end) + ')');
    else if (end < 1200) add(false, 'The transcript ends at ' + clock(end) + '. A session must last at least 20 minutes');
    else add(true, 'The transcript ends at ' + clock(end) + ', inside 20 to 60 minutes');
  }
  add(null, 'Word for word: listen once and put back any words the software left out or got wrong');
  add(null, 'First names only, in the recording too');
  return out;
}

/** Checks on the recording itself. `seconds` is null when the browser can't read the file. */
function checkRecording(name, bytes, seconds) {
  const out = [], dot = name.lastIndexOf('.'), stem = name.slice(0, dot), ext = name.slice(dot + 1).toLowerCase();
  out.push({ ok: ['mp3', 'wma', 'mp4', 'm4a'].includes(ext), text: 'File type .' + ext + ' (accepted: MP3, WMA, MP4, M4A, sound only)' });
  out.push({ ok: bytes <= 95e6, text: (bytes / 1e6).toFixed(1) + ' MB (limit 95 MB)' });
  out.push({ ok: /^[A-Za-z0-9]+$/.test(stem), text: 'File name uses only letters and numbers' });
  if (seconds === null || !isFinite(seconds)) out.push({ ok: null, text: 'Your browser can\'t read the length: check that it is 20 to 60 minutes' });
  else out.push({ ok: seconds >= 1200 && seconds <= 3600, text: 'Length ' + clock(seconds) + ' (20 to 60 minutes)' });
  return out;
}

// --- Word files: a .docx is a zip of XML files -----------------------------------------------------------------

function crc32(bytes) {
  let c = ~0;
  for (const b of bytes) { c ^= b; for (let k = 0; k < 8; k++) c = (c >>> 1) ^ (0xEDB88320 & -(c & 1)); }
  return ~c >>> 0;
}

/** Uncompressed zip of [name, string] pairs. */
function zip(files) {
  const enc = new TextEncoder(), parts = [], central = [];
  let offset = 0;
  const head = (sig, size) => { const v = new DataView(new ArrayBuffer(size)); v.setUint32(0, sig, true); return v; };
  for (const [name, body] of files) {
    const n = enc.encode(name), d = enc.encode(body), crc = crc32(d);
    const l = head(0x04034b50, 30), c = head(0x02014b50, 46);
    l.setUint16(4, 20, true); l.setUint16(6, 0x800, true); l.setUint16(12, 0x21, true);
    l.setUint32(14, crc, true); l.setUint32(18, d.length, true); l.setUint32(22, d.length, true); l.setUint16(26, n.length, true);
    c.setUint16(4, 20, true); c.setUint16(6, 20, true); c.setUint16(8, 0x800, true); c.setUint16(14, 0x21, true);
    c.setUint32(16, crc, true); c.setUint32(20, d.length, true); c.setUint32(24, d.length, true); c.setUint16(28, n.length, true);
    c.setUint32(42, offset, true);
    parts.push(l.buffer, n, d); central.push(c.buffer, n); offset += 30 + n.length + d.length;
  }
  const size = central.reduce((a, b) => a + b.byteLength, 0), e = head(0x06054b50, 22);
  e.setUint16(8, files.length, true); e.setUint16(10, files.length, true); e.setUint32(12, size, true); e.setUint32(16, offset, true);
  return new Blob([...parts, ...central, e.buffer], { type: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document' });
}

/** Turns -> .docx: a bold label and the time, then the words, on separate lines. */
function makeDocx(turns) {
  const esc = (s) => s.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  const run = (s, bold) => '<w:r>' + (bold ? '<w:rPr><w:b/></w:rPr>' : '') + '<w:t xml:space="preserve">' + esc(s) + '</w:t></w:r>';
  const body = turns.map((t) => '<w:p><w:pPr><w:keepNext/><w:spacing w:before="160"/></w:pPr>' + run(t.role, true) + run('  ' + (t.start === null ? '[time missing]' : clock(t.start))) + '</w:p><w:p>' + run(t.text) + '</w:p>').join('');
  const x = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
  return zip([
    ['[Content_Types].xml', x + '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>'],
    ['_rels/.rels', x + '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>'],
    ['word/document.xml', x + '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>' + body + '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>'],
  ]);
}

/** .docx -> text, one line per paragraph. Reads the zip's own directory; throws a readable message if it can't. */
async function readDocx(buffer) {
  const v = new DataView(buffer), u8 = new Uint8Array(buffer);
  let e = buffer.byteLength - 22;
  while (e >= 0 && v.getUint32(e, true) !== 0x06054b50) e--;
  if (e < 0) throw new Error('This is not a Word .docx file.');
  let p = v.getUint32(e + 16, true);
  for (let i = v.getUint16(e + 10, true); i > 0; i--) {
    const method = v.getUint16(p + 10, true), size = v.getUint32(p + 20, true), nameLen = v.getUint16(p + 28, true);
    const name = new TextDecoder().decode(u8.subarray(p + 46, p + 46 + nameLen)), at = v.getUint32(p + 42, true);
    if (name === 'word/document.xml') {
      const from = at + 30 + v.getUint16(at + 26, true) + v.getUint16(at + 28, true);
      let data = new Blob([u8.subarray(from, from + size)]);
      if (method === 8) data = await new Response(data.stream().pipeThrough(new DecompressionStream('deflate-raw'))).blob();
      const xml = new DOMParser().parseFromString(await data.text(), 'application/xml');
      const W = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
      return [...xml.getElementsByTagNameNS(W, 'p')].map((para) => [...para.getElementsByTagNameNS(W, '*')]
        .map((n) => n.localName === 't' ? n.textContent : n.localName === 'br' ? '\n' : n.localName === 'tab' && n.parentNode.localName === 'r' ? '\t' : '').join('')).join('\n');
    }
    p += 46 + nameLen + v.getUint16(p + 30, true) + v.getUint16(p + 32, true);
  }
  throw new Error('This Word file has no text in it.');
}

// --- The page --------------------------------------------------------------------------------------------------

function start() {
  const $ = (id) => document.getElementById(id);
  let cues = [], turns = [];
  const list = (el, checks) => {
    el.replaceChildren(...checks.map((c) => {
      const li = document.createElement('li'), b = document.createElement('strong');
      b.textContent = c.ok === null ? 'Check yourself: ' : c.ok ? 'OK: ' : 'To fix: ';
      li.className = c.ok === null ? 'look' : c.ok ? 'good' : 'bad';
      li.append(b, c.text); return li;
    }));
  };
  const refresh = () => {
    const roles = {};
    for (const s of $('speakers').querySelectorAll('select')) roles[s.dataset.name] = s.value;
    turns = toTurns(cues, roles);
    list($('checks'), checkTurns(turns, cues));
    $('preview').replaceChildren(...turns.slice(0, 6).flatMap((t) => {
      const h = document.createElement('p'), b = document.createElement('strong'), w = document.createElement('p');
      b.textContent = t.role; h.append(b, '  ' + (t.start === null ? '[time missing]' : clock(t.start)));
      w.textContent = t.text.length > 240 ? t.text.slice(0, 240) + '…' : t.text; return [h, w];
    }));
    $('download').disabled = turns.length === 0;
  };
  const show = (text) => {
    cues = parseTranscript(text);
    if (!cues.length) { $('result').hidden = true; $('message').textContent = 'No speakers or times found. Try the .vtt file from Zoom or Teams, or lines such as "00:01:05 Anna: words".'; return; }
    $('message').textContent = cues.length + ' pieces of speech read. They stay in this page.';
    const roles = guessRoles(cues);
    $('speakers').replaceChildren(...Object.keys(roles).map((name) => {
      const label = document.createElement('label'), select = document.createElement('select');
      select.dataset.name = name;
      for (const [v, t] of [['Coach', 'Coach'], ['Client', 'Client'], ['', 'Leave out']]) select.add(new Option(t, v, false, v === roles[name]));
      select.addEventListener('change', refresh);
      label.append((name || 'No name') + ' is the ', select); return label;
    }));
    $('result').hidden = false; refresh();
  };
  $('file').addEventListener('change', async (ev) => {
    const f = ev.target.files[0]; if (!f) return;
    try { show(/\.docx$/i.test(f.name) ? await readDocx(await f.arrayBuffer()) : await f.text()); }
    catch (err) { $('result').hidden = true; $('message').textContent = err.message; }
  });
  $('read').addEventListener('click', () => show($('paste').value));
  $('download').addEventListener('click', () => {
    const a = document.createElement('a'); a.href = URL.createObjectURL(makeDocx(turns)); a.download = 'CoachingTranscript.docx'; a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  });
  $('audio').addEventListener('change', (ev) => {
    const f = ev.target.files[0]; if (!f) return;
    const player = document.createElement('audio'), url = URL.createObjectURL(f);
    const done = (s) => { URL.revokeObjectURL(url); list($('audio-checks'), checkRecording(f.name, f.size, s)); };
    player.preload = 'metadata'; player.onloadedmetadata = () => done(player.duration); player.onerror = () => done(null); player.src = url;
  });
}
if (typeof document !== 'undefined' && document.getElementById('file')) start();
