'use strict';
// Drives the real app with synthetic exhibits only. Run: npm test   (output in test-results/)
const { app, BrowserWindow } = require('electron');
const fs = require('fs'), path = require('path'), os = require('os');
process.env.EXHIBIT_TEST = '1';
const OUT = path.join(__dirname, '..', 'test-results'); fs.mkdirSync(OUT, { recursive: true });
process.env.EXHIBIT_TEST_SAVE = OUT;
app.setPath('userData', fs.mkdtempSync(path.join(os.tmpdir(), 'exhibit-test-')));
const { PDFDocument, StandardFonts, degrees, rgb } = require('pdf-lib');
const wait = ms => new Promise(r => setTimeout(r, ms));
let pass = 0, fail = 0;
const check = (n, ok, extra = '') => { ok ? pass++ : fail++; console.log((ok ? 'PASS ' : 'FAIL ') + n + (ok ? '' : '  ' + JSON.stringify(extra))); };
const near = (a, b, t = 1) => Math.abs(a - b) <= t;

async function sample() {
  const d = await PDFDocument.create(), f = await d.embedFont(StandardFonts.TimesRoman);
  for (let n = 1; n <= 3; n++) {
    const p = d.addPage([612, 792]);
    p.drawText(`EXHIBIT ${n} - PAGE ${n}`, { x: 60, y: 700, size: 24, font: f });
    p.drawText('The witness William Illinois stated the light was RED at 10:42 p.m.', { x: 60, y: 500, size: 16, font: f });
    p.drawText('MMMMWWWW Illinois iiiiiiiiii Mary-Ann', { x: 60, y: 470, size: 16, font: f });
    p.drawRectangle({ x: 20, y: 20, width: 572, height: 752, borderColor: rgb(1, 0, 0), borderWidth: 1 });
    if (n === 2) p.setRotation(degrees(90));
    if (n === 3) p.setCropBox(40, 100, 500, 650);
  }
  fs.writeFileSync(path.join(OUT, 'sample.pdf'), await d.save());
}

