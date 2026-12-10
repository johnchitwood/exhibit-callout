import * as pdfjs from '../../node_modules/pdfjs-dist/build/pdf.min.mjs';
import { Stage, drawMarks } from './stage.js';
import { Jury } from './jury.js';
import { search, lineAround } from './text.js';
import { imageToPdf, markedCopy, flattenedCopy, stampText } from './save.js';

const api = window.api, $ = s => document.querySelector(s);
const PJ = 'app://exhibit/node_modules/pdfjs-dist/';
pdfjs.GlobalWorkerOptions.workerSrc = PJ + 'build/pdf.worker.min.mjs';
const STATUS = { notAdmitted: 'Not admitted', admitted: 'Admitted', demonstrative: 'Demonstrative' };

const stage = new Stage($('#stagewrap'));
const exhibits = [];
let ex = null, tool = 'callout', jury = null, settings = { requireAdmission: true }, note = '';

// --- Dialog ---------------------------------------------------------------------------------------
let dlgQueue = Promise.resolve();
/** Returns { button, value }. The last button is Cancel when there is more than one. */
function ask(title, text, { buttons = ['OK'], input = null, value = '', placeholder = '' } = {}) {
  return (dlgQueue = dlgQueue.then(() => new Promise(ok => {
    const d = $('#dlg'), f = d.querySelector('input');
    d.querySelector('h2').textContent = title; d.querySelector('p').textContent = text;
    f.hidden = !input; f.type = input || 'text'; f.value = value; f.placeholder = placeholder;
    const box = d.querySelector('.btns'); box.replaceChildren();
    buttons.forEach((b, i) => {
      const e = document.createElement('button'); e.textContent = b; e.value = String(i); e.type = i ? 'button' : 'submit'; if (!i) e.className = 'main';
      if (i) e.onclick = () => d.close(String(i));
      box.prepend(e);
    });
    d.returnValue = ''; d.showModal(); (input ? f : box.lastChild).focus();
    d.onclose = () => { const i = d.returnValue === '' ? -1 : +d.returnValue, v = f.value; f.value = ''; ok({ button: i < 0 ? buttons.length > 1 ? buttons.at(-1) : buttons[0] : buttons[i], value: v }); };
  })));
}
const tell = (t, s) => ask(t, s);
const errText = e => String(e?.message || e).replace(/^Error invoking remote method '[^']+': (\w*Error: )?/, '');

// --- Exhibits ---------------------------------------------------------------------------------------
class Exhibit {
  constructor(file) {
    Object.assign(this, { name: file.name, dir: file.dir, key: file.key, page: 0, marks: [], callouts: [], spotlight: null, step: -1, hits: [], hit: -1, dirty: false, sizes: [], pages: [] });
    this.info = { fileName: file.name, label: '', status: 'notAdmitted', steps: [] };
  }
  get count() { return this.pdf.numPages; }
  getPage(i) { return this.pages[i] ||= this.pdf.getPage(i + 1); }
  async pageSize(i) { return this.sizes[i] ||= (v => ({ w: v.width, h: v.height }))((await this.getPage(i)).getViewport({ scale: 1 })); }
  stamp(i) { return stampText(this.info.label, i, this.count); }
  get mayShow() { return this.info.status !== 'notAdmitted'; }
  get base() { return this.name.replace(/\.[^.]+$/, ''); }
}

