// Finds text with the exact position of every letter, by following the page's own text-drawing
// instructions. Redaction boxes depend on this, so positions are never guessed from averages.
import { OPS, Util } from '../../node_modules/pdfjs-dist/build/pdf.min.mjs';

const clean = s => s.normalize('NFKC').toLowerCase().replace(/[‘’ʼ]/g, "'").replace(/[“”]/g, '"').replace(/[‐-―−]/g, '-')
  .replace(/[­​-‍﻿]/g, '').replace(/\s+/g, ' ');

async function glyphs(page) {
  const vp = page.getViewport({ scale: 1 });
  const ops = await page.getOperatorList();
  const font = name => new Promise(ok => { const t = setTimeout(() => ok(null), 4000); page.commonObjs.get(name, f => { clearTimeout(t); ok(f); }); });
  const init = () => ({ ctm: vp.transform, fs: 0, dir: 1, cs: 0, ws: 0, hs: 1, lead: 0, rise: 0, font: null, tm: [1, 0, 0, 1, 0, 0], x: 0, y: 0, lx: 0, ly: 0 });
  let s = init(), stack = [];
  const out = [];
  const save = () => stack.push({ ...s }), restore = () => { if (stack.length) s = stack.pop(); };
  const move = (x, y) => { s.x = s.lx += x; s.y = s.ly += y; };
  const show = list => {
    const f = s.font || {}, fm = (f.fontMatrix && f.fontMatrix[0]) || .001, hs = s.hs * s.dir;
    const asc = f.ascent > .5 && f.ascent < 1.3 ? f.ascent : .95, desc = f.descent < 0 && f.descent > -.5 ? f.descent : -.25;
    const m = Util.transform(s.ctm, s.tm);
    let x = 0;
    for (const g of list) {
      if (typeof g === 'number') { x += (f.vertical ? 1 : -1) * g * s.fs / 1000; continue; }
      if (!g) continue;
      let w = g.width * s.fs * fm, x0, y0, step;
      const sp = (g.isSpace ? s.ws : 0) + s.cs;
      if (f.vertical && g.vmetric) {
        x0 = s.x - g.vmetric[1] * s.fs * fm; y0 = s.y + s.rise - (x + g.vmetric[2] * s.fs * fm);
        step = -g.vmetric[0] * s.fs * fm - sp * s.dir;
      } else { x0 = s.x + x * hs; y0 = s.y + s.rise; step = w + sp * s.dir; }
      const b = [Infinity, Infinity, -Infinity, -Infinity];
      for (const X of [x0, x0 + w * (f.vertical ? 1 : hs)]) for (const Y of [y0 + s.dir * desc * s.fs, y0 + s.dir * asc * s.fs]) {
        const px = m[0] * X + m[2] * Y + m[4], py = m[1] * X + m[3] * Y + m[5];
        b[0] = Math.min(b[0], px); b[1] = Math.min(b[1], py); b[2] = Math.max(b[2], px); b[3] = Math.max(b[3], py);
      }
      out.push({ ch: g.unicode || '', x: b[0], y: b[1], w: b[2] - b[0], h: b[3] - b[1] });
      x += step;
    }
    if (f.vertical) s.y -= x; else s.x += x * hs;
  };
  for (let i = 0; i < ops.fnArray.length; i++) {
    const a = ops.argsArray[i] || [];
    switch (ops.fnArray[i]) {
      case OPS.save: case OPS.beginGroup: save(); break;
      case OPS.restore: case OPS.endGroup: case OPS.paintFormXObjectEnd: restore(); break;
      case OPS.transform: s.ctm = Util.transform(s.ctm, a); break;
      case OPS.paintFormXObjectBegin: save(); if (a[0]) s.ctm = Util.transform(s.ctm, a[0]); break;
      case OPS.beginAnnotation: s = init(); stack = []; if (a[2]) s.ctm = Util.transform(s.ctm, a[2]); if (a[3]) s.ctm = Util.transform(s.ctm, a[3]); break;
      case OPS.endAnnotation: s = init(); stack = []; break;
      case OPS.beginText: s.tm = [1, 0, 0, 1, 0, 0]; s.x = s.lx = s.y = s.ly = 0; break;
      case OPS.setCharSpacing: s.cs = a[0]; break;
      case OPS.setWordSpacing: s.ws = a[0]; break;
      case OPS.setHScale: s.hs = a[0] / 100; break;
      case OPS.setLeading: s.lead = -a[0]; break;
      case OPS.setTextRise: s.rise = a[0]; break;
      case OPS.setFont: s.font = await font(a[0]); s.dir = a[1] < 0 ? -1 : 1; s.fs = Math.abs(a[1]); break;
      case OPS.moveText: move(a[0], a[1]); break;
      case OPS.setLeadingMoveText: s.lead = a[1]; move(a[0], a[1]); break;
      case OPS.setTextMatrix: s.tm = a.length === 6 ? [...a] : [...a[0]]; s.x = s.lx = s.y = s.ly = 0; break;
      case OPS.nextLine: move(0, s.lead); break;
      case OPS.showText: case OPS.showSpacedText: show(a[0]); break;
      case OPS.nextLineShowText: move(0, s.lead); show(a[0]); break;
      case OPS.nextLineSetSpacingShowText: s.ws = a[0]; s.cs = a[1]; move(0, s.lead); show(a[2]); break;
      case OPS.setGState: for (const [k, v] of a[0] || []) if (k === 'Font') { s.font = await font(v[0]); s.dir = v[1] < 0 ? -1 : 1; s.fs = Math.abs(v[1]); } break;
    }
  }
  return out;
}

