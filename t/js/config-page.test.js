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
    const row = { text: 'Central Library Staff DT-1 EPSON', problem: false };
    assert.equal(matches(row, 'central', false), true);
    assert.equal(matches(row, 'branch', false), false);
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

test('tabs and modals are driven by Bootstrap 5 attributes', () => {
    for (const attr of ['data-bs-toggle="tab"', 'data-bs-toggle="modal"', 'data-bs-dismiss="modal"']) {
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

test('Settings is the first tab and the one open by default', () => {
    assert.ok(template.indexOf('id="settings-tab"') < template.indexOf('id="tills-tab"'));
    assert.match(template, /class="nav-link active" href="#settings_panel"/);
    assert.match(template, /class="tab-pane show active" id="settings_panel"/);
    assert.match(template, /class="tab-pane" id="tills_panel"/);
});

test('choosing a tab records it in the address and the form, so saving returns to it', () => {
    const calls = [];
    const history = { replaceState: (a, b, url) => calls.push(url) };
    const form = { action: '/run.pl#settings_panel', getAttribute() { return this.action; }, setAttribute(k, v) { this.action = v; } };
    win.QZConfigPage.rememberTab(history, { getAttribute: () => '#tills_panel' }, form);
    assert.deepEqual(calls, ['#tills_panel']);
    assert.equal(form.action, '/run.pl#tills_panel');
});

test('a register or PC with nothing to choose says why', () => {
    assert.ok(template.includes('No printers have been discovered for this register yet.'));
    assert.ok(template.includes('Visit a payment page with this register selected to discover available printers.'));
    assert.ok(template.includes('Printers were discovered but none are currently supported.'));
});

test('details modal: title, default button, and colour with icons', () => {
    assert.ok(template.includes('[% branch.name | html %]: [% register.name | html %] &#91;[% pc.label | html %]&#93;'));
    assert.match(template, /<button type="button" class="btn btn-primary" data-bs-dismiss="modal">Close<\/button>/);
    const modal = template.slice(template.indexOf('<div class="modal"'));
    for (const markup of ['text-success', 'fa-check-circle', 'text-danger', 'fa-times-circle', 'fa-exclamation-triangle']) {
        assert.ok(modal.includes(markup), markup);
    }
});

test('details modal: no status label repeating the update alert', () => {
    const modal = template.slice(template.indexOf('<div class="modal"'));
    assert.match(modal, /\[% IF pc\.status != 'update_qz' %\]\s*<p><span class="badge/);
});
