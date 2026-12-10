// A page plus its callouts. Used on the presenter's screen and on the jury's.
// Coordinates: "view" = the page as displayed (after rotation), in points, origin top left, y down.
// "stage" = CSS pixels inside the stage element. Callouts, marks and the pointer are kept in view space,
// so each screen draws them at its own size.
export const BACK = 0.9, DIM = 0.6;
const OPEN = 'cubic-bezier(.2,.85,.25,1)', MOVE = 'cubic-bezier(.4,0,.2,1)';
const MAX_PIXELS = 24e6;

const fit = (s, r) => { const k = Math.min(r.w / s.w, r.h / s.h), w = s.w * k, h = s.h * k; return { x: r.x + (r.w - w) / 2, y: r.y + (r.h - h) / 2, w, h }; };
export const contains = (r, p) => p.x >= r.x && p.y >= r.y && p.x <= r.x + r.w && p.y <= r.y + r.h;

/** One callout fills the screen; two go side by side or stacked, whichever lets both be larger. */
export function layout(sizes, W, H) {
  const a = { x: W * .05, y: H * .06, w: W * .9, h: H * .88 };
  if (sizes.length < 2) return sizes.map(s => fit(s, a));
  const gap = Math.max(16, W * .02), hw = (a.w - gap) / 2, hh = (a.h - gap) / 2;
  const side = [fit(sizes[0], { ...a, w: hw }), fit(sizes[1], { ...a, x: a.x + hw + gap, w: hw })];
  const stack = [fit(sizes[0], { ...a, h: hh }), fit(sizes[1], { ...a, y: a.y + hh + gap, h: hh })];
  const score = r => Math.min(r[0].w * r[0].h, r[1].w * r[1].h);
  return score(side) >= score(stack) ? side : stack;
}

/** Marks for one page, drawn in view space: `s` pixels per point, with (ox, oy) at the canvas origin. */
export function drawMarks(ctx, marks, page, s, ox = 0, oy = 0) {
  ctx.save();
  ctx.setTransform(s, 0, 0, s, -ox * s, -oy * s);
  for (const pass of ['hl', 'ink', 'redact']) for (const m of marks) {   // redactions last: nothing shows over them
    if (m.page !== page || m.type !== pass) continue;
    if (pass === 'ink') {
      ctx.strokeStyle = '#ff3b30'; ctx.lineWidth = m.width; ctx.lineCap = ctx.lineJoin = 'round';
      ctx.beginPath(); m.pts.forEach((p, i) => i ? ctx.lineTo(p.x, p.y) : ctx.moveTo(p.x, p.y)); ctx.stroke();
    } else {
      ctx.globalCompositeOperation = pass === 'hl' ? 'multiply' : 'source-over';
      ctx.fillStyle = pass === 'hl' ? '#ffe96b' : '#000';
      ctx.fillRect(m.rect.x, m.rect.y, m.rect.w, m.rect.h);
      ctx.globalCompositeOperation = 'source-over';
    }
  }
  ctx.restore();
}

/** Renders part of a page (view-space rect) from the PDF itself into a new canvas, without marks. */
export async function renderRegion(ex, page, rect, pxW, pxH) {
  const k = Math.min(1, Math.sqrt(MAX_PIXELS / (pxW * pxH)));
  const c = document.createElement('canvas');
  c.width = Math.max(1, Math.round(pxW * k)); c.height = Math.max(1, Math.round(pxH * k));
  const s = c.width / rect.w;
  const p = await ex.getPage(page);
  await p.render({ canvas: c, viewport: p.getViewport({ scale: s, offsetX: -rect.x * s, offsetY: -rect.y * s }), background: '#fff' }).promise;
  return c;
}

export class Stage {
  constructor(parent) {
    const d = this.doc = parent.ownerDocument;
    this.win = d.defaultView;
    const el = (cls, to) => { const e = d.createElement('div'); e.className = cls; to.appendChild(e); return e; };
    this.el = el('stage', parent);
    this.back = el('back', this.el);
    this.canvas = d.createElement('canvas'); this.back.appendChild(this.canvas);
    this.findLayer = el('', this.back);
    this.dim = el('dim', this.el);
    this.spot = el('spot', this.el);
    this.layer = el('', this.el);
    this.stamp = el('stamp', this.el);
    this.pointer = el('pointer', this.el);
    this.ex = null; this.page = -1; this.base = null; this.size = null;
    this.zoom = 1; this.pan = { x: 0, y: 0 };
    this.items = []; this.closing = []; this.cache = []; this.tok = 0; this.spotlight = null; this.find = [];
    this.canvas.style.display = 'none';
  }
  get W() { return this.el.clientWidth; }
  get H() { return this.el.clientHeight; }
  get dpr() { return this.win.devicePixelRatio || 1; }
  get open() { return this.items.length > 0; }