/** Cautious stand-in when letters can't be located: every letter gets the box of its whole text run. */
async function runs(page) {
  const vp = page.getViewport({ scale: 1 }), tc = await page.getTextContent(), out = [];
  for (const it of tc.items) {
    if (!it.str) continue;
    const m = Util.transform(vp.transform, it.transform), k = Math.hypot(it.transform[0], it.transform[1]) || 1;
    const pts = [[0, -.25 * it.height / k], [it.width / k, -.25 * it.height / k], [0, it.height / k], [it.width / k, it.height / k]].map(([x, y]) => [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]]);
    const xs = pts.map(p => p[0]), ys = pts.map(p => p[1]);
    const b = { x: Math.min(...xs), y: Math.min(...ys), w: Math.max(...xs) - Math.min(...xs), h: Math.max(...ys) - Math.min(...ys) };
    for (const ch of it.str) out.push({ ch, ...b });
  }
  return { out, chars: tc.items.reduce((n, i) => n + (i.str || '').replace(/\s/g, '').length, 0) };
}

async function pageIndex(page) {
  let g = [];
  try { g = await glyphs(page); } catch (e) { console.warn('glyph positions unavailable', e); }
  const r = await runs(page);
  let approx = false;
  if (g.reduce((n, x) => n + x.ch.replace(/\s/g, '').length, 0) < r.chars * .95) { g = r.out; approx = true; }
  let text = '', map = [], prev = null;
  const put = (c, i) => { for (const ch of c) { if (ch === ' ' && text.endsWith(' ')) continue; text += ch; for (let n = 0; n < ch.length; n++) map.push(i); } };
  g.forEach((x, i) => {
    if (prev && !approx) {
      const tall = Math.max(prev.h, x.h, .1), wide = Math.max(prev.w, x.w, .1);
      const gapX = Math.max(x.x - (prev.x + prev.w), prev.x - (x.x + x.w)), gapY = Math.max(x.y - (prev.y + prev.h), prev.y - (x.y + x.h));
      const dy = Math.abs((x.y + x.h / 2) - (prev.y + prev.h / 2)), dx = Math.abs((x.x + x.w / 2) - (prev.x + prev.w / 2));
      const sideways = dy > dx;       // text running up or down the page
      if (sideways ? gapY > wide * .15 || gapX > 0 : gapX > tall * .12 || dy > tall * .5 || x.x < prev.x - tall * .5) put(' ', -1);
    } else if (prev && approx && (prev.x !== x.x || prev.y !== x.y)) {
      if (Math.abs(prev.y - x.y) > x.h * .5 || x.x - (prev.x + prev.w) > x.h * .12) put(' ', -1);
    }
    put(clean(x.ch), i);
    prev = x;
  });
  return { text, map, g, approx };
}

export function indexPage(ex, n) {
  ex.textIndex ||= [];
  return ex.textIndex[n] ||= ex.getPage(n).then(pageIndex);
}

/** Rectangles (one per line) covering glyphs. */
function lines(gs) {
  gs = gs.filter(g => g.w > 0 && g.h > 0);
  const mid = g => [g.x + g.w / 2, g.y + g.h / 2], [a, b] = gs.map(mid);
  const sideways = a && b && Math.abs(a[1] - b[1]) > Math.abs(a[0] - b[0]) && Math.abs(a[0] - b[0]) < gs[0].w * .5;
  const out = [];
  for (const g of gs) {
    const l = out.at(-1);
    if (l && sideways ? Math.abs(mid(g)[0] - mid(l)[0]) < Math.max(g.w, l.w) * .5 : l && Math.abs((g.y + g.h / 2) - (l.y + l.h / 2)) < Math.max(g.h, l.h) * .5) {
      const x = Math.min(l.x, g.x), y = Math.min(l.y, g.y);
      Object.assign(l, { w: Math.max(l.x + l.w, g.x + g.w) - x, h: Math.max(l.y + l.h, g.y + g.h) - y, x, y });
    } else out.push({ x: g.x, y: g.y, w: g.w, h: g.h });
  }
  return out;
}

/** Every match of `query` (any capitalization). Reports pages with no text at all, e.g. scans. */
export async function search(ex, query) {
  const q = clean(query).trim(), hits = [];
  let blank = 0;
  if (q) for (let n = 0; n < ex.count; n++) {
    const ix = await indexPage(ex, n);
    if (!ix.text.trim()) blank++;
    for (let i = ix.text.indexOf(q); i >= 0; i = ix.text.indexOf(q, i + q.length)) {
      const ids = [...new Set(ix.map.slice(i, i + q.length))].filter(k => k >= 0);
      const rects = lines(ids.map(k => ix.g[k]));
      if (rects.length) hits.push({ page: n, rects, approx: ix.approx });
    }
  }
  return { hits, blank };
}

/** The whole line a match sits on. */
export async function lineAround(ex, hit) {
  const ix = await indexPage(ex, hit.page), m = hit.rects[0], cy = m.y + m.h / 2;
  let r = { ...m };
  const row = ix.g.filter(g => g.w > 0 && g.h > 0 && g.ch.trim() && Math.abs(g.y + g.h / 2 - cy) < Math.max(m.h, g.h) * .5);
  for (let grew = true; grew;) {
    grew = false;
    for (const g of row) {
      if (g.x > r.x + r.w + m.h * 3 || g.x + g.w < r.x - m.h * 3) continue;   // stop at a column gap
      const x = Math.min(r.x, g.x), y = Math.min(r.y, g.y), w = Math.max(r.x + r.w, g.x + g.w) - x, h = Math.max(r.y + r.h, g.y + g.h) - y;
      if (w > r.w || h > r.h) { r = { x, y, w, h }; grew = true; }
    }
  }
  return r;
}
