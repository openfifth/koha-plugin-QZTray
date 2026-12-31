'use strict';

// Tests for the browser-side printer selection logic. The plugin's JS files
// are plain browser scripts that attach to `window`, so they are loaded into
// a vm context with a stubbed `window`, `qz` and `fetch`. Run with:
//
//   npm run test:js

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const JS_DIR = path.join(__dirname, '..', '..', 'Koha', 'Plugin', 'Com', 'OpenFifth', 'QZTray', 'js');

/**
 * Build a fresh browser-like context with the plugin modules loaded.
 *
 * @param {object} opts
 * @param {string[]} opts.printers   printers qz.printers.find() reports
 * @param {string}   opts.def        qz.printers.getDefault() result
 * @param {string}   opts.hostname   qz.networking.hostname() result (or null to make it reject)
 * @param {object}   opts.config     overrides for window.qzConfig
 * @param {object}   opts.picker     picker stub: async (printers, options) => ({printer, save})
 */
function setup(opts) {
    opts = opts || {};
    const win = {
        qzConfig: Object.assign({
            debugMode: false,
            printerSupport: {
                _default: { bytes: [1] },
                'Bixolon SRP-350': { bytes: [2] },
                'Citizen CBM1000 TYPE II': { bytes: [3] }
            },
            registerMappings: {},
            pcPrinterOverrides: {},
            canSavePrinter: 1,
            currentRegister: '5'
        }, opts.config || {})
    };
    win.window = win;
    const store = Object.assign({}, opts.store);
    win.localStorage = {
        getItem: (k) => (k in store ? store[k] : null),
        setItem: (k, v) => { store[k] = String(v); }
    };
    win.crypto = require('node:crypto').webcrypto;
    win.setTimeout = setTimeout;
    win.clearTimeout = clearTimeout;
    win.document = { getElementById: () => null, querySelector: () => null };
    // Just enough of a cookie jar, which opts.cookies can share between "pages"
    const cookies = opts.cookies || {};
    Object.defineProperty(win.document, 'cookie', {
        get: () => Object.entries(cookies).map(([k, v]) => `${k}=${v}`).join('; '),
        set: (s) => { const [pair] = s.split(';'); const i = pair.indexOf('='); cookies[pair.slice(0, i)] = pair.slice(i + 1); }
    });

    win.state = { printers: opts.printers || [], def: opts.def || 'Microsoft Print to PDF', hostname: opts.hostname === undefined ? 'PC1' : opts.hostname };
    win.fetchCalls = [];
    win.fetch = (url, init) => { win.fetchCalls.push({ url, body: init && JSON.parse(init.body) }); return Promise.resolve({ ok: true }); };
    win.qz = {
        printers: { find: async () => win.state.printers, getDefault: async () => win.state.def },
        api: { getVersion: async () => win.state.version || '2.2.4' },
        networking: {
            hostname: async () => {
                if (win.state.hostname === null) throw new Error('no hostname');
                return win.state.hostname;
            }
        }
    };

    win.setTimeout = setTimeout;
    win.clearTimeout = clearTimeout;
    vm.createContext(win);
    for (const f of ['qz-identity.js', 'qz-config.js', 'qz-messaging.js', 'qz-availability.js', 'qz-drawer.js', 'qz-printer-picker.js']) {
        vm.runInContext(fs.readFileSync(path.join(JS_DIR, f), 'utf8'), win, { filename: f });
    }

    const config = new win.QZConfig(win.qzConfig);
    const availability = new win.QZAvailability(config, { setupSecurity() {} });
    const picker = { pick: opts.picker || (async () => { throw new Error('picker should not be shown'); }) };
    const drawer = new win.QZDrawer(config, {}, {}, availability, picker);
    return { win, config, availability, drawer };
}

test('classifyError: separates connection problems from missing printers', () => {
    const { win } = setup();
    const c = (m) => win.QZMessaging.classifyError(new Error(m));

    assert.equal(c('Unable to establish connection with QZ'), 'connection');
    assert.equal(c('Unable to establish connection with printer service'), 'connection', 'mentions "printer" but is a connection error');
    assert.equal(c('WebSocket closed'), 'websocket');
    assert.equal(c("Cannot find printer with name 'X'"), 'printer_not_found');
    assert.equal(c('Printer not found: "X" is not installed on this PC'), 'printer_not_found');
    assert.equal(c('Certificate rejected'), 'certificate');
    assert.equal(c('Something else entirely'), 'error');
    assert.equal(win.QZMessaging.classifyError(null), 'error');
});

test('config: hostnames are normalised like the server does', () => {
    const { config } = setup();
    assert.equal(config.normaliseHostname('TILL-PC_01.Example.org'), 'till-pc_01.example.org');
    assert.equal(config.normaliseHostname(" PC<1>'\" "), 'pc1');
    assert.equal(config.normaliseHostname(undefined), '');
});