async function openPath(p) {
  let file;
  try { file = await api.invoke('read-file', p); } catch (e) { return tell('Could not open that file', errText(e)); }
  const dup = exhibits.find(e => e.key === file.key && e.name === file.name);
  if (dup) return activate(dup);
  const e = new Exhibit(file);
  let task;
  try {
    e.bytes = file.kind === 'pdf' ? file.data : await imageToPdf(file);
    let tries = 0, cancelled = false;
    task = pdfjs.getDocument({ data: e.bytes.slice(), cMapUrl: PJ + 'cmaps/', cMapPacked: true, standardFontDataUrl: PJ + 'standard_fonts/', wasmUrl: PJ + 'wasm/', iccUrl: PJ + 'iccs/', isEvalSupported: false, enableXfa: false });
    task.onPassword = async update => {
      e.encrypted = true;
      if (tries++ >= 3) { cancelled = true; task.destroy(); tell(`Could not unlock ${e.name}`, 'The password was not accepted.'); return; }
      const r = await ask(`“${e.name}” is password-protected`, tries === 1 ? 'Enter the password to open it.' : 'That password didn’t work. Try again.', { buttons: ['Open', 'Cancel'], input: 'password' });
      if (r.button !== 'Open') { cancelled = true; task.destroy(); } else update(r.value);
    };
    try { e.pdf = await task.promise; } catch (err) { if (cancelled) return; throw err; }
    e.close = () => task.destroy();
    e.info = { ...e.info, ...(await api.invoke('info-load', e.key) || {}), fileName: e.name };
    await e.pageSize(0);
  } catch (err) { task?.destroy(); return tell(`Could not open ${file.name}`, `The file may be damaged.\n${errText(err)}`); }
  exhibits.push(e);
  await activate(e);
}
async function openAll(list) { for (const p of list) await openPath(p); }

async function activate(e) {
  if (ex === e && e) return;
  ex = e;
  $('#empty').hidden = !!e;
  if (!e) stage.clear(); else {
    stage.drop();
    if (await stage.show(e, e.page) && ex === e) { stage.setSpotlight(e.spotlight); if (e.callouts.length) stage.setCallouts(e.callouts, false); }
  }
  juryUpdate(); buildThumbs(); update();
}
async function closeTab(e = ex) {
  if (!e) return;
  if (e.dirty && (await ask(`Close ${e.name}?`, 'Its marks haven’t been saved and will be lost.', { buttons: ['Close', 'Cancel'] })).button !== 'Close') return;
  const i = exhibits.indexOf(e); if (i < 0) return;
  exhibits.splice(i, 1);
  if (jury?.pin?.ex === e) jury.setPin(null);
  if (ex === e) { ex = null; if (exhibits.length) await activate(exhibits[Math.min(i, exhibits.length - 1)]); else await activate(null); }
  await juryUpdate();
  e.close(); update();
}
function setInfo(e, change) { Object.assign(e.info, change); api.invoke('info-save', e.key, e.info).catch(err => tell('Could not remember that setting', errText(err))); juryUpdate(); update(); }

// --- Pages ------------------------------------------------------------------------------------------
async function go(i) {
  if (!ex) return;
  const e = ex;
  if (stage.open) { await closeCallouts(true); if (ex !== e) return; if (typeof i === 'function') i = i(); }
  if (typeof i === 'function') i = i();
  i = Math.min(e.count - 1, Math.max(0, i));
  if (i === e.page && stage.page === i) return;
  e.page = i; setSpotlight(null); hidePointer(); e.callouts = [];
  update();
  const a = stage.show(e, i).catch(err => { if (e.page === i) tell('That page could not be drawn', errText(err)); });
  juryUpdate();
  await a;
  if (ex === e && e.page === i) { stage.setSpotlight(null); showFind(); }
}

// --- Callouts and marks ------------------------------------------------------------------------------
function addCallout(page, rect) {
  if (page !== ex.page || stage.page !== page) return;
  const s = { page, rect };
  ex.callouts = ex.callouts.length >= 2 ? [ex.callouts[0], s] : [...ex.callouts, s];
  stage.setCallouts(ex.callouts, true);
  if (jury?.showing(ex)) jury.main.setCallouts(ex.callouts, true);
  update();
}
async function closeCallouts(animated) {
  if (!ex) return;
  ex.callouts = [];
  if (jury?.showing(ex)) jury.main.dismiss(animated);
  const p = stage.dismiss(animated); update(); await p;
}
function marksChanged(e = ex) {
  e.dirty = e.marks.length > 0;
  if (e === ex) stage.refreshMarks();
  if (jury?.showing(e)) jury.main.refreshMarks();
  if (jury?.left.ex === e) jury.left.refreshMarks();
  update();
}
const addMark = m => { ex.marks.push(m); marksChanged(); };
function setSpotlight(s) { if (!ex) return; ex.spotlight = s; stage.setSpotlight(s); if (jury?.showing(ex)) jury.main.setSpotlight(s); }
function hidePointer() { stage.hidePointer(); jury?.main.hidePointer(); }

