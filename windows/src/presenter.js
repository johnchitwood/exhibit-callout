'use strict';
const { app, BrowserWindow, Menu, dialog, ipcMain, protocol, screen, powerSaveBlocker, session } = require('electron');
const fs = require('fs'), path = require('path'), crypto = require('crypto');
const { spawn } = require('child_process');

const ROOT = path.join(__dirname, '..');
const ORIGIN = 'app://exhibit/';
const JURY_URL = ORIGIN + 'src/ui/jury.html';
const IMAGES = ['jpg', 'jpeg', 'png', 'heic', 'heif', 'tif', 'tiff', 'webp', 'bmp', 'gif'];
const TYPES = ['pdf', ...IMAGES];
const TEST = !!process.env.EXHIBIT_TEST;
const MIME = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.wasm': 'application/wasm',
  '.png': 'image/png', '.icc': 'application/octet-stream', '.bcmap': 'application/octet-stream', '.pfb': 'application/octet-stream', '.ttf': 'font/ttf' };
const ext = p => path.extname(p).slice(1).toLowerCase();
const same = (a, b) => process.platform === 'linux' ? a === b : a.toLowerCase() === b.toLowerCase();

let win = null, jury = null, juryPlan = null, juryBlocker = null, guard = null, ready = false;
let pending = [], state = {}, opened = new Set(), approvedSaves = new Set();

const dataDir = () => app.getPath('userData');
const filesIn = argv => argv.slice(1).filter(a => !a.startsWith('-') && TYPES.includes(ext(a)) && fs.existsSync(a)).map(a => path.resolve(a));

exports.run = () => {
  protocol.registerSchemesAsPrivileged([{ scheme: 'app', privileges: { standard: true, secure: true, supportFetchAPI: true, stream: true } }]);
  app.setName('Exhibit Callout');
  app.setAppUserModelId('mn.chitwoodlaw.exhibitcallout.windows');
  if (!TEST && !app.requestSingleInstanceLock()) { app.quit(); return; }
  app.on('second-instance', (_e, argv, cwd) => {
    openFiles(argv.slice(1).filter(a => !a.startsWith('-') && TYPES.includes(ext(a))).map(a => path.resolve(cwd, a)).filter(f => fs.existsSync(f)));
    if (win) { if (win.isMinimized()) win.restore(); win.focus(); }
  });
  app.on('open-file', (e, f) => { e.preventDefault(); openFiles([path.resolve(f)]); });
  if (!TEST) pending.push(...filesIn(process.argv));
  app.on('window-all-closed', () => app.quit());
  app.on('quit', stopGuard);
  app.whenReady().then(start);
};

function openFiles(list) { if (!list.length) return; if (ready && win) win.webContents.send('open-files', list); else pending.push(...list); }