  // --- Page -----------------------------------------------------------------------------------
  clear() {
    this.tok++; this.drop(); this.ex = null; this.page = -1; this.base = null; this.cache = [];
    this.canvas.style.display = 'none'; this.spotlight = null; this.find = []; this.place(); this.hidePointer();
  }

  /** Shows a page. Resolves true once it is on screen, false if something newer replaced it. */
  async show(ex, page) {
    const t = ++this.tok;
    const size = await ex.pageSize(page);
    const base = await this.pageBase(ex, page, size, 1);
    if (t !== this.tok) return false;
    const moved = this.ex !== ex || this.page !== page;
    if (this.ex !== ex) this.zoom = 1;
    if (moved) { this.drop(); this.pan = { x: 0, y: 0 }; this.hidePointer(); this.find = []; }
    Object.assign(this, { ex, page, size, base });
    this.compose();
    if (this.zoom > 1) this.sharpen();
    if (page + 1 < ex.count) ex.pageSize(page + 1).then(s => { if (t === this.tok) return this.pageBase(ex, page + 1, s, 1); }).catch(() => {});
    return true;
  }

  pageBase(ex, page, size, zoom) {
    const k = Math.min(this.W / size.w, this.H / size.h) * zoom * this.dpr;
    const key = page + '@' + k.toFixed(3);
    let hit = this.cache.find(c => c.ex === ex && c.key === key);
    if (!hit) {
      hit = { ex, key, p: renderRegion(ex, page, { x: 0, y: 0, ...size }, size.w * k, size.h * k) };
      hit.p.catch(() => { this.cache = this.cache.filter(c => c !== hit); });
      this.cache.push(hit);
      if (this.cache.length > 4) this.cache.shift();
    }
    return hit.p;
  }

  /** Redraws the visible page (page + marks, together, so a redaction never flickers). */
  compose() {
    if (!this.base) return;
    const c = this.canvas, ctx = (c.width = this.base.width, c.height = this.base.height, c.getContext('2d'));
    ctx.drawImage(this.base, 0, 0);
    drawMarks(ctx, this.ex.marks, this.page, c.width / this.size.w);
    c.style.display = '';
    this.place();
  }

  /** Where the page sits: stage px of its top left, and px per point. */
  frame() {
    const k = Math.min(this.W / this.size.w, this.H / this.size.h) * this.zoom, w = this.size.w * k, h = this.size.h * k;
    const lim = (pan, full, room) => full <= room ? (room - full) / 2 : Math.min(0, Math.max(room - full, (room - full) / 2 + pan));
    return { x: lim(this.pan.x, w, this.W), y: lim(this.pan.y, h, this.H), k, w, h };
  }
  toStage(r) { const f = this.frame(); return { x: f.x + r.x * f.k, y: f.y + r.y * f.k, w: r.w * f.k, h: r.h * f.k }; }

  place() {
    this.findLayer.replaceChildren();
    if (!this.size || !this.base) { this.spot.style.display = 'none'; this.placeStamp(); return; }
    const f = this.frame();
    Object.assign(this.canvas.style, { left: f.x + 'px', top: f.y + 'px', width: f.w + 'px', height: f.h + 'px' });
    for (const r of this.find) { const b = this.doc.createElement('div'); b.className = 'findbox'; setBox(b, this.toStage(r)); this.findLayer.appendChild(b); }
    const s = this.spotlight;
    if (s && s.page === this.page && !this.open) { setBox(this.spot, this.toStage(s.rect)); this.spot.style.display = 'block'; } else this.spot.style.display = 'none';
    this.placeStamp();
  }
  placeStamp() {
    const s = this.stamp, f = Math.max(13, Math.min(this.W, this.H) * .028);
    s.style.display = s.textContent ? 'block' : 'none';
    Object.assign(s.style, { fontSize: f + 'px', right: f * .8 + 'px', bottom: f * .8 + 'px', padding: `0 ${f * .6}px`, lineHeight: f * 1.55 + 'px' });
  }
  setStamp(t) { this.stamp.textContent = t || ''; this.placeStamp(); }
  setSpotlight(s) { this.spotlight = s; this.place(); }
  setFind(rects) { this.find = rects; this.place(); }