test('config: a PC printer beats the register mapping, and only on that PC', () => {
    const { config } = setup({
        config: {
            registerMappings: { 5: 'Register Printer' },
            pcPrinterOverrides: { pc1: { 5: 'PC1 Printer' } }
        }
    });
    assert.equal(config.getPrinter('PC1'), 'PC1 Printer', 'hostname lookup is case-insensitive');
    assert.equal(config.getPrinter('pc2'), 'Register Printer', 'other PCs use the register mapping');
    assert.equal(config.getPrinter(''), 'Register Printer', 'unknown hostname uses the register mapping');
});

test('config: with no mapping at all the printer is empty (system default)', () => {
    const { config } = setup();
    assert.equal(config.getPrinter('pc1'), '');
});

test('drawer: configured printer installed on the PC is used as is', async () => {
    const { drawer } = setup({
        printers: ['BIXOLON SRP-350plus', 'HP LaserJet'],
        config: { registerMappings: { 5: 'BIXOLON SRP-350plus' } }
    });
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350plus');
});

test('drawer: PC override wins over the register mapping', async () => {
    const { drawer } = setup({
        printers: ['BIXOLON SRP-350plus', 'BIXOLON SRP-350plusIII'],
        config: {
            registerMappings: { 5: 'BIXOLON SRP-350plusIII' },
            pcPrinterOverrides: { pc1: { 5: 'BIXOLON SRP-350plus' } }
        }
    });
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350plus');
});

test('drawer fallback: same name ignoring a "(Copy n)" suffix', async () => {
    const { drawer } = setup({
        printers: ['CITIZEN CBM1000 Type II (Copy 2)', 'HP LaserJet'],
        config: { registerMappings: { 5: 'CITIZEN CBM1000 Type II (Copy 1)' } }
    });
    assert.equal(await drawer._getPrinter(), 'CITIZEN CBM1000 Type II (Copy 2)');
});

test('drawer fallback: the single installed printer of the same supported model', async () => {
    const { drawer, win } = setup({
        printers: ['BIXOLON SRP-350plus', 'HP LaserJet'],
        config: { registerMappings: { 5: 'BIXOLON SRP-350plusIII' } }
    });
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350plus');
    assert.equal(win.fetchCalls.length, 0, 'a fallback is never saved');
});

test('drawer: a missing printer with one supported replacement asks, offering to remember it', async () => {
    const asked = [];
    const { drawer, win } = setup({
        printers: ['Citizen CBM1000 TYPE II', 'HP LaserJet'],
        config: { pcPrinterOverrides: { pc1: { 5: 'BIXOLON SRP-350plus' } } },
        picker: async (printers, options) => {
            asked.push({ printers: [...printers], options: { ...options } });
            return { printer: printers[0], save: true };
        }
    });
    assert.equal(await drawer._getPrinter(), 'Citizen CBM1000 TYPE II');
    assert.deepEqual(asked, [{ printers: ['Citizen CBM1000 TYPE II'], options: { missing: 'BIXOLON SRP-350plus', canSave: true } }]);
    assert.equal(win.fetchCalls.length, 1);
    assert.equal(win.fetchCalls[0].body.printer, 'Citizen CBM1000 TYPE II');
    assert.equal(await drawer._getPrinter(), 'Citizen CBM1000 TYPE II', 'not asked again');
    assert.equal(asked.length, 1);
});

test('drawer: a missing register default asks, even when the OS default is supported', async () => {
    const { drawer, win } = setup({
        printers: ['BIXOLON SRP-350plus', 'BIXOLON SRP-350 (other)'],
        def: 'BIXOLON SRP-350plus',
        config: { registerMappings: { 5: 'BIXOLON SRP-350plusIII' } },
        picker: async (printers) => ({ printer: printers[1], save: false })
    });
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350 (other)');
    assert.equal(win.fetchCalls.length, 0);
    assert.deepEqual(win.qzConfig.registerMappings, { 5: 'BIXOLON SRP-350plusIII' });
});

test('drawer: a missing printer with no supported replacement is a clear error', async () => {
    const { drawer, win } = setup({
        printers: ['HP LaserJet'],
        config: { registerMappings: { 5: 'BIXOLON SRP-350plusIII' } }
    });
    await assert.rejects(drawer._getPrinter(), (err) => {
        assert.match(err.message, /Printer not found/);
        assert.equal(win.QZMessaging.classifyError(err), 'printer_not_found');
        return true;
    });
});

test('drawer: if printers cannot be listed, a configured printer is still attempted', async () => {
    const { drawer, win } = setup({ config: { registerMappings: { 5: 'BIXOLON SRP-350plus' } } });
    win.qz.printers.find = async () => { throw new Error('find failed'); };
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350plus');
});

test('drawer: a lone supported printer is used without being saved', async () => {
    const { drawer, win } = setup({ printers: ['BIXOLON SRP-350plus', 'HP LaserJet'] });
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350plus');
    assert.equal(win.fetchCalls.length, 0);
});

