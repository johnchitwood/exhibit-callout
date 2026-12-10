import { Stage } from './stage.js';

/** The jury's screen: only the exhibit, callouts and marks. Anything held back is covered, and is never drawn there at all. */
export class Jury {
  constructor(win, external) {
    this.win = win; this.external = external; this.blank = false; this.pin = null; this.tok = 0; this.ptok = 0; this.held = false; this.live = false;
    const b = win.document.body;
    this.left = new Stage(b); this.main = new Stage(b);
    const cover = (p) => { const e = win.document.createElement('div'); e.className = 'cover'; p.appendChild(e); return e; };
    this.mainCover = cover(this.main.el); this.leftCover = cover(this.left.el); this.blankCover = cover(b);
    this.left.el.style.display = 'none'; this.mainCover.style.display = 'block';
    win.addEventListener('resize', () => { clearTimeout(this.rt); this.rt = setTimeout(() => { this.main.resized(); this.left.resized(); }, 120); });
  }
  setBlank(v) { this.blank = v; this.blankCover.style.display = v ? 'block' : 'none'; }

  /** Shows the presenter's current exhibit and page. `held` keeps it off the screen. */
  async sync(ex, held) {
    const t = ++this.tok;
    this.held = held; this.ex = ex;
    if (!ex || held) { this.live = false; this.mainCover.style.display = 'block'; this.main.clear(); this.main.setStamp(''); return; }
    if (this.main.ex !== ex || this.main.page !== ex.page) {
      this.live = false;
      if (!await this.main.show(ex, ex.page) || t !== this.tok) return;
    }
    this.live = true;
    this.main.setStamp(ex.stamp(ex.page));
    this.main.spotlight = ex.spotlight;
    this.main.compose();
    if (ex.callouts.length) this.main.setCallouts(ex.callouts, false); else if (this.main.open) this.main.dismiss(false);
    this.mainCover.style.display = 'none';
  }
  showing(ex) { return this.live && this.main.ex === ex && this.main.page === ex.page; }

  async setPin(ex, page, held) {
    const was = !!this.pin, t = ++this.ptok;
    this.pin = ex ? { ex, page } : null;
    this.left.el.style.display = ex ? '' : 'none';
    this.left.el.classList.toggle('half-left', !!ex); this.main.el.classList.toggle('half-right', !!ex);
    if (was !== !!ex) this.main.resized();
    if (!ex || held) { this.leftCover.style.display = 'block'; this.left.clear(); this.left.setStamp(''); return; }
    if (this.left.ex !== ex || this.left.page !== page || !was) { this.leftCover.style.display = 'block'; if (!await this.left.show(ex, page) || t !== this.ptok) return; }
    this.left.setStamp(ex.stamp(page));
    this.left.compose();
    this.leftCover.style.display = 'none';
  }
}
