'use strict';
const { app } = require('electron');
if (process.argv.some(a => a.startsWith('--jury-guard='))) require('./guard').run();
else require('./presenter').run();