test('drawer: picker choice is not saved unless "Remember" is ticked', async () => {
    const { drawer, win, config } = setup({
        printers: ['BIXOLON SRP-350plus', 'BIXOLON SRP-350plusIII'],
        picker: async (printers) => ({ printer: printers[1], save: false })
    });
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350plusIII');
    assert.equal(win.fetchCalls.length, 0);
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350plusIII', 'not asked again');
});

const TWO = ['BIXOLON SRP-350plus', 'BIXOLON SRP-350plusIII'];
const second = async (printers) => ({ printer: printers[1], save: false });

test('drawer: an unsaved choice lasts across pages for the browser session', async () => {
    const cookies = {};
    await setup({ cookies, printers: TWO, picker: second }).drawer._getPrinter();
    assert.equal(await setup({ cookies, printers: TWO }).drawer._getPrinter(), 'BIXOLON SRP-350plusIII');
});

test('drawer: a printer saved since then beats the unsaved choice', async () => {
    const cookies = {};
    await setup({ cookies, printers: TWO, picker: second }).drawer._getPrinter();
    const { drawer } = setup({ cookies, printers: TWO, config: { pcPrinterOverrides: { pc1: { 5: TWO[0] } } } });
    assert.equal(await drawer._getPrinter(), TWO[0]);
});

test('drawer: an unsaved choice stands in for the missing printer it replaced', async () => {
    const cookies = {};
    const config = { registerMappings: { 5: 'Citizen CBM1000 TYPE II' } };
    await setup({ cookies, config, printers: TWO, picker: second }).drawer._getPrinter();
    assert.equal(await setup({ cookies, config, printers: TWO }).drawer._getPrinter(), TWO[1]);
});

test('drawer: staff who may not save are not offered it, and nothing is saved', async () => {
    let seen;
    const { drawer, win } = setup({
        printers: TWO,
        config: { canSavePrinter: 0 },
        picker: async (printers, options) => { seen = { ...options }; return { printer: printers[0], save: true }; }
    });
    await drawer._getPrinter();
    assert.equal(seen.canSave, false);
    assert.equal(win.fetchCalls.length, 0);
});

test('change printer: saves the new choice and opens the drawer with it', async () => {
    let seen;
    const { drawer, win } = setup({
        printers: TWO,
        config: { pcPrinterOverrides: { pc1: { 5: TWO[0] } } },
        picker: async (printers, options) => { seen = { ...options }; return { printer: printers[1], save: true }; }
    });
    let opened = 0;
    drawer.auth = { setupSecurity() {} };
    drawer.availability.ensureConnected = async () => {};
    drawer.openDrawer = async () => { opened++; assert.equal(await drawer._getPrinter(), TWO[1]); };
    await drawer.changePrinter();
    assert.deepEqual(seen, { change: true, current: TWO[0] });
    assert.equal(win.fetchCalls[0].body.printer, TWO[1]);
    assert.equal(opened, 1);
});

test('change printer: a refused save is reported and the drawer is not opened', async () => {
    const { drawer, win } = setup({ printers: TWO, picker: async (p) => ({ printer: p[1], save: true }) });
    const warnings = [];
    let opened = 0;
    drawer.auth = { setupSecurity() {} };
    drawer.availability.ensureConnected = async () => {};
    drawer.messaging = { showWarning: (m) => warnings.push(m) };
    drawer.openDrawer = async () => { opened++; };
    win.fetch = async () => ({ ok: false });
    await drawer.changePrinter();
    assert.equal(opened, 0);
    assert.match(warnings[0], /could not be saved/);
});

for (const [can, expected] of [[1, ['qz-open-drawer', 'qz-change-printer']], [0, ['qz-open-drawer']]]) {
    test(`toolbar: "Change printer" is ${can ? 'on the right for those who may save' : 'hidden otherwise'}`, () => {
        const { win, drawer } = setup({ config: { canSavePrinter: can } });
        const el = () => ({ children: [], setAttribute() {}, addEventListener() {},
            appendChild(c) { this.children.push(c); } });
        win.document.createElement = el;
        win.document.createTextNode = () => ({});
        vm.runInContext(fs.readFileSync(path.join(JS_DIR, 'qz-pos-toolbar.js'), 'utf8'), win);

        const buttons = new win.QZPosToolbar(drawer)._createToolbarElement().children;
        assert.deepEqual(buttons.map((b) => b.id), expected);
        if (can) assert.match(buttons[1].className, /\bms-auto\b/);
    });
}

