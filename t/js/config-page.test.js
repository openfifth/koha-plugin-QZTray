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

const template = fs.readFileSync(path.join(__dirname, '..', '..', 'Koha', 'Plugin', 'Com', 'OpenFifth', 'QZTray', 'templates', 'configure.tt'), 'utf8');

test('settings page is built from the usual Koha components', () => {
    for (const markup of ['class="toptabs"', 'class="nav nav-tabs"', 'class="tab-content"', 'class="page-section"',
        'class="rows"', 'class="modal"', 'modal-header', 'modal-title', 'modal-body', 'modal-footer']) {
        assert.ok(template.includes(markup), markup);
    }
    assert.ok(!template.includes('<dialog'), 'no home-made dialog');
});

test('tabs and modals work with old and new Bootstrap', () => {
    for (const attr of ['data-toggle="tab"', 'data-bs-toggle="tab"', 'data-toggle="modal"', 'data-bs-toggle="modal"',
        'data-dismiss="modal"', 'data-bs-dismiss="modal"']) {
        assert.ok(template.includes(attr), attr);
    }
});

test('the tab named in the address is opened', () => {
    const clicked = [];
    const doc = { querySelector: (s) => (s === '.nav-tabs a[href="#settings_panel"]' ? { click: () => clicked.push(s) } : null) };
    win.QZConfigPage.openTabFromHash(doc, '#settings_panel');
    win.QZConfigPage.openTabFromHash(doc, '#nonsense"]');
    win.QZConfigPage.openTabFromHash(doc, '');
    assert.equal(clicked.length, 1);
});
