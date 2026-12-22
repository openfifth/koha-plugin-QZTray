'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const win = { document: { readyState: 'loading', addEventListener() {} } };
win.window = win;
vm.createContext(win);
vm.runInContext(fs.readFileSync(path.join(__dirname, '..', '..', 'Koha', 'Plugin', 'Com', 'OpenFifth', 'QZTray', 'js', 'qz-config-page.js'), 'utf8'), win);

test('filter: search text and problems only', () => {
    const { matches } = win.QZConfigPage;
    const row = { text: 'Chester Library Staff DT-1 EPSON', problem: false };
    assert.equal(matches(row, 'chester', false), true);
    assert.equal(matches(row, 'nantwich', false), false);
    assert.equal(matches(row, '', true), false);
    assert.equal(matches({ text: 'x', problem: true }, '', true), true);
});