test('drawer: picker choice with "Remember" ticked is saved for this PC', async () => {
    const { drawer, win } = setup({
        printers: ['BIXOLON SRP-350plus', 'BIXOLON SRP-350plusIII'],
        picker: async (printers) => ({ printer: printers[0], save: true })
    });
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350plus');
    assert.equal(win.fetchCalls.length, 1);
    assert.match(win.fetchCalls[0].url, /\/set-pc-printer$/);
    const { pc_id: id, ...body } = win.fetchCalls[0].body;
    assert.match(id, /^[0-9a-f]{16}$/);
    assert.deepEqual(body, { hostname: 'pc1', register_id: '5', printer: 'BIXOLON SRP-350plus' });
    assert.deepEqual(win.qzConfig.registerMappings, {}, 'the register-wide mapping is never modified');
});

test('drawer: with no supported printers the OS default is used', async () => {
    const { drawer } = setup({ printers: ['HP LaserJet'], def: 'HP LaserJet' });
    assert.equal(await drawer._getPrinter(), 'HP LaserJet');
});

// A minimal DOM, and a Bootstrap modal that hides at once
function renderPicker(printers, options) {
    const { win } = setup();
    const made = [];
    const el = (tag) => {
        const e = { tag, style: {}, children: [], attrs: {}, listeners: {},
            setAttribute(k, v) { this.attrs[k] = v; },
            appendChild(c) { this.children.push(c); c.parentNode = this; return c; },
            removeChild(c) { this.children.splice(this.children.indexOf(c), 1); },
            addEventListener(ev, fn) { this.listeners[ev] = fn; },
            focus() {} };
        made.push(e);
        return e;
    };
    win.document.createElement = el;
    win.document.body = el('body');
    const modals = [];
    win.bootstrap = { Modal: function(element, settings) {
        modals.push(this);
        this.settings = settings;
        this.show = () => { this.shown = true; };
        this.hide = () => element.listeners['hidden.bs.modal']();
        this.dispose = () => { this.disposed = true; };
    } };

    const result = new win.QZPrinterPicker().pick(printers, options);
    result.catch(() => {});
    const byClass = (name) => made.filter((e) => (e.className || '').split(' ').includes(name));
    const button = (text) => made.find((e) => e.tag === 'button' && e.textContent === text);
    return {
        win, result, byClass, button, modal: modals[0],
        checkbox: made.find((e) => e.tag === 'input'),
        select: made.find((e) => e.tag === 'select'),
        intro: made.find((e) => e.tag === 'p').textContent
    };
}

test('picker: is a standard Koha modal', () => {
    const { byClass, modal, win } = renderPicker(['A', 'B']);
    for (const part of ['modal', 'modal-dialog', 'modal-content', 'modal-header', 'modal-title', 'btn-close', 'modal-body', 'modal-footer']) {
        assert.equal(byClass(part).length, 1, part);
    }
    assert.equal(modal.shown, true);
    assert.equal(modal.settings.backdrop, 'static', 'a stray click does not dismiss it');
    assert.equal(win.document.body.children.length, 1);
});

test('picker: confirming resolves with the choice and removes the modal', async () => {
    const { result, button, select, checkbox, modal, win } = renderPicker(['A', 'B']);
    select.value = 'B';
    checkbox.checked = true;
    button('Open drawer').listeners.click();
    assert.deepEqual({ ...await result }, { printer: 'B', save: true });
    assert.equal(win.document.body.children.length, 0);
    assert.equal(modal.disposed, true);
});

test('picker: closing by the X, Cancel or Escape cancels', async () => {
    const { result, button, byClass, modal } = renderPicker(['A', 'B']);
    assert.equal(byClass('btn-close')[0].attrs['data-bs-dismiss'], 'modal');
    assert.equal(button('Cancel').attrs['data-bs-dismiss'], 'modal');
    modal.hide(); // what Bootstrap does for any of the three
    await assert.rejects(result, /PRINTER_SELECTION_CANCELLED/);
});

test('picker: the "Remember" checkbox is unticked by default', () => {
    const { checkbox, intro } = renderPicker(['A', 'B']);
    assert.equal(checkbox.checked, false);
    assert.match(intro, /More than one supported printer/);
});

test('picker: replacing a missing printer says so and ticks "Remember"', () => {
    const { checkbox, intro } = renderPicker(['A'], { missing: 'Old Printer' });
    assert.equal(checkbox.checked, true);
    assert.match(intro, /"Old Printer" was not found/);
});

test('picker: no "Remember" box for staff who may not save', () => {
    assert.equal(renderPicker(['A', 'B'], { canSave: false }).checkbox, undefined);
});

test('picker: changing printer saves without a "Remember" box', () => {
    const { checkbox, intro } = renderPicker(['A', 'B'], { change: true, current: 'B' });
    assert.equal(checkbox, undefined);
    assert.match(intro, /saved for this PC/);
});

test('availability: an unavailable verdict expires after the cooldown', () => {
    const { win, availability } = setup();
    let now = 1000000;
    vm.runInContext('Date.now = () => globalThis.__now', Object.assign(win, { __now: now }));

    availability.markUnavailable();
    assert.equal(availability.isAvailable(), false, 'fast-fails right after a failure');

    win.__now = now + 29000;
    assert.equal(availability.isAvailable(), false, 'still within the cooldown');

    win.__now = now + 31000;
    assert.equal(availability.isAvailable(), undefined, 'unknown again once the cooldown has passed, so a reconnect is attempted');
});

