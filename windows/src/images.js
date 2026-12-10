'use strict';
// Decodes photo formats Chromium can't: TIFF (every page) and HEIC. Returns upright RGBA frames.
async function decode(buf, ext) {
  if (ext === 'tif' || ext === 'tiff') {
    const UTIF = require('utif2');
    const ab = buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength);
    const out = [];
    for (const ifd of UTIF.decode(ab)) {
      UTIF.decodeImage(ab, ifd);
      if (!ifd.width || !ifd.height) continue;
      out.push({ width: ifd.width, height: ifd.height, data: new Uint8Array(UTIF.toRGBA8(ifd)), orient: (ifd.t274 || [1])[0] });
    }
    if (!out.length) throw new Error('This TIFF has no readable pages.');
    return out;
  }
  const libheif = require('libheif-js/wasm-bundle');
  const imgs = new libheif.HeifDecoder().decode(buf);
  if (!imgs.length) throw new Error('This HEIC photo could not be read.');
  const im = imgs[0], width = im.get_width(), height = im.get_height();
  const data = await new Promise((ok, no) => im.display({ data: new Uint8ClampedArray(width * height * 4), width, height },
    r => r ? ok(r.data) : no(new Error('This HEIC photo could not be read.'))));
  return [{ width, height, data: new Uint8Array(data.buffer), orient: 1 }];
}
module.exports = { decode };