// --- Jury --------------------------------------------------------------------------------------------
const held = e => settings.requireAdmission && !!e && !e.mayShow;
async function juryUpdate() {
  if (!jury) return;
  const p = jury.sync(ex, held(ex));
  const q = jury.pin ? jury.setPin(jury.pin.ex, jury.pin.page, held(jury.pin.ex)) : null;
  update();
  try { await Promise.all([p, q]); } catch (e) { console.error(e); }
  update();
}
let juryOpening = null;
window.juryReady = w => { jury = new Jury(w, juryOpening?.external); juryOpening = null; juryUpdate(); };
api.on('jury-closed', () => { jury = null; juryOpening = null; update(); });
async function toggleJury() {
  if (jury) return api.invoke('jury-close');
  if (juryOpening) return;
  juryOpening = {}; juryOpening = await api.invoke('jury-prepare');
  if (!window.open('app://exhibit/src/ui/jury.html', 'jury')) juryOpening = null;
}

// --- Find -------------------------------------------------------------------------------------------
let findRun = 0;
async function find(q) {
  if (!ex) return 0;
  const e = ex, run = ++findRun; e.hits = []; e.hit = -1; stage.setFind([]);
  if (!q.trim()) { update(); return 0; }
  note = 'Searching…'; update();
  let r; try { r = await search(e, q); } finally { note = ''; }
  if (run !== findRun || ex !== e) { update(); return 0; }
  e.hits = r.hits; e.hit = r.hits.length ? 0 : -1;
  if (!r.hits.length) { note = `No matches for “${q}”` + (r.blank ? ` (${r.blank} of ${e.count} pages have no searchable text)` : ''); setTimeout(() => { note = ''; update(); }, 5000); }
  await showHit(); update();
  return r.hits.length;
}
function showFind() { const h = ex?.hits[ex.hit]; stage.setFind(h && h.page === ex.page ? h.rects : []); }
async function showHit() {
  const h = ex?.hits[ex.hit]; if (!h) return;
  if (stage.open) await closeCallouts(false);
  if (h.page !== ex.page) await go(h.page);
  showFind(); update();
}
function stepHit(d) { if (!ex?.hits.length) { $('#search').focus(); return; } ex.hit = (ex.hit + d + ex.hits.length) % ex.hits.length; return showHit(); }
async function calloutHit() {
  const e = ex, h = e?.hits[e.hit]; if (!h) return;
  if (h.page !== e.page) await go(h.page);
  const l = await lineAround(e, h), s = await e.pageSize(h.page); if (ex !== e || e.page !== h.page) return;
  const px = Math.max(10, l.h * .5), py = Math.max(5, l.h * .45);
  const x = Math.max(0, l.x - px), y = Math.max(0, l.y - py);
  stage.setFind([]);
  addCallout(h.page, { x, y, w: Math.min(s.w, l.x + l.w + px) - x, h: Math.min(s.h, l.y + l.h + py) - y });
}
async function redactText(q) {
  const e = ex, r = await search(e, q);
  let n = 0;
  for (const h of r.hits) { const id = {}; for (const b of h.rects) { e.marks.push({ page: h.page, type: 'redact', group: id, rect: { x: b.x - 1.5, y: b.y - 1.5, w: b.w + 3, h: b.h + 3 } }); n++; } }
  if (n) marksChanged(e);
  return { n, blank: r.blank };
}