test('availability: an available verdict does not expire', () => {
    const { win, availability } = setup();
    vm.runInContext('Date.now = () => globalThis.__now', Object.assign(win, { __now: 0 }));
    availability._setAvailable(true);
    win.__now = 10 * 60 * 1000;
    assert.equal(availability.isAvailable(), true);
});

test('drawer: failures are classified for diagnostics', () => {
    const { drawer } = setup();
    assert.equal(drawer._drawerFailureType(new Error('Unable to establish connection with printer service')), 'connection');
    assert.equal(drawer._drawerFailureType(new Error("Cannot find printer with name 'X'")), 'printer_not_found');
    assert.equal(drawer._drawerFailureType(new Error('WebSocket closed')), 'websocket');
    assert.equal(drawer._drawerFailureType(new Error('boom')), 'error');
});

// The PC hostname lookup is optional and must never stop the drawer. Before
// QZ Tray 2.2.2 the library's hostname() can stay pending for ever.
for (const [version, asks] of [['2.1.0', false], ['2.2.1', false], ['2.2.2', true], ['2.2.4-SNAPSHOT', true], ['2.3.0', true]]) {
    test(`hostname lookup on QZ ${version}: ${asks ? 'asked' : 'skipped'}`, async () => {
        const { win, drawer } = setup();
        let calls = 0;
        win.state.version = version;
        win.qz.networking.hostname = async () => { calls++; return 'PC1'; };
        assert.equal(await drawer._getHostname(), asks ? 'pc1' : '');
        assert.equal(calls, asks ? 1 : 0);
    });
}

const EPSON = 'EPSON TM-T88V Receipt';
const support = { _default: { bytes: [1] }, 'TM-T88V': { bytes: [2] }, 'Bixolon SRP-350': { bytes: [3] } };
const scenarios = [
    ['system default', {}, [EPSON, 'Fax'], EPSON],
    ['explicit printer', { registerMappings: { 5: EPSON } }, [EPSON, 'Bixolon SRP-350plusIII'], EPSON],
    ['missing printer', { registerMappings: { 5: 'Bixolon SRP-350plusIII' } }, ['Fax'], null],
    ['(Copy N)', { registerMappings: { 5: EPSON } }, [EPSON + ' (Copy 1)'], EPSON + ' (Copy 1)'],
    ['multiple printers', {}, [EPSON, 'Bixolon SRP-350plusIII'], 'Bixolon SRP-350plusIII']
];
for (const [name, config, printers, expected] of scenarios) {
    for (const [mode, version, lookup] of [
        ['old QZ, lookup would hang', '2.2.1', () => new Promise(() => {})],
        ['new QZ, lookup never answers', '2.2.4', () => new Promise(() => {})],
        ['new QZ, lookup rejects', '2.2.4', async () => { throw new Error('denied'); }]
    ]) {
        test(`${name}: ${mode}`, { timeout: 5000 }, async () => {
            const { win, drawer } = setup({
                printers,
                config: Object.assign({ printerSupport: support }, config),
                picker: async (p) => ({ printer: p[1], save: false })
            });
            win.state.version = version;
            win.qz.networking.hostname = lookup;
            if (expected === null) {
                await assert.rejects(drawer._getPrinter(), /Printer not found/);
            } else {
                assert.equal(await drawer._getPrinter(), expected);
            }
        });
    }
}

/* QZ Tray version in diagnostics */

const bodies = (win, suffix) => win.fetchCalls.filter((c) => c.url.endsWith(suffix)).map((c) => c.body);
const settle = () => new Promise((r) => setTimeout(r, 20));

function diagnosticsSetup(extra) {
    const s = setup(extra);
    s.win.console = { log() {}, warn() {}, error() {} };
    s.win.navigator = { userAgent: 'test' };
    s.win.location = { pathname: '/pos/pay.pl' };
    s.win.qz.websocket = { isActive: () => true };
    return s;
}

test('getQZVersion: reports the connected version, or nothing', async () => {
    const { win, availability } = diagnosticsSetup();
    win.state.version = '2.2.1';
    assert.equal(await availability.getQZVersion(), '2.2.1');
    win.qz.api.getVersion = async () => { throw new Error('nope'); };
    assert.equal(await availability.getQZVersion(), '');
    win.qz.websocket.isActive = () => false;
    win.qz.api.getVersion = async () => '2.2.4';
    assert.equal(await availability.getQZVersion(), '', 'not connected');
});

test('getQZVersion: gives up if QZ never answers', { timeout: 5000 }, async () => {
    const { win, availability } = diagnosticsSetup();
    win.qz.api.getVersion = () => new Promise(() => {});
    assert.equal(await availability.getQZVersion(), '');
});