function start() {
  protocol.handle('app', async req => {
    const p = path.normalize(path.join(ROOT, decodeURIComponent(new URL(req.url).pathname)));
    const rel = path.relative(ROOT, p).split(path.sep).join('/');
    if (!/^(src\/ui|node_modules\/pdfjs-dist|node_modules\/pdf-lib\/dist)\//.test(rel)) return new Response('', { status: 404 });
    try {
      return new Response(await fs.promises.readFile(p), { headers: { 'content-type': MIME[path.extname(p)] || 'application/octet-stream' } });
    } catch { return new Response('', { status: 404 }); }
  });
  // Exhibits are confidential: the app makes no network connections at all.
  session.defaultSession.webRequest.onBeforeRequest((d, cb) => cb({ cancel: !/^(app|blob|data|devtools):/.test(d.url) }));
  session.defaultSession.setPermissionRequestHandler((_w, _p, cb) => cb(false));
  app.on('web-contents-created', (_e, wc) => {
    wc.on('will-navigate', e => { if (e.url !== JURY_URL) e.preventDefault(); });
    wc.on('will-attach-webview', e => e.preventDefault());
  });
  buildMenu();
  createWindow();
  screen.on('display-removed', () => {
    if (jury && juryPlan && juryPlan.external && !screen.getAllDisplays().some(d => d.id === juryPlan.id)) jury.close();
  });
  screen.on('display-metrics-changed', (_e, d) => { if (jury && juryPlan && juryPlan.external && d.id === juryPlan.id) placeJury(d.bounds); });
}

function createWindow() {
  win = new BrowserWindow({
    width: 1280, height: 860, minWidth: 760, minHeight: 480, backgroundColor: '#000000', title: 'Exhibit Callout', show: false,
    icon: path.join(ROOT, 'build', 'icon.png'),
    webPreferences: { preload: path.join(__dirname, 'preload.js'), sandbox: true, contextIsolation: true, backgroundThrottling: false, spellcheck: false },
  });
  win.once('ready-to-show', () => { if (TEST) win.showInactive(); else { win.maximize(); win.show(); } });
  win.webContents.on('did-finish-load', () => win.webContents.setVisualZoomLevelLimits(1, 1).catch(() => {}));
  win.webContents.setWindowOpenHandler(({ url }) => {
    if (url !== JURY_URL || !juryPlan || jury) return { action: 'deny' };
    const ext = juryPlan.external;
    return { action: 'allow', overrideBrowserWindowOptions: {
      ...juryPlan.bounds, show: false, backgroundColor: '#000000', autoHideMenuBar: true, icon: path.join(ROOT, 'build', 'icon.png'),
      title: ext ? 'Jury Display' : 'Jury Display (preview) - connect a TV or projector, then press Windows+P and choose Extend',
      ...(ext ? { frame: false, thickFrame: false, roundedCorners: false, resizable: false, movable: false, minimizable: false, focusable: false, skipTaskbar: true } : {}),
      webPreferences: { sandbox: true, contextIsolation: true, backgroundThrottling: false, preload: undefined },
    } };
  });
  win.webContents.on('did-create-window', w => {
    jury = w;
    w.setMenu(null);
    w.on('page-title-updated', e => e.preventDefault());
    if (juryPlan.external) { w.setAlwaysOnTop(true, 'screen-saver'); placeJury(juryPlan.bounds); }
    w.showInactive();
    juryBlocker = powerSaveBlocker.start('prevent-display-sleep');
    if (juryPlan.external && !TEST) startGuard(juryPlan.bounds);
    w.on('closed', () => {
      jury = null;
      if (juryBlocker !== null) powerSaveBlocker.stop(juryBlocker);
      juryBlocker = null;
      if (!crashing) stopGuard();
      if (win && !win.isDestroyed()) win.webContents.send('jury-closed');
    });
  });
  win.webContents.on('render-process-gone', () => {
    // The black guard stays on the jury screen while the presenter side recovers.
    crashing = true;
    if (jury && !jury.isDestroyed()) jury.destroy();
    crashing = false;
    ready = false;
    if (win && !win.isDestroyed()) {
      dialog.showErrorBox('Exhibit Callout had a problem', 'The exhibits will need to be opened again. The jury screen stays black until you open the jury display.');
      win.loadURL(ORIGIN + 'src/ui/index.html');
    }
  });
  win.on('close', e => {
    if (TEST || !(state.dirty || jury)) return;
    const msg = jury ? 'The jury display is open.' : 'Some exhibits have marks that haven’t been saved.';
    const r = dialog.showMessageBoxSync(win, { type: 'warning', buttons: ['Quit', 'Cancel'], defaultId: 1, cancelId: 1, noLink: true,
      message: msg, detail: state.dirty ? 'If you quit now, unsaved marks are lost.' : 'Quitting closes it.' });
    if (r !== 0) e.preventDefault();
  });
  win.on('closed', () => { win = null; if (jury) jury.close(); });
  win.loadURL(ORIGIN + 'src/ui/index.html');
}
let crashing = false;

// Set twice: on PCs whose screens use different scaling, the first call lands using the wrong screen's scale.
function placeJury(b) { jury.setBounds(b); jury.setBounds(b); }

// --- Jury guard -------------------------------------------------------------------------------
const tokenFile = () => path.join(dataDir(), 'jury-guard.token');
function startGuard(b) {
  const token = crypto.randomUUID();
  fs.writeFileSync(tokenFile(), token);                 // any guard left from a crash sees this and quits
  const args = [`--jury-guard=${process.pid},${b.x},${b.y},${b.width},${b.height}`, `--token=${token}`,
    `--token-file=${Buffer.from(tokenFile()).toString('base64url')}`];
  if (!app.isPackaged) args.unshift(ROOT);
  guard = spawn(process.execPath, args, { detached: true, stdio: 'ignore' });
  guard.on('error', () => {});
  guard.unref();
}
function stopGuard() { try { fs.unlinkSync(tokenFile()); } catch {} guard = null; }

// --- IPC ----------------------------------------------------------------------------------------
const infoFile = key => { if (!/^[0-9a-f]{64}$/.test(key)) throw new Error('bad key'); return path.join(dataDir(), 'Exhibits', key + '.json'); };
const readJSON = f => { try { return JSON.parse(fs.readFileSync(f, 'utf8')); } catch { return null; } };
function writeJSON(f, v) {
  fs.mkdirSync(path.dirname(f), { recursive: true });
  fs.writeFileSync(f + '.tmp', JSON.stringify(v));
  fs.renameSync(f + '.tmp', f);
}
const settingsFile = () => path.join(dataDir(), 'settings.json');

ipcMain.handle('ready', () => { ready = true; const p = pending; pending = []; return p; });
ipcMain.handle('open-dialog', async () => (await dialog.showOpenDialog(win, { properties: ['openFile', 'multiSelections'],
  filters: [{ name: 'Exhibits (PDFs and photos)', extensions: TYPES }] })).filePaths);
ipcMain.handle('read-file', async (_e, p) => {
  const x = ext(p);
  if (!TYPES.includes(x)) throw new Error('Exhibit Callout opens PDFs and photos (JPG, PNG, HEIC, TIFF).');
  const buf = await fs.promises.readFile(p);
  opened.add(path.resolve(p));
  const out = { path: p, name: path.basename(p), dir: path.dirname(p), key: crypto.createHash('sha256').update(buf).digest('hex'), kind: x === 'pdf' ? 'pdf' : 'image' };
  if (['tif', 'tiff', 'heic', 'heif'].includes(x)) out.frames = await require('./images').decode(buf, x);
  else out.data = new Uint8Array(buf);
  return out;
});
ipcMain.handle('save-dialog', async (_e, { dir, name, title }) => {
  const r = TEST && process.env.EXHIBIT_TEST_SAVE ? { filePath: path.join(process.env.EXHIBIT_TEST_SAVE, name) }
    : await dialog.showSaveDialog(win, { title, defaultPath: path.join(dir, name), filters: [{ name: 'PDF', extensions: ['pdf'] }] });
  if (r.canceled || !r.filePath) return null;
  const f = path.resolve(r.filePath);
  if ([...opened].some(o => same(o, f))) throw new Error('That is an exhibit you have open. Choose a different name so the original is not changed.');
  approvedSaves.add(f);
  return f;
});
ipcMain.handle('write-file', async (_e, f, data) => {
  if (!approvedSaves.delete(f)) throw new Error('not approved');
  await fs.promises.writeFile(f + '.part', data);
  await fs.promises.rename(f + '.part', f);
});
ipcMain.handle('info-load', (_e, key) => readJSON(infoFile(key)));
ipcMain.handle('info-save', (_e, key, info) => writeJSON(infoFile(key), info));
ipcMain.handle('settings-get', () => readJSON(settingsFile()) || {});
ipcMain.handle('settings-set', (_e, s) => writeJSON(settingsFile(), s));
ipcMain.handle('jury-prepare', () => {
  const mine = screen.getDisplayMatching(win.getBounds());
  const other = TEST ? null : screen.getAllDisplays().find(d => d.id !== mine.id);
  juryPlan = other ? { external: true, id: other.id, bounds: { ...other.bounds } }
    : { external: false, bounds: { x: mine.workArea.x + 60, y: mine.workArea.y + 60, width: 960, height: 600 } };
  return { external: juryPlan.external };
});
ipcMain.handle('jury-close', () => { if (jury) jury.close(); });
ipcMain.handle('fullscreen', () => win.setFullScreen(!win.isFullScreen()));
ipcMain.handle('menu-state', (_e, s) => {
  state = s;
  const m = Menu.getApplicationMenu();
  for (const [id, v] of Object.entries(s.checked || {})) { const i = m.getMenuItemById(id); if (i) i.checked = v; }
  for (const [id, v] of Object.entries(s.enabled || {})) { const i = m.getMenuItemById(id); if (i) i.enabled = v; }
});

// --- Menu -----------------------------------------------------------------------------------------
function buildMenu() {
  const c = (label, cmd, accelerator, o = {}) => ({ label, id: cmd, accelerator, click: () => {
    if (win) win.webContents.send('cmd', cmd);
  }, ...o });
  // Single keys are shown in the menu but handled by the page, so they stay off while typing.
  const k = (label, cmd, key, o = {}) => c(label, cmd, key, { registerAccelerator: false, ...o });
  const sep = { type: 'separator' };
  const menu = Menu.buildFromTemplate([
    { label: '&File', submenu: [c('&Open…', 'open', 'Ctrl+O'), c('&Close Exhibit', 'close-tab', 'Ctrl+W'), sep,
      c('&Save Marked Copy…', 'save-marked', 'Ctrl+S'), c('Save &Flattened Copy…', 'save-flat', 'Ctrl+Shift+S'), sep, { label: 'E&xit', role: 'quit' }] },
    { label: '&Edit', submenu: [c('&Undo Last Mark', 'undo', 'Ctrl+Z'), c('&Clear All Marks', 'clear-marks', 'Ctrl+Shift+K'), sep,
      c('&Find…', 'find', 'Ctrl+F'), c('Find &Next', 'find-next', 'Ctrl+G'), c('Find &Previous', 'find-prev', 'Ctrl+Shift+G'),
      k('Callout Around &Match', 'callout-match', 'Enter'), sep, c('&Redact Every Occurrence…', 'redact-text', 'Ctrl+Shift+R')] },
    { label: '&Tools', submenu: [k('&Callout', 'tool-callout', 'C'), k('&Highlight', 'tool-highlight', 'H'), k('&Draw', 'tool-pen', 'D'), k('&Redact', 'tool-redact', 'R'),
      k('&Pan / Zoom', 'tool-pan', 'P'), k('&Laser Pointer', 'tool-laser', 'L'), k('&Spotlight', 'tool-spotlight', 'S'), sep, k('Close Callouts', 'close-callouts', 'Esc')] },
    { label: 'E&xhibit', submenu: [c('Set Exhibit &Label…', 'set-label', 'Ctrl+Shift+L'), sep,
      c('&Not Admitted', 'st-notAdmitted', undefined, { type: 'checkbox' }), c('&Admitted', 'st-admitted', undefined, { type: 'checkbox' }),
      c('&Demonstrative', 'st-demonstrative', undefined, { type: 'checkbox' }), c('&Toggle Admitted', 'toggle-admitted', 'Ctrl+Shift+A'), sep,
      c('&Save Current Callouts as a Step', 'save-step', 'Ctrl+Alt+S'), k('Next Step', 'next-step', ']'), k('Previous Step', 'prev-step', '['),
      c('Delete Saved Callouts…', 'clear-steps'), sep, c('&Exhibit List', 'list', 'Ctrl+Shift+E')] },
    { label: '&Jury', submenu: [c('&Show / Hide Jury Display', 'jury', 'Ctrl+Shift+J'), k('&Blank / Unblank', 'blank', 'B'),
      c('Side by Side: &Pin This Page on the Left', 'pin', 'Ctrl+Alt+J', { type: 'checkbox' }), sep,
      c('&Keep Exhibits That Aren’t Admitted Off the Jury Screen', 'require', undefined, { type: 'checkbox', checked: true })] },
    { label: '&View', submenu: [k('&Next Page', 'next', 'Right'), k('&Previous Page', 'prev', 'Left'), k('First Page', 'first', 'Home'), k('Last Page', 'last', 'End'), sep,
      c('Next Exhibit', 'next-tab', 'Ctrl+Tab'), c('Previous Exhibit', 'prev-tab', 'Ctrl+Shift+Tab'), sep,
      c('Zoom &In', 'zoom-in', 'Ctrl+='), c('Zoom &Out', 'zoom-out', 'Ctrl+-'), c('&Fit Page', 'zoom-fit', 'Ctrl+0'), sep,
      c('Page &Thumbnails', 'thumbs', 'Ctrl+T'), c('&Full Screen', 'fullscreen', 'F11')] },
    { label: '&Help', submenu: [c('&Keyboard Shortcuts', 'help', 'F1'), { label: 'About', click: () => dialog.showMessageBox(win, { message: 'Exhibit Callout for Windows ' + app.getVersion(), detail: 'Works offline. Exhibits never leave this computer.' }) }] },
  ]);
  Menu.setApplicationMenu(menu);
}