// --- Commands ----------------------------------------------------------------------------------------
async function save(flat) {
  if (!ex) return;
  const e = ex, red = e.marks.filter(m => m.type === 'redact').length;
  if (!flat && e.encrypted) {
    if ((await ask('This exhibit is password-protected', 'A marked copy can’t be made of it. You can save a flattened copy instead. The flattened copy will not have a password.', { buttons: ['Save Flattened Copy', 'Cancel'] })).button === 'Cancel') return;
    flat = true;
  } else if (!flat && red) {
    const r = await ask(`This exhibit has ${red} redaction box${red > 1 ? 'es' : ''}.`, 'In a marked copy the text under a redaction box is still there: anyone can remove the box, or copy the text out. To remove that text for good, save a flattened copy instead.', { buttons: ['Save Flattened Copy', 'Save Marked Copy Anyway', 'Cancel'] });
    if (r.button === 'Cancel') return;
    flat = r.button === 'Save Flattened Copy';
  }
  try {
    const f = await api.invoke('save-dialog', { dir: e.dir, name: `${e.base} (${flat ? 'flattened' : 'marked'}).pdf`, title: flat ? 'Save flattened copy' : 'Save marked copy' });
    if (!f) return;
    const n = e.marks.length;
    const bytes = flat ? await flattenedCopy(e, i => { note = `Saving page ${i} of ${e.count}…`; update(); }) : await markedCopy(e);
    await api.invoke('write-file', f, bytes);
    if (e.marks.length === n) e.dirty = false;
    note = 'Saved'; setTimeout(() => { if (note === 'Saved') { note = ''; update(); } }, 4000);
  } catch (err) {
    note = '';
    tell('Could not save', /encrypt/i.test(errText(err)) ? 'This PDF is locked against changes. Use Save Flattened Copy instead.' : errText(err));
  }
  update();
}
async function saveStep() {
  if (!ex?.callouts.length) return;
  const e = ex, boxes = [];
  for (const c of e.callouts) {       // stored in the PDF's own coordinates, the same as the Mac version
    const vp = (await e.getPage(c.page)).getViewport({ scale: 1 }), r = c.rect, a = vp.convertToPdfPoint(r.x, r.y), b = vp.convertToPdfPoint(r.x + r.w, r.y + r.h);
    boxes.push({ page: c.page, x: Math.min(a[0], b[0]), y: Math.min(a[1], b[1]), w: Math.abs(a[0] - b[0]), h: Math.abs(a[1] - b[1]) });
  }
  e.step = e.info.steps.length;
  setInfo(e, { steps: [...e.info.steps, { boxes }] });
}
async function goStep(i) {
  const e = ex, st = e?.info.steps[i]; if (!st?.boxes.length) return;
  e.step = i;
  const page = st.boxes[0].page; if (!(page >= 0 && page < e.count)) return;
  if (stage.open) closeCallouts(false);
  if (page !== e.page) await go(page);
  if (ex !== e || e.page !== page) return;
  const vp = (await e.getPage(page)).getViewport({ scale: 1 });
  for (const b of st.boxes.filter(b => b.page === page)) {
    const p = vp.convertToViewportPoint(b.x, b.y), q = vp.convertToViewportPoint(b.x + b.w, b.y + b.h);
    addCallout(page, { x: Math.min(p[0], q[0]), y: Math.min(p[1], q[1]), w: Math.abs(p[0] - q[0]), h: Math.abs(p[1] - q[1]) });
  }
}
function setTool(t) { tool = t; $('#ink').dataset.tool = t; if (t !== 'laser') hidePointer(); update(); }
const typing = () => { const a = document.activeElement; return !!a && (a.tagName === 'SELECT' || a.tagName === 'TEXTAREA' || (a.tagName === 'INPUT' && a.type !== 'checkbox')); };
const nextTab = d => { if (exhibits.length > 1) activate(exhibits[(exhibits.indexOf(ex) + d + exhibits.length) % exhibits.length]); };