test('failure diagnostics include the QZ Tray version when connected', async () => {
    const { win, availability } = diagnosticsSetup();
    win.state.version = '2.2.1';
    availability.logDiagnostic({ category: 'drawer', error: new Error('x') });
    await settle();
    assert.equal(bodies(win, '/log-connection')[0].qz_version, '2.2.1');
    assert.match(bodies(win, '/log-connection')[0].pc_id, /^[0-9a-f]{16}$/);

    win.qz.websocket.isActive = () => false;
    availability.logDiagnostic({ category: 'connection', error: new Error('x') });
    await settle();
    assert.equal('qz_version' in bodies(win, '/log-connection')[1], false);
});

test('a hostname lookup that fails is recorded', async () => {
    const { win, drawer } = diagnosticsSetup({ hostname: null });
    assert.equal(await drawer._getHostname(), '');
    await settle();
    const sent = bodies(win, '/log-connection');
    assert.equal(sent.length, 1);
    assert.equal(sent[0].category, 'hostname');
});

function loadIntegration(win, availability, drawer, config) {
    for (const name of ['QZTransactionLock', 'QZAuth', 'QZPageDetector', 'QZButtonManager', 'QZPosToolbar']) {
        win[name] = function() {};
    }
    win.document = { readyState: 'loading', addEventListener() {}, getElementById: () => null, querySelector: () => null };
    vm.runInContext(fs.readFileSync(path.join(JS_DIR, 'qz-tray-integration.js'), 'utf8'), win);
    Object.assign(win.QZTrayIntegration, { availability, drawer, config, auth: { setupSecurity() {} } });
    return win.QZTrayIntegration;
}

for (const [version, hostname] of [['2.2.4', 'pc1'], ['2.2.1', undefined]]) {
    test(`printer discovery reports QZ ${version} ${hostname ? 'with' : 'without'} a hostname`, async () => {
        const { win, availability, drawer, config } = diagnosticsSetup({ printers: ['Fax'] });
        win.state.version = version;
        loadIntegration(win, availability, drawer, config).discoverPrinters();
        await settle();
        const sent = bodies(win, '/log-printer')[0];
        assert.equal(sent.qz_version, version);
        assert.equal(sent.hostname, hostname);
        assert.match(sent.pc_id, /^[0-9a-f]{16}$/);
        assert.equal(JSON.stringify(sent.printers), '["Fax"]');
    });
}

/* "Please update QZ Tray" notice */

function fakeDocument() {
    const make = (tag) => ({
        tag, children: [], listeners: {}, attrs: {}, textContent: '', parentNode: null,
        setAttribute(k, v) { this.attrs[k] = v; },
        addEventListener(k, f) { this.listeners[k] = f; },
        appendChild(c) { c.parentNode = this; this.children.push(c); return c; },
        insertBefore(c) { c.parentNode = this; this.children.unshift(c); return c; },
        removeChild(c) { this.children.splice(this.children.indexOf(c), 1); c.parentNode = null; },
        get firstChild() { return this.children[0] || null; }
    });
    const main = make('main');
    const find = (el, id) => (el.id === id ? el : el.children.map((c) => find(c, id)).find(Boolean) || null);
    return { main, body: make('body'), createElement: make, querySelector: () => main, getElementById: (id) => find(main, id) };
}

const text = (el) => el.textContent + el.children.map(text).join('');

function noticeSetup(store) {
    const s = setup();
    const document = fakeDocument();
    s.win.document = document;
    s.win.localStorage = {
        getItem: (k) => (k in store ? store[k] : null),
        setItem: (k, v) => { store[k] = String(v); }
    };
    return Object.assign(s, { document, messaging: new s.win.QZMessaging(s.config) });
}

test('update notice: names the installed version and is not duplicated', () => {
    const { document, messaging } = noticeSetup({});
    messaging.showUpdateNotice('2.2.1');
    messaging.showUpdateNotice('2.2.1');
    assert.equal(document.main.children.length, 1);
    assert.match(text(document.main), /QZ Tray 2\.2\.1.*out of date/);
    assert.match(text(document.main), /2\.2\.2 or later/);
});

test('update notice: dismissing hides it for the rest of the day only', () => {
    const store = {};
    const first = noticeSetup(store);
    first.messaging.showUpdateNotice('2.2.1');
    const close = first.document.main.children[0].children.find((c) => c.tag === 'button');
    close.listeners.click();
    assert.equal(first.document.main.children.length, 0);

    const sameDay = noticeSetup(store);
    sameDay.messaging.showUpdateNotice('2.2.1');
    assert.equal(sameDay.document.main.children.length, 0);

    store.qzUpdateNoticeDismissed = 'Mon Jan 01 2001';
    const later = noticeSetup(store);
    later.messaging.showUpdateNotice('2.2.1');
    assert.equal(later.document.main.children.length, 1);
});

