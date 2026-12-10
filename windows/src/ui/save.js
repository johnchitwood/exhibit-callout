import { drawMarks, renderRegion } from './stage.js';
const L = window.PDFLib;

export const stampText = (label, page, count) => !label.trim() ? '' : count > 1 ? `${label.trim()}  ·  p. ${page + 1} of ${count}` : label.trim();

/** A photo as a one-page exhibit, upright, at full resolution (a multi-page TIFF keeps all its pages). */
export async function imageToPdf(file) {
  const doc = await L.PDFDocument.create();
  for (const f of file.frames || [null]) {
    const c = document.createElement('canvas');
    if (f) {
      const src = document.createElement('canvas'); src.width = f.width; src.height = f.height;
      src.getContext('2d').putImageData(new ImageData(new Uint8ClampedArray(f.data.buffer, f.data.byteOffset, f.width * f.height * 4), f.width, f.height), 0, 0);
      const o = f.orient, turn = o === 6 || o === 8;
      c.width = turn ? f.height : f.width; c.height = turn ? f.width : f.height;
      const x = c.getContext('2d');
      x.fillStyle = '#fff'; x.fillRect(0, 0, c.width, c.height);
      x.translate(c.width / 2, c.height / 2); x.rotate(({ 3: 180, 6: 90, 8: -90 }[o] || 0) * Math.PI / 180);
      x.drawImage(src, -f.width / 2, -f.height / 2);
    } else {
      const bmp = await createImageBitmap(new Blob([file.data]), { imageOrientation: 'from-image' });
      const k = Math.min(1, 12000 / Math.max(bmp.width, bmp.height));
      c.width = Math.round(bmp.width * k); c.height = Math.round(bmp.height * k);
      const x = c.getContext('2d');
      x.fillStyle = '#fff'; x.fillRect(0, 0, c.width, c.height);
      x.drawImage(bmp, 0, 0, c.width, c.height);
    }
    const img = await doc.embedJpg(await jpeg(c, .95)), k = 1000 / Math.max(c.width, c.height);
    doc.addPage([c.width * k, c.height * k]).drawImage(img, { x: 0, y: 0, width: c.width * k, height: c.height * k });
  }
  return doc.save();
}

const jpeg = (c, q) => new Promise((ok, no) => c.toBlob(b => b ? b.arrayBuffer().then(a => ok(new Uint8Array(a)), no) : no(new Error('The page is too large to save as an image.')), 'image/jpeg', q));

/** A copy with the marks as ordinary PDF annotations. */
export async function markedCopy(ex) {
  const doc = await L.PDFDocument.load(ex.bytes, { updateMetadata: false });
  const { context: cx } = doc;
  for (const m of ex.marks) {
    const page = doc.getPage(m.page), vp = (await ex.getPage(m.page)).getViewport({ scale: 1 });
    const pt = p => vp.convertToPdfPoint(p.x, p.y);
    const unit = Math.hypot(vp.transform[0], vp.transform[1]);
    const pts = m.type === 'ink' ? m.pts.map(pt) : [pt(m.rect), pt({ x: m.rect.x + m.rect.w, y: m.rect.y + m.rect.h })];
    const pad = m.type === 'ink' ? m.width / unit * 2 : 0, xs = pts.map(p => p[0]), ys = pts.map(p => p[1]);
    const R = [Math.min(...xs) - pad, Math.min(...ys) - pad, Math.max(...xs) + pad, Math.max(...ys) + pad];
    const n = v => v.toFixed(3), w = m.width / unit;
    const rgb = m.type === 'ink' ? [1, .231, .188] : m.type === 'hl' ? [1, .914, .42] : [0, 0, 0];
    const draw = m.type === 'ink'
      ? `${rgb.join(' ')} RG ${n(w)} w 1 J 1 j ${pts.map((p, i) => `${n(p[0])} ${n(p[1])} ${i ? 'l' : 'm'}`).join(' ')} S`
      : `${m.type === 'hl' ? '/G gs ' : ''}${rgb.join(' ')} rg ${n(R[0])} ${n(R[1])} ${n(R[2] - R[0])} ${n(R[3] - R[1])} re f`;
    const ap = cx.register(cx.stream(draw, { Type: 'XObject', Subtype: 'Form', BBox: R, Resources: { ExtGState: { G: { BM: 'Multiply' } } } }));
    const a = { Type: 'Annot', Subtype: m.type === 'ink' ? 'Ink' : 'Square', Rect: R, F: 4, C: rgb, BS: { W: m.type === 'ink' ? w : 0 }, AP: { N: ap },
      ...(m.type === 'ink' ? { InkList: [pts.flat()] } : { IC: rgb }) };
    page.node.addAnnot(cx.register(cx.obj(a)));
  }
  return doc.save();
}

/** A new PDF whose pages are pictures, marks and stamp included. Nothing from the original file is carried over. */
export async function flattenedCopy(ex, progress, dpi = 200) {
  const doc = await L.PDFDocument.create();
  for (let i = 0; i < ex.count; i++) {
    progress?.(i + 1);
    const size = await ex.pageSize(i), k = dpi / 72;
    const c = await renderRegion(ex, i, { x: 0, y: 0, ...size }, size.w * k, size.h * k), x = c.getContext('2d'), s = c.width / size.w;
    drawMarks(x, ex.marks, i, s);
    const t = stampText(ex.info.label, i, ex.count);
    if (t) {
      x.setTransform(s, 0, 0, s, 0, 0);
      const f = Math.max(9, Math.min(size.w, size.h) * .022), pad = f * .45, mar = f * 2.4;
      x.font = `bold ${f}px "Segoe UI", Arial, sans-serif`;
      const w = x.measureText(t).width + 2 * pad, h = f * 1.65, left = size.w - mar - w, top = size.h - mar - h;
      x.beginPath(); x.roundRect(left, top, w, h, 3); x.fillStyle = '#fff'; x.fill(); x.strokeStyle = '#000'; x.lineWidth = Math.max(1, f * .08); x.stroke();
      x.fillStyle = '#000'; x.textBaseline = 'middle'; x.fillText(t, left + pad, top + h / 2);
    }
    const img = await doc.embedJpg(await jpeg(c, .85));
    doc.addPage([size.w, size.h]).drawImage(img, { x: 0, y: 0, width: size.w, height: size.h });
    c.width = c.height = 0;
  }
  return doc.save();
}