const commands = {
  open: async () => openAll(await api.invoke('open-dialog')),
  'close-tab': () => closeTab(), 'save-marked': () => save(false), 'save-flat': () => save(true),
  undo: () => { if (typing()) return document.execCommand('undo'); const m = ex?.marks.pop(); if (!m) return; if (m.group) ex.marks = ex.marks.filter(x => x.group !== m.group); marksChanged(); },
  'clear-marks': async () => { const e = ex; if (!e?.marks.length) return; if ((await ask(`Clear all ${e.marks.length} mark${e.marks.length > 1 ? 's' : ''} on this exhibit?`, '', { buttons: ['Clear', 'Cancel'] })).button === 'Clear') { e.marks = []; marksChanged(e); } },
  find: () => { $('#search').focus(); $('#search').select(); }, 'find-next': () => stepHit(1), 'find-prev': () => stepHit(-1), 'callout-match': calloutHit,
  'redact-text': async () => {
    if (!ex) return;
    const r = await ask('Redact every occurrence of…', 'Adds a black box over each match on every page, in any capitalization. Scanned pages have no searchable text, so they won’t match unless the PDF was OCR’d. Check the result before you save.', { buttons: ['Redact', 'Cancel'], input: 'text', placeholder: 'e.g. a name or a date of birth' });
    if (r.button !== 'Redact' || !r.value.trim()) return;
    const { n, blank } = await redactText(r.value);
    tell(n ? `Added ${n} redaction box${n > 1 ? 'es' : ''}` : 'No matches found', (n ? 'Use Save Flattened Copy to remove the text underneath permanently.' : 'Nothing was redacted.') + (blank ? `\n\nNot checked: ${blank} page${blank > 1 ? 's have' : ' has'} no searchable text. Look at ${blank > 1 ? 'those' : 'that one'} yourself.` : ''));
  },
  'close-callouts': () => closeCallouts(true),
  'set-label': async () => { const e = ex; if (!e) return; const r = await ask('Exhibit label', 'Shown as a stamp on the jury display and burned into flattened copies, e.g. “State’s Ex. 12”. Leave blank for no stamp.', { buttons: ['OK', 'Cancel'], input: 'text', value: e.info.label, placeholder: 'State’s Ex. 12' }); if (r.button === 'OK') setInfo(e, { label: r.value.trim() }); },
  'st-notAdmitted': () => ex ? setInfo(ex, { status: 'notAdmitted' }) : update(), 'st-admitted': () => ex ? setInfo(ex, { status: 'admitted' }) : update(), 'st-demonstrative': () => ex ? setInfo(ex, { status: 'demonstrative' }) : update(),
  'toggle-admitted': () => ex && setInfo(ex, { status: ex.info.status === 'admitted' ? 'notAdmitted' : 'admitted' }),
  'save-step': saveStep, 'next-step': () => ex && goStep(ex.step + 1), 'prev-step': () => ex && goStep(ex.step - 1),
  'clear-steps': async () => { const e = ex, n = e?.info.steps.length; if (n && (await ask(`Delete the ${n} saved callout${n > 1 ? 's' : ''} for this exhibit?`, '', { buttons: ['Delete', 'Cancel'] })).button === 'Delete') { e.step = -1; setInfo(e, { steps: [] }); } },
  list: () => { $('#list').hidden = !$('#list').hidden; update(); },
  jury: toggleJury, blank: () => { if (jury) { jury.setBlank(!jury.blank); update(); } },
  pin: () => { if (jury && ex) jury.pin ? jury.setPin(null) : jury.setPin(ex, ex.page, held(ex)); update(); },
  require: () => setRequire(!settings.requireAdmission),
  next: () => go(() => ex.page + 1), prev: () => go(() => ex.page - 1), first: () => go(0), last: () => ex && go(ex.count - 1),
  'next-tab': () => nextTab(1), 'prev-tab': () => nextTab(-1),
  'zoom-in': () => zoom(stage.zoom * 1.25), 'zoom-out': () => zoom(stage.zoom / 1.25), 'zoom-fit': () => zoom(1),
  thumbs: () => { $('#thumbs').hidden = !$('#thumbs').hidden; buildThumbs(); }, fullscreen: () => api.invoke('fullscreen'),
  help: () => tell('Keyboard shortcuts', 'C callout · H highlight · D draw · R redact · P pan · L laser · S spotlight\nArrows, Space, Page Up/Down: change page\nEsc or click: close callouts\nB: blank the jury screen\n] and [: saved callouts\nCtrl+F find, then Enter for a callout around the match\nCtrl+Shift+J jury display · Ctrl+Shift+A admitted · Ctrl+Shift+E exhibit list'),
};
for (const t of ['callout', 'highlight', 'pen', 'redact', 'pan', 'laser', 'spotlight']) commands['tool-' + t] = () => setTool(t);
function zoom(z, at) { if (!ex) return; if (stage.open) closeCallouts(false); stage.setZoom(z, at); }
function setRequire(v) { settings.requireAdmission = v; api.invoke('settings-set', settings); juryUpdate(); update(); }
const run = c => { if (!$('#dlg').open) return Promise.resolve(commands[c]?.()).catch(e => { console.error(e); tell('Something went wrong', errText(e)); }); };
api.on('cmd', run);
api.on('open-files', openAll);