app.whenReady().then(async () => {
  await sample();
  await wait(1500);
  const win = BrowserWindow.getAllWindows()[0], wc = win.webContents;
  wc.on('console-message', e => { if (e.level === 'error' || e.level === 'warning') console.log('[console]', e.message); });
  win.setSize(1280, 860);
  const js = s => wc.executeJavaScript(`(async()=>{const T=window.__test;${s}})()`);
  const shot = async (n, w = win) => fs.writeFileSync(path.join(OUT, n + '.png'), (await w.webContents.capturePage()).toPNG());
  const key = async k => { wc.sendInputEvent({ type: 'keyDown', keyCode: k }); wc.sendInputEvent({ type: 'char', keyCode: k }); wc.sendInputEvent({ type: 'keyUp', keyCode: k }); await wait(60); };
  let org;
  const m = (type, x, y, o = {}) => wc.sendInputEvent({ type, x: Math.round(org.x + x), y: Math.round(org.y + y), button: 'left', clickCount: 1, ...o });
  const drag = async (a, b, settle = 900) => {
    m('mouseMove', ...a); m('mouseDown', ...a);
    for (let i = 1; i <= 8; i++) { m('mouseMove', a[0] + (b[0] - a[0]) * i / 8, a[1] + (b[1] - a[1]) * i / 8, { modifiers: ['leftButtonDown'] }); await wait(12); }
    m('mouseUp', ...b); await wait(settle);
  };
  const V = async r => js(`const f=T.stage.frame();return [${r.map((v, i) => `f.${i % 2 ? 'y' : 'x'}+${v}*f.k`)}]`);
  try {
    await wait(500);
    const pdf = path.join(OUT, 'sample.pdf');
    await js(`await T.openPath(${JSON.stringify(pdf)})`); await wait(700);
    org = await js('const r=document.querySelector("#ink").getBoundingClientRect();return {x:r.left,y:r.top}');
    check('opens a PDF', await js('return T.ex.count') === 3);
    await shot('1-page');

    // Callouts
    let r = await V([55, 275, 560, 300]);
    m('mouseMove', r[0], r[1]);
    await drag([r[0], r[1]], [r[2], r[3]], 200); await shot('2-opening'); await wait(900);
    let c = await js('return T.ex.callouts.map(c=>c.rect)');
    check('drag makes a callout where it was drawn', c.length === 1 && near(c[0].x, 55, 1.5) && near(c[0].y, 275, 1.5) && near(c[0].w, 505, 2.5), c);
    check('callout is redrawn sharp', await js('return T.stage.items[0].sharp===true'));
    check('page shrinks to 90% and dims', await js('return getComputedStyle(T.stage.back).transform.includes("0.9")&&getComputedStyle(T.stage.dim).opacity==="0.6"'));
    await shot('3-callout');
    const px = async (x, y) => { const im = await wc.capturePage({ x: Math.round(org.x + x), y: Math.round(org.y + y), width: 2, height: 2 }); return [...im.toBitmap().slice(0, 3)]; };
    const t0 = await js('return T.stage.items[0].target');
    const [pIn, pOut] = [await px(t0.x + 4, t0.y + 4), await px(8, 8)];
    check('what is on screen: white callout over a black surround', pIn.every(v => v > 230) && pOut.every(v => v < 30), [pIn, pOut]);
    const b = await js('const f=T.stage.frame(),s=T.stage,q=s.scaled({x:f.x+55*f.k,y:f.y+80*f.k,w:260*f.k,h:20*f.k});return [q.x,q.y,q.x+q.w,q.y+q.h]');
    await drag([b[0], b[1]], [b[2], b[3]], 1300);
    c = await js('return T.ex.callouts.map(c=>c.rect)');
    check('second callout, drawn on the dimmed page, lands correctly', c.length === 2 && near(c[1].x, 55, 2) && near(c[1].y, 80, 2), c);
    await shot('4-two-callouts');
    // Marks through a callout
    await key('h');
    const t = await js('const i=T.stage.items[1];return i.target');
    await drag([t.x + t.w * .25, t.y + t.h * .25], [t.x + t.w * .75, t.y + t.h * .75]);
    let mk = await js('return T.ex.marks');
    check('highlight on a callout maps to the page', mk.length === 1 && near(mk[0].rect.x, c[1].x + c[1].w * .25, 2) && near(mk[0].rect.w, c[1].w * .5, 2), mk);
    await key('d'); await drag([t.x + 10, t.y + 10], [t.x + t.w - 10, t.y + t.h - 10]);
    check('drawing on a callout', await js('return T.ex.marks[1]?.type') === 'ink');
    await shot('5-marks');
    await key('Escape'); await wait(150); await shot('6-closing'); await wait(600);
    check('Esc closes callouts', await js('return !T.stage.open&&T.ex.callouts.length===0&&!T.stage.layer.children.length'));
    await js('T.run("undo")'); check('undo', await js('return T.ex.marks.length') === 1);
    await key('c'); await drag([r[0], r[1]], [r[2], r[3]]); m('mouseDown', 30, 30); m('mouseUp', 30, 30); await wait(700);
    check('a click closes callouts', await js('return !T.stage.open'));

    // Jury
    await js('T.run("jury")'); await wait(1800);
    const jw = BrowserWindow.getAllWindows().find(w => w !== win);
    if(!await js('return !!T.jury')) console.log(BrowserWindow.getAllWindows().map(w=>w.webContents.getURL()), jw&&await jw.webContents.executeJavaScript('[!!window.opener, typeof (window.opener||{}).juryReady, document.readyState, document.body.outerHTML.slice(0,200)]'), await js('return [typeof window.juryReady]'));
    check('jury display opens', !!jw && await js('return !!T.jury'));
    check('exhibit not admitted is held back and never drawn', await js('return T.jury.held&&T.jury.mainCover.style.display==="block"&&T.jury.main.ex===null'));
    await js('T.run("toggle-admitted")'); await wait(900);
    check('admitting it shows it', await js('return T.jury.mainCover.style.display==="none"&&T.jury.main.page===0'));
    await drag([r[0], r[1]], [r[2], r[3]], 1300);
    check('jury sees the callout', await js('return T.jury.main.items.length===1&&T.jury.main.items[0].sharp===true'));
    await js('T.setInfo(T.ex,{label:"State’s Ex. 12"})'); await wait(300);
    await shot('7-jury', jw);
    await key('b'); check('B blanks the jury', await js('return T.jury.blank')); await key('b');
    await key('l'); m('mouseMove', r[0] + 60, r[1] + 5); await wait(100);
    check('laser shows on both screens', await js('return T.stage.pointer.style.display==="block"&&T.jury.main.pointer.style.display==="block"'));
    await key('Right'); await wait(1200);
    check('next page closes callouts and the jury follows', await js('return T.ex.page===1&&!T.stage.open&&T.jury.main.page===1&&!T.jury.main.open'));
    // Rotated page
    await key('c'); r = await V([300, 80, 520, 200]); await drag([r[0], r[1]], [r[2], r[3]], 1300);
    await shot('8-rotated-callout');
    await js('T.run("save-step")'); await wait(200);
    const st = await js('return T.ex.info.steps');
    check('saved step uses the PDF coordinates (Mac compatible)', st.length === 1 && st[0].boxes[0].page === 1 && near(st[0].boxes[0].x, 80, 2) && near(st[0].boxes[0].y, 300, 2), st);
    await key('Escape'); await wait(600); await key('Home'); await wait(700);
    await js('await T.run("prev-step");await T.run("next-step")'); await js('T.ex.step=-1;await T.run("next-step")'); await wait(900);
    c = await js('return T.ex.callouts.map(c=>c.rect)');
    check('saved step comes back on its page', await js('return T.ex.page') === 1 && c.length === 1 && near(c[0].x, 300, 2) && near(c[0].w, 220, 2), c);
    await js('T.run("close-callouts")'); await wait(600);
    // Side by side
    await js('T.run("pin")'); await wait(700); await key('End'); await wait(900);
    check('side by side pins a page', await js('return T.jury.left.page===1&&T.jury.main.page===2'));
    await shot('9-side-by-side', jw); await js('T.run("pin")'); await wait(400);
    // Spotlight
    await key('s'); r = await V([50, 200, 400, 240]); await drag([r[0], r[1]], [r[2], r[3]], 300);
    check('spotlight on both screens', await js('return T.stage.spot.style.display==="block"&&T.jury.main.spot.style.display==="block"'));
    await shot('10-spotlight'); m('mouseDown', 20, 20); m('mouseUp', 20, 20); await wait(100);
    // Mid-presentation: un-admitting pulls it off at once
    await js('T.run("toggle-admitted")'); check('un-admitting covers the jury screen at once', await js('return T.jury.mainCover.style.display==="block"'));
    await js('T.run("toggle-admitted")'); await wait(700);

    // Find, with letter-exact boxes on every page type
    const n = await js('return await T.find("ILLINOIS")');
    check('find, any capitalization, all pages', n === 6, n);
    const hits = await js('return T.ex.hits');
    const d = await PDFDocument.create(), f = await d.embedFont(StandardFonts.TimesRoman);
    const x0 = 60 + [...'The witness William '].reduce((n, ch) => n + f.widthOfTextAtSize(ch, 16), 0), w = f.widthOfTextAtSize('Illinois', 16);
    check('letter-exact position', near(hits[0].rects[0].x, x0, 1) && near(hits[0].rects[0].w, w, 1.5), [hits[0], x0, w]);
    check('letter-exact on the rotated page', near(hits[2].rects[0].y, x0, 1) && near(hits[2].rects[0].h, w, 1.5), hits[2]);
    check('letter-exact on the cropped page', near(hits[4].rects[0].x, x0 - 40, 1), hits[4]);
    await key('Enter'); await wait(1200);
    c = await js('return T.ex.callouts.map(c=>c.rect)');
    check('Enter makes a callout around the whole line', c.length === 1 && c[0].w > 400, c);
    await shot('11-find-callout');
    await js('T.run("close-callouts")'); await wait(600);
    const red = await js('return await T.redactText("Illinois")'); await wait(300);
    check('redact every occurrence', red.n === 6, red);
    await shot('12-redacted'); await shot('12-redacted-jury', jw);

    // Saving
    await js('await T.run("save-flat")'); await js('document.querySelector("#dlg").open');
    const flat = path.join(OUT, 'sample (flattened).pdf');
    check('flattened copy saved', fs.existsSync(flat) && (await PDFDocument.load(fs.readFileSync(flat))).getPageCount() === 3);
    js('T.run("save-marked")'); await wait(500);
    check('warns before saving removable redactions', await js('return document.querySelector("#dlg").open'));
    await js('[...document.querySelectorAll("#dlg button")].find(b=>b.textContent.includes("Anyway")).click()'); await wait(1200);
    const marked = path.join(OUT, 'sample (marked).pdf');
    const md = await PDFDocument.load(fs.readFileSync(marked));
    check('marked copy has the annotations', md.getPages().reduce((s, p) => s + (p.node.Annots()?.size() || 0), 0) === 7);
    // Photos
    for (const ph of ['photo.jpg', 'photo.heic', 'photo.tiff', 'rotated.jpg']) {
      const q = path.join(OUT, ph); if (!fs.existsSync(q)) { console.log('SKIP ' + ph); continue; }
      const before = await js('return T.exhibits.length');
      await js(`await T.openPath(${JSON.stringify(q)})`); await wait(600);
      const s = await js('return {n:T.exhibits.length,name:T.ex.name,s:await T.ex.pageSize(0),held:T.jury.held}');
      check('opens ' + ph + ' upright, held from the jury', s.n === before + 1 && s.name === ph && s.held && (ph === 'rotated.jpg' ? s.s.h > s.s.w : s.s.w > s.s.h), s);
    }
    const locked = path.join(OUT, 'locked.pdf');
    if (fs.existsSync(locked)) {
      js(`T.openPath(${JSON.stringify(locked)})`); await wait(700);
      const pw = async v => { await js(`document.querySelector("#dlg input").value=${JSON.stringify(v)};document.querySelector("#dlg .main").click()`); await wait(900); };
      await pw('wrong'); check('wrong password asks again', await js('return document.querySelector("#dlg").open'));
      await pw('test'); check('password opens it', await js('return T.ex.name') === 'locked.pdf');
    } else console.log('SKIP locked.pdf');
    await js('T.run("list");T.run("thumbs")'); await wait(900); await shot('13-list-and-thumbs');
    // Fast tab switching must never uncover a held exhibit
    await js('T.run("next-tab");T.run("next-tab");T.run("prev-tab")'); await wait(1200);
    check('after fast tab switching the jury matches the admitted state', await js('const e=T.ex;return e.mayShow?T.jury.main.ex===e:(T.jury.main.ex===null&&T.jury.mainCover.style.display==="block")'));
    await js('T.run("jury")'); await wait(600); check('jury display closes', await js('return !T.jury'));
  } catch (e) { fail++; console.log('FAIL crashed: ' + e.stack); }
  console.log(`${fail ? 'FAILED' : 'ALL PASSED'}: ${pass} passed, ${fail} failed`);
  app.exit(fail ? 1 : 0);
});
require(process.env.EXHIBIT_APP || '../src/main.js');