test('update notice: still shown when browser storage is blocked', () => {
    const { win, document, messaging } = noticeSetup({});
    win.localStorage = { getItem() { throw new Error('blocked'); }, setItem() { throw new Error('blocked'); } };
    messaging.showUpdateNotice('2.2.1');
    assert.equal(document.main.children.length, 1);
    document.main.children[0].children.find((c) => c.tag === 'button').listeners.click();
    assert.equal(document.main.children.length, 0);
});

for (const [version, shown] of [['2.1.0', true], ['2.2.1', true], ['2.2.2', false], ['2.2.4', false], ['', false]]) {
    test(`page load with QZ ${version || 'version unknown'}: notice ${shown ? 'shown' : 'not shown'}`, async () => {
        const { win, availability, drawer, config, document, messaging } = noticeSetup({});
        win.qz.websocket = { isActive: () => true };
        win.state.version = version || undefined;
        win.qz.api.getVersion = async () => version;
        const integration = loadIntegration(win, availability, drawer, config);
        win.document = document;
        integration.messaging = messaging;
        await integration.checkQZVersion();
        assert.equal(document.main.children.length, shown ? 1 : 0);
    });
}

/* PC identity */

test('identity: stable ID, empty when storage is blocked', () => {
    const { win } = setup();
    const id = win.QZIdentity.getId();
    assert.match(id, /^[0-9a-f]{16}$/);
    assert.equal(win.QZIdentity.getId(), id);
    win.localStorage = { getItem() { throw new Error('x'); }, setItem() { throw new Error('x'); } };
    assert.equal(win.QZIdentity.getId(), '');
    assert.equal('pc_id' in win.QZIdentity.report({}), false);
});

test('lookup order: hostname, then browser ID, then register default', () => {
    const { config } = setup({
        store: { qzPcId: 'a3f2a3f2a3f2a3f2' },
        config: { registerMappings: { 5: 'Default' }, pcPrinterOverrides: {
            pc1: { 5: 'By host' }, 'browser-a3f2a3f2a3f2a3f2': { 5: 'By ID' } } }
    });
    assert.equal(config.getPrinter('PC1'), 'By host');
    assert.equal(config.getPrinter(''), 'By ID');
    delete config.pcPrinterOverrides['browser-a3f2a3f2a3f2a3f2'];
    assert.equal(config.getPrinter(''), 'Default');
});

test('a PC with no hostname can remember a printer', async () => {
    const { drawer, win } = setup({ store: { qzPcId: 'a3f2a3f2a3f2a3f2' }, hostname: null, printers: ['Bixolon SRP-350', 'Bixolon SRP-350plus'], picker: async (p) => ({ printer: p[0], save: true }) });
    await drawer._getPrinter();
    assert.equal(win.fetchCalls.at(-1).body.pc_id, 'a3f2a3f2a3f2a3f2');
});

test('blocked storage does not stop the drawer', async () => {
    const { drawer, win } = setup({ printers: ['Bixolon SRP-350'] });
    win.localStorage = { getItem() { throw new Error('x'); }, setItem() { throw new Error('x'); } };
    assert.equal(await drawer._getPrinter(), 'Bixolon SRP-350');
});

test('the last known hostname is reused when it cannot be looked up', async () => {
    const { drawer, win } = setup();
    assert.equal(await drawer._getHostname(), 'pc1');
    drawer._hostname = '';
    win.qz.networking.hostname = async () => { throw new Error('nope'); };
    assert.equal(await drawer._getHostname(), 'pc1');
    drawer._hostname = '';
    win.state.version = '2.2.1';
    assert.equal(await drawer._getHostname(), 'pc1');
});

test('a PC with no printers still reports that it connected', async () => {
    const { win, availability, drawer, config } = diagnosticsSetup({ printers: [] });
    loadIntegration(win, availability, drawer, config).discoverPrinters();
    await settle();
    assert.equal(JSON.stringify(bodies(win, '/log-printer')[0].printers), '[]');
});

test('blocked storage: the hostname QZ reports is still sent with a saved choice', async () => {
    const { drawer, win } = setup({ printers: ['Bixolon SRP-350', 'Bixolon SRP-350plus'], picker: async (p) => ({ printer: p[0], save: true }) });
    win.localStorage = { getItem() { throw new Error('x'); }, setItem() { throw new Error('x'); } };
    await drawer._getPrinter();
    assert.equal(win.fetchCalls.at(-1).body.hostname, 'pc1');
});

test('settings page: browsers must not restore old dropdown values on reload', () => {
    const template = fs.readFileSync(path.join(JS_DIR, '..', 'templates', 'configure.tt'), 'utf8');
    assert.match(template, /<form[^>]*id="qz-config"[^>]*autocomplete="off"/);
});