// --- Screen updates ------------------------------------------------------------------------------------
let last = '';
function update() {
  const p = [];
  if (note) p.push(note);
  if (ex) {
    p.push(`Page ${ex.page + 1} of ${ex.count}`); if (ex.info.label) p.push(ex.info.label); p.push(STATUS[ex.info.status]);
    if (ex.hit >= 0) p.push(`Match ${ex.hit + 1} of ${ex.hits.length} (Enter = callout)`);
    if (ex.info.steps.length) p.push(`Saved ${ex.step >= 0 ? ex.step + 1 + '/' : ''}${ex.info.steps.length} ([ ])`);
  }
  const js = !jury ? '' : jury.blank ? 'BLANK' : held(ex) ? 'HELD (not admitted)' : ex ? 'LIVE' : 'nothing open';
  if (jury) p.push(`Jury: ${js}${jury.pin ? ' · side by side' : ''}`);
  $('#status').textContent = $('#status').title = p.join('  ·  ');
  $('#jury').classList.toggle('live', js === 'LIVE'); $('#jury').textContent = jury ? `Jury: ${js.split(' ')[0]}` : 'Jury display';
  $('#blank').hidden = !jury; $('#blank').classList.toggle('on', !!jury?.blank);
  document.querySelectorAll('#tools button').forEach(b => b.classList.toggle('on', b.dataset.tool === tool));
  stage.setStamp(ex ? ex.stamp(ex.page) : '');
  document.querySelectorAll('.thumb').forEach((t, i) => t.classList.toggle('on', i === ex?.page));
  const sig = JSON.stringify([exhibits.map(e => [e.name, e.info.label, e.info.status, e === ex]), settings.requireAdmission, $('#list').hidden]);
  if (sig !== last) { last = sig; drawLists(); }
  document.title = ex ? `${ex.info.label || ex.name} - Exhibit Callout` : 'Exhibit Callout';
  const st = ex?.info.status;
  api.invoke('menu-state', { dirty: exhibits.some(e => e.dirty), checked: { 'st-notAdmitted': st === 'notAdmitted', 'st-admitted': st === 'admitted', 'st-demonstrative': st === 'demonstrative', require: settings.requireAdmission, pin: !!jury?.pin },
    enabled: { pin: !!jury && !!ex, blank: !!jury, 'save-step': !!ex?.callouts.length, 'next-step': !!ex?.info.steps.length, 'prev-step': !!ex?.info.steps.length, 'clear-steps': !!ex?.info.steps.length, 'save-marked': !!ex, 'save-flat': !!ex, 'redact-text': !!ex, 'set-label': !!ex } });
}
function drawLists() {
  const mk = (t, o) => Object.assign(document.createElement(t), o);
  $('#tabs').replaceChildren(...exhibits.map(e => {
    const t = mk('div', { className: 'tab' + (e === ex ? ' on' : ''), title: `${e.name} (${STATUS[e.info.status]})`, onclick: () => activate(e), onauxclick: v => v.button === 1 && closeTab(e) });
    t.append(mk('i', { className: e.info.status }), mk('span', { textContent: e.info.label || e.name }), mk('button', { textContent: '×', title: 'Close', tabIndex: -1, onclick: v => { v.stopPropagation(); closeTab(e); } }));
    return t;
  }));
  if ($('#rows').contains(document.activeElement) && document.activeElement.tagName === 'INPUT') { last = ''; return; }   // don't clobber a label being typed
  $('#rows').replaceChildren(...exhibits.map(e => {
    const r = mk('div', { className: 'row' }), l = mk('input', { value: e.info.label, placeholder: 'Set label…', onchange: v => { const s = v.target.value.trim(); v.target.blur(); setInfo(e, { label: s }); } }), s = mk('select', { onchange: v => setInfo(e, { status: v.target.value }) });
    for (const [k, v] of Object.entries(STATUS)) s.append(mk('option', { value: k, textContent: v }));
    s.value = e.info.status;
    r.append(mk('button', { className: 'f', textContent: e.name, title: 'Double-click to bring to the front', ondblclick: () => activate(e) }), l, s);
    return r;
  }));
  $('#require').checked = settings.requireAdmission;
}
$('#require').onchange = e => setRequire(e.target.checked);

