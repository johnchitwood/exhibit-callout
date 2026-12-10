'use strict';
// A separate, tiny process that keeps a black window on the jury screen, behind the jury display.
// If Exhibit Callout crashes, the jury sees black instead of the Windows desktop. It goes away when
// the app closes the jury display normally, when a newer guard takes over, or on a click once the app is gone.
const { app, BrowserWindow, screen } = require('electron');
const fs = require('fs'), os = require('os'), path = require('path');

const arg = (n) => (process.argv.find(a => a.startsWith(`--${n}=`)) || '').slice(n.length + 3);

exports.run = () => {
  const [pid, x, y, width, height] = arg('jury-guard').split(',').map(Number);
  const token = arg('token'), file = Buffer.from(arg('token-file'), 'base64url').toString();
  app.setPath('userData', path.join(os.tmpdir(), 'ExhibitCalloutGuard'));
  app.disableHardwareAcceleration();
  app.on('window-all-closed', () => app.quit());
  app.whenReady().then(() => {
    if (app.dock) app.dock.hide();
    const w = new BrowserWindow({ x, y, width, height, frame: false, thickFrame: false, roundedCorners: false, show: false, focusable: false,
      skipTaskbar: true, backgroundColor: '#000000', resizable: false, movable: false, minimizable: false });
    w.setBounds({ x, y, width, height });
    w.setAlwaysOnTop(true, 'floating');
    w.showInactive();
    let parentGone = false;
    setInterval(() => {
      let cur = '';
      try { cur = fs.readFileSync(file, 'utf8'); } catch {}
      if (cur !== token) return app.exit(0);               // closed normally, or replaced by a newer guard
      if (!parentGone) {
        try { process.kill(pid, 0); } catch (e) {
          if (e.code !== 'ESRCH') return;
          parentGone = true;
          w.setAlwaysOnTop(true, 'screen-saver');
          w.setFocusable(true);
          w.webContents.on('before-input-event', () => app.exit(0));
          w.webContents.on('before-mouse-event', (_e, m) => { if (m.type === 'mouseDown') app.exit(0); });
          w.on('focus', () => app.exit(0));
        }
      }
    }, 400);
    screen.on('display-removed', (_e, d) => { if (d.bounds.x === x && d.bounds.y === y) app.exit(0); });
  });
};