  async sharpen() {
    const { ex, page, zoom, tok } = this;
    const b = await this.pageBase(ex, page, this.size, zoom);
    if (ex === this.ex && page === this.page && zoom === this.zoom && tok === this.tok) { this.base = b; this.compose(); }
  }
  setZoom(z, at) {
    if (!this.size) return;
    z = Math.min(8, Math.max(1, z));
    const p = at || { x: this.W / 2, y: this.H / 2 }, a = this.frame(), v = { x: (p.x - a.x) / a.k, y: (p.y - a.y) / a.k };
    this.zoom = z;
    const k = Math.min(this.W / this.size.w, this.H / this.size.h) * z;
    this.pan = { x: p.x - v.x * k - (this.W - this.size.w * k) / 2, y: p.y - v.y * k - (this.H - this.size.h * k) / 2 };
    this.clampPan(); this.place();
    clearTimeout(this.zt); this.zt = setTimeout(() => this.base && this.sharpen(), 150);
  }
  panBy(dx, dy) { this.pan.x += dx; this.pan.y += dy; this.clampPan(); this.place(); }
  clampPan() {
    if (!this.size) return;
    const f = this.frame();
    this.pan = { x: f.w > this.W ? f.x - (this.W - f.w) / 2 : 0, y: f.h > this.H ? f.y - (this.H - f.h) / 2 : 0 };
  }

  /** The window changed size. */
  async resized() {
    if (!this.ex || this.page < 0) { this.place(); return; }
    this.place();
    const specs = this.items.map(i => i.spec);
    if (await this.show(this.ex, this.page) && specs.length && this.open) this.setCallouts(this.items.map(i => i.spec), false, true);
  }

  // --- Callouts ---------------------------------------------------------------------------------
  scaled(r) { const cx = this.W / 2, cy = this.H / 2; return { x: cx + (r.x - cx) * BACK, y: cy + (r.y - cy) * BACK, w: r.w * BACK, h: r.h * BACK }; }