let thumbObs = null;
function buildThumbs() {
  thumbObs?.disconnect();
  const box = $('#thumbs'); box.replaceChildren();
  if (box.hidden || !ex) return;
  const e = ex;
  thumbObs = new IntersectionObserver(es => es.forEach(async v => {
    if (!v.isIntersecting || v.target.dataset.done) return;
    v.target.dataset.done = 1;
    const i = +v.target.dataset.i, s = await e.pageSize(i), c = v.target.firstChild, p = await e.getPage(i), vp = p.getViewport({ scale: 220 / s.w });
    c.width = Math.round(vp.width); c.height = Math.round(vp.height);
    await p.render({ canvas: c, viewport: vp, background: '#fff' }).promise.catch(() => {});
    drawMarks(c.getContext('2d'), e.marks, i, 220 / s.w);
  }), { root: box, rootMargin: '300px' });
  for (let i = 0; i < e.count; i++) {
    const t = document.createElement('div'); t.className = 'thumb'; t.dataset.i = i; t.append(document.createElement('canvas'), String(i + 1)); t.onclick = () => go(i);
    box.append(t); thumbObs.observe(t);
  }
  update();
}

// --- Mouse ---------------------------------------------------------------------------------------------
const ink = $('#ink'), ictx = ink.getContext('2d');
let drag = null;
const at = e => { const r = ink.getBoundingClientRect(); return { x: e.clientX - r.left, y: e.clientY - r.top }; };
function point(p) { if (!ex || !stage.base) return; const v = stage.toView(p, stage.surface(p)); stage.showPointer(ex.page, v); if (jury?.showing(ex)) jury.main.showPointer(ex.page, v); }
ink.addEventListener('pointerdown', e => {
  if (e.button !== 0) return;
  if (document.activeElement instanceof HTMLElement) document.activeElement.blur();
  if (!ex || !stage.base || stage.page !== ex.page) return;
  ink.setPointerCapture(e.pointerId); const p = at(e); drag = { a: p, b: p, pts: [p] };
});
ink.addEventListener('pointermove', e => {
  const p = at(e);
  if (tool === 'laser') point(p);
  if (!drag) return;
  if (tool === 'pan' && !stage.open) stage.panBy(p.x - drag.b.x, p.y - drag.b.y);
  if (tool === 'pen') for (const c of e.getCoalescedEvents?.() || [e]) drag.pts.push(at(c));
  drag.b = p; drawDrag();
});
ink.addEventListener('pointercancel', () => { drag = null; drawDrag(); });
ink.addEventListener('pointerleave', () => { if (tool === 'laser') hidePointer(); });
ink.addEventListener('pointerup', e => {
  const d = drag; drag = null; drawDrag();
  if (!d || !ex) return;
  const b = at(e); d.pts.push(b);
  if (Math.hypot(b.x - d.a.x, b.y - d.a.y) <= 5 && !(tool === 'pen' && d.pts.length > 8)) { if (stage.open) closeCallouts(true); else if (ex.spotlight) setSpotlight(null); return; }
  if (tool === 'pan' || tool === 'laser' || stage.page !== ex.page) return;
  const s = stage.surface(d.a), k = stage.scaleOf(s), page = ex.page;
  if (tool === 'pen') return addMark({ page, type: 'ink', width: 3.5 / k, pts: d.pts.map(p => stage.toView(p, s)) });
  const u = stage.toView(d.a, s), v = stage.toView(b, s), z = stage.size;
  const x = Math.max(0, Math.min(u.x, v.x)), y = Math.max(0, Math.min(u.y, v.y));
  const rect = { x, y, w: Math.min(z.w, Math.max(u.x, v.x)) - x, h: Math.min(z.h, Math.max(u.y, v.y)) - y };
  if (!(rect.w > 2 && rect.h > 2)) return;
  if (tool === 'callout') addCallout(page, rect);
  else if (tool === 'spotlight') { if (stage.open) closeCallouts(false); setSpotlight({ page, rect }); }
  else addMark({ page, type: tool === 'redact' ? 'redact' : 'hl', rect });
});
ink.addEventListener('wheel', e => {
  e.preventDefault();
  if (!ex || stage.open || tool !== 'pan' && !e.ctrlKey && stage.zoom === 1) return;
  if (e.ctrlKey) stage.setZoom(stage.zoom * Math.exp(-e.deltaY * .0025), at(e)); else stage.panBy(-e.deltaX, -e.deltaY);
}, { passive: false });
function drawDrag() {
  const k = devicePixelRatio, w = Math.round(ink.clientWidth * k), h = Math.round(ink.clientHeight * k);
  if (ink.width !== w || ink.height !== h) { ink.width = w; ink.height = h; }
  ictx.setTransform(k, 0, 0, k, 0, 0); ictx.clearRect(0, 0, w, h);
  if (!drag || tool === 'pan' || tool === 'laser') return;
  if (tool === 'pen') { ictx.strokeStyle = '#ff3b30'; ictx.lineWidth = 3.5; ictx.lineCap = ictx.lineJoin = 'round'; ictx.beginPath(); drag.pts.forEach((p, i) => i ? ictx.lineTo(p.x, p.y) : ictx.moveTo(p.x, p.y)); ictx.stroke(); return; }
  const x = Math.min(drag.a.x, drag.b.x), y = Math.min(drag.a.y, drag.b.y), rw = Math.abs(drag.a.x - drag.b.x), rh = Math.abs(drag.a.y - drag.b.y);
  if (tool === 'highlight' || tool === 'redact') { ictx.fillStyle = tool === 'redact' ? 'rgba(0,0,0,.7)' : 'rgba(255,204,0,.35)'; ictx.fillRect(x, y, rw, rh); }
  ictx.lineWidth = 2; ictx.setLineDash([]); ictx.strokeStyle = 'rgba(0,0,0,.6)'; ictx.strokeRect(x, y, rw, rh); ictx.setLineDash([6, 4]); ictx.strokeStyle = '#ffd60a'; ictx.strokeRect(x, y, rw, rh);
}

