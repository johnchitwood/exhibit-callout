'use strict';
const { contextBridge, ipcRenderer, webUtils } = require('electron');
const INVOKE = new Set(['open-dialog', 'read-file', 'save-dialog', 'write-file', 'info-load', 'info-save', 'settings-get', 'settings-set',
  'jury-prepare', 'jury-close', 'menu-state', 'fullscreen', 'ready']);
const EVENTS = new Set(['cmd', 'open-files', 'jury-closed']);
contextBridge.exposeInMainWorld('api', {
  invoke: (ch, ...a) => INVOKE.has(ch) ? ipcRenderer.invoke(ch, ...a) : Promise.reject(new Error('bad channel')),
  on: (ch, cb) => { if (EVENTS.has(ch)) ipcRenderer.on(ch, (_e, ...a) => cb(...a)); },
  pathForFile: f => webUtils.getPathForFile(f),
});