  setCallouts(specs, animated, relayout = false) {
    if (!specs.length) return this.dismiss(animated);
    if (!this.base) return;
    this.closing.forEach(e => e.remove()); this.closing = [];
    const wasOpen = this.open;
    const targets = layout(specs.map(s => s.rect), this.W, this.H);
    const old = this.items;
    old.filter(i => !specs.includes(i.spec)).forEach(i => { i.dead = true; i.el.remove(); i.outline.remove(); });
    this.items = specs.map((spec, n) => {
      const t = targets[n], src = this.toStage(spec.rect);
      let it = old.find(i => i.spec === spec);
      const from = it ? it.target : wasOpen ? this.scaled(src) : src;
      const same = it && Math.abs(it.target.w - t.w) < .5;
      if (!it) {
        it = { spec, el: this.doc.createElement('div'), canvas: this.doc.createElement('canvas'), outline: this.doc.createElement('div') };
        it.el.className = 'callout'; it.outline.className = 'outline';
        it.el.appendChild(it.canvas);
        this.layer.append(it.outline, it.el);
      }
      const fresh = !old.includes(it);
      it.target = t;
      setBox(it.el, t); setBox(it.outline, this.scaled(src));
      it.outline.style.opacity = 1;
      if (fresh) { it.base = this.crop(spec.rect, t); this.paint(it); }
      if (animated && (from.x !== t.x || from.y !== t.y || from.w !== t.w)) {
        it.el.animate([{ transform: between(from, t) }, { transform: 'none' }], { duration: fresh ? 450 : 400, easing: fresh ? OPEN : MOVE });
        if (fresh) it.outline.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 450 });
      }
      if (fresh || !same || relayout) this.sharp(it);
      return it;
    });
    // Newest on top.
    this.back.style.transition = this.dim.style.transition = animated ? `transform 450ms ${OPEN}, opacity 450ms ${OPEN}` : 'none';
    this.back.style.transform = `scale(${BACK})`;
    this.dim.style.opacity = DIM;
    this.place();
  }

  /** A quick copy of what is already on screen, so the callout can start moving at once. */
  crop(r, t) {
    const c = this.doc.createElement('canvas');
    c.width = Math.max(1, Math.round(t.w * this.dpr)); c.height = Math.max(1, Math.round(t.h * this.dpr));
    const s = this.base.width / this.size.w;
    const x = c.getContext('2d'); x.imageSmoothingQuality = 'high';
    x.fillStyle = '#fff'; x.fillRect(0, 0, c.width, c.height);
    x.drawImage(this.base, r.x * s, r.y * s, r.w * s, r.h * s, 0, 0, c.width, c.height);
    return c;
  }
  async sharp(it) {
    const { ex, page } = this, run = it.run = (it.run || 0) + 1;
    const b = await renderRegion(ex, page, it.spec.rect, it.target.w * this.dpr, it.target.h * this.dpr);
    if (it.dead || run !== it.run || ex !== this.ex || page !== this.page) return;
    it.base = b; it.sharp = true; this.paint(it);
  }
  paint(it) {
    const c = it.canvas, x = (c.width = it.base.width, c.height = it.base.height, c.getContext('2d'));
    x.drawImage(it.base, 0, 0);
    drawMarks(x, this.ex.marks, this.page, c.width / it.spec.rect.w, it.spec.rect.x, it.spec.rect.y);
  }

  async dismiss(animated) {
    const items = this.items; this.items = [];
    items.forEach(i => { i.dead = true; i.outline.remove(); });
    this.back.style.transition = this.dim.style.transition = animated ? `transform 350ms ${MOVE}, opacity 350ms ${MOVE}` : 'none';
    this.back.style.transform = 'none'; this.dim.style.opacity = 0;
    if (animated && items.length) {
      this.closing.push(...items.map(i => i.el));
      await Promise.all(items.map(i => i.el.animate([{ transform: 'none' }, { transform: between(this.toStage(i.spec.rect), i.target) }],
        { duration: 350, easing: MOVE, fill: 'forwards' }).finished.catch(() => {})));
    }
    items.forEach(i => i.el.remove());
    this.closing = this.closing.filter(e => e.isConnected);
    this.place();
  }
  drop() { this.closing.forEach(e => e.remove()); this.closing = []; this.dismiss(false); }

  /** Marks changed. */
  refreshMarks() { this.compose(); this.items.forEach(i => this.paint(i)); }

  // --- Mapping ------------------------------------------------------------------------------------
  surface(p) {
    if (!this.open) return 'page';
    for (let i = this.items.length - 1; i >= 0; i--) if (contains(this.items[i].target, p)) return this.items[i];
    return 'back';
  }
  toView(p, s) {
    if (s.spec) { const t = s.target, r = s.spec.rect; return { x: r.x + (p.x - t.x) * r.w / t.w, y: r.y + (p.y - t.y) * r.h / t.h }; }
    if (s === 'back') p = { x: this.W / 2 + (p.x - this.W / 2) / BACK, y: this.H / 2 + (p.y - this.H / 2) / BACK };
    const f = this.frame();
    return { x: (p.x - f.x) / f.k, y: (p.y - f.y) / f.k };
  }
  /** Stage pixels per point on a surface. */
  scaleOf(s) { return s.spec ? s.target.w / s.spec.rect.w : this.frame().k * (s === 'back' ? BACK : 1); }
  showPointer(page, v) {
    if (page !== this.page || !this.base) return this.hidePointer();
    let p, it = this.items.find(i => contains(i.spec.rect, v));
    if (it) { const t = it.target, r = it.spec.rect; p = { x: t.x + (v.x - r.x) * t.w / r.w, y: t.y + (v.y - r.y) * t.h / r.h }; }
    else { const q = { ...v, w: 0, h: 0 }; p = this.open ? this.scaled(this.toStage(q)) : this.toStage(q); }
    Object.assign(this.pointer.style, { left: p.x + 'px', top: p.y + 'px', display: 'block' });
  }
  hidePointer() { this.pointer.style.display = 'none'; }
}

const setBox = (e, r) => Object.assign(e.style, { left: r.x + 'px', top: r.y + 'px', width: r.w + 'px', height: r.h + 'px' });
const between = (a, t) => `translate(${a.x - t.x}px,${a.y - t.y}px) scale(${a.w / t.w},${a.h / t.h})`;