// --- Keyboard -----------------------------------------------------------------------------------------
const KEYS = { c: 'tool-callout', h: 'tool-highlight', d: 'tool-pen', r: 'tool-redact', p: 'tool-pan', l: 'tool-laser', s: 'tool-spotlight', b: 'blank', ']': 'next-step', '[': 'prev-step', '.': 'blank',
  arrowleft: 'prev', arrowup: 'prev', pageup: 'prev', arrowright: 'next', arrowdown: 'next', pagedown: 'next', ' ': 'next', home: 'first', end: 'last', escape: 'close-callouts', f3: 'find-next' };
addEventListener('keydown', e => {
  if (e.ctrlKey || e.metaKey || e.altKey || $('#dlg').open) return;
  const k = e.key.toLowerCase();
  if (typing()) { if (k === 'escape') document.activeElement.blur(); return; }
  if (k === 'enter' && ex?.hit >= 0) { e.preventDefault(); if (!e.repeat) run('callout-match'); return; }
  if (!KEYS[k]) return;
  e.preventDefault();
  if (e.repeat && !/arrow|page/.test(k)) return;
  run(KEYS[k]);
});
$('#search').addEventListener('keydown', e => { if (e.key === 'Enter') { e.preventDefault(); const q = e.target.value; e.target.blur(); find(q); } });
document.querySelectorAll('[data-cmd]').forEach(b => b.onclick = () => { b.blur(); run(b.dataset.cmd); });
document.querySelectorAll('[data-tool]').forEach(b => b.onclick = () => { b.blur(); setTool(b.dataset.tool); });

// --- Files dropped, window resized, start ---------------------------------------------------------------
addEventListener('dragover', e => e.preventDefault());
addEventListener('drop', e => { e.preventDefault(); openAll([...e.dataTransfer.files].map(f => api.pathForFile(f)).filter(Boolean)); });
let rt; new ResizeObserver(() => { clearTimeout(rt); stage.place(); rt = setTimeout(() => { stage.resized(); drawDrag(); }, 120); }).observe($('#stagewrap'));
addEventListener('unhandledrejection', e => console.error('unhandled', e.reason));

window.__test = { stage, exhibits, get ex() { return ex; }, get jury() { return jury; }, run, find, redactText, openPath, markedCopy, flattenedCopy, setInfo, go };
(async () => {
  settings = { ...settings, ...await api.invoke('settings-get') };
  setTool('callout');
  openAll(await api.invoke('ready'));
})();