// Openings with no payment: the drawer, then the record of it
function noSale(config, failure) {
    const made = setup({ config: Object.assign({ recordOpenings: 1 }, config) });
    const { win, drawer } = made;
    win.document.querySelector = (s) => (s === 'meta[name="csrf-token"]' ? { getAttribute: () => 'tok' } : null);
    win.sent = [];
    win.fetch = async (url, init) => {
        win.sent.push({ url, headers: init.headers, body: JSON.parse(init.body) });
        return { ok: true };
    };
    drawer.openDrawer = async () => { if (failure) throw new Error(failure); };
    return made;
}

test('opening: recorded after the drawer command, with the CSRF token', async () => {
    const { win, drawer } = noSale();

    assert.equal(await drawer.openForNoSale('button'), 'recorded');
    assert.match(win.sent[0].url, /\/record-opening$/);
    assert.equal(win.sent[0].headers['CSRF-TOKEN'], 'tok');
    assert.deepEqual(win.sent[0].body, { register_id: '5', source: 'button', sent: true });
});

test('opening: nothing is sent when recording is off', async () => {
    const { win, drawer } = noSale({ recordOpenings: 0 });

    assert.equal(await drawer.openForNoSale('button'), 'off');
    assert.equal(win.sent.length, 0);
});

test('opening: a failed drawer command is recorded as failed and still reported', async () => {
    const { win, drawer } = noSale({}, 'Unable to find printer');

    await assert.rejects(drawer.openForNoSale('zero_sale'), /Unable to find printer/);
    assert.deepEqual(win.sent[0].body, { register_id: '5', source: 'zero_sale', sent: false });
});

for (const reason of ['PRINTER_SELECTION_CANCELLED', 'Operation already in progress']) {
    test(`opening: "${reason}" is not an attempt, so is not recorded`, async () => {
        const { win, drawer } = noSale({}, reason);

        await assert.rejects(drawer.openForNoSale('button'));
        assert.equal(win.sent.length, 0);
    });
}

test('opening: a refused or unreachable server is reported, not thrown', async () => {
    const { win, drawer } = noSale();

    win.fetch = async () => ({ ok: false });
    assert.equal(await drawer.openForNoSale('button'), 'failed');
    win.fetch = async () => { throw new Error('offline'); };
    assert.equal(await drawer.openForNoSale('button'), 'failed');
});

test('opening: with no register there is nothing to record against', async () => {
    const { win, drawer } = noSale({ currentRegister: '' });

    assert.equal(await drawer.openForNoSale('button'), 'failed');
    assert.equal(win.sent.length, 0);
});

test('change printer: the test opening is recorded', async () => {
    const { win, drawer } = noSale();
    win.state.printers = TWO;
    drawer.picker = { pick: async () => ({ printer: TWO[1], save: true }) };
    drawer.auth = { setupSecurity() {} };
    drawer.availability.ensureConnected = async () => {};
    drawer._savePcPrinter = async () => true;

    await drawer.changePrinter();

    assert.equal(win.sent[0].body.source, 'printer');
});

function toolbar(config) {
    const { win, drawer } = setup({ config });
    const el = () => ({ children: [], setAttribute() {}, addEventListener(type, fn) { this.onclick = fn; },
        appendChild(c) { this.children.push(c); }, insertBefore(c) { this.children.unshift(c); } });
    win.document.createElement = el;
    win.document.createTextNode = () => ({});
    vm.runInContext(fs.readFileSync(path.join(JS_DIR, 'qz-pos-toolbar.js'), 'utf8'), win);
    return { win, drawer, bar: new win.QZPosToolbar(drawer) };
}

test('toolbar: a hidden "Open cash drawer" button leaves "Change printer"', () => {
    const buttons = toolbar({ drawerButton: 'hidden' }).bar._createToolbarElement().children;
    assert.deepEqual(buttons.map((b) => b.id), ['qz-change-printer']);
});

test('toolbar: with no buttons to show, none is added to the page', () => {
    const { win, bar } = toolbar({ drawerButton: 'hidden', canSavePrinter: 0 });
    let added = 0;
    win.document.querySelectorAll = () => [{ textContent: 'Point of sale', parentNode: { insertBefore: () => added++ } }];

    bar._createToolbar();

    assert.equal(added, 0);
});

for (const [style, expected] of [['normal', 'btn btn-default'], ['small', 'btn btn-link btn-sm']]) {
    test(`toolbar: the ${style} button keeps its style, and records its openings`, async () => {
        const { drawer, bar } = toolbar({ drawerButton: style });
        const warnings = [];
        const sources = [];
        drawer.messaging = { showWarning: (m) => warnings.push(m) };
        drawer.openForNoSale = async (source) => { sources.push(source); return 'failed'; };
        const button = bar._createToolbarElement().children[0];
        assert.equal(button.className, expected);

        const timer = global.setTimeout;
        bar.openDrawerButton = button;
        button.onclick({ preventDefault() {} });
        await new Promise((resolve) => timer(resolve, 2100));

        assert.deepEqual(sources, ['button']);
        assert.match(warnings[0], /may not have been recorded/);
        assert.equal(button.className, expected);
    });
}
