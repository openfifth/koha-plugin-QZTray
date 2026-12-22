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
 * @param {object}   opts.picker     picker stub: async (printers) => ({printer, save})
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
            autoRememberPcPrinter: 0,
            currentRegister: '5'
        }, opts.config || {})
    };
    win.window = win;
    win.document = { getElementById: () => null, querySelector: () => null };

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
    for (const f of ['qz-config.js', 'qz-messaging.js', 'qz-availability.js', 'qz-drawer.js', 'qz-printer-picker.js']) {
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

test('drawer fallback: ambiguous same-model printers fall through to a supported OS default', async () => {
    const { drawer } = setup({
        printers: ['BIXOLON SRP-350plus', 'BIXOLON SRP-350 (other)'],
        def: 'BIXOLON SRP-350plus',
        config: { registerMappings: { 5: 'BIXOLON SRP-350plusIII' } }
    });
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350plus');
});

test('drawer fallback: unsupported OS default is refused with a clear error', async () => {
    const { drawer, win } = setup({
        printers: ['HP LaserJet'],
        def: 'Microsoft Print to PDF',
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

test('drawer: a lone supported printer is used but NOT saved by default', async () => {
    const { drawer, win } = setup({ printers: ['BIXOLON SRP-350plus', 'HP LaserJet'] });
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350plus');
    assert.equal(win.fetchCalls.length, 0, 'nothing is persisted unless the admin enabled auto-remember');
});

test('drawer: a lone supported printer is saved for this PC only when auto-remember is on', async () => {
    const { drawer, win, config } = setup({
        printers: ['BIXOLON SRP-350plus'],
        config: { autoRememberPcPrinter: 1 }
    });
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350plus');
    assert.equal(win.fetchCalls.length, 1);
    assert.match(win.fetchCalls[0].url, /\/set-pc-printer$/);
    assert.deepEqual(win.fetchCalls[0].body, { hostname: 'pc1', register_id: '5', printer: 'BIXOLON SRP-350plus' });
    assert.equal(config.getPcPrinter('pc1', '5'), 'BIXOLON SRP-350plus', 'in-memory copy updated');
    assert.deepEqual(config.registerMappings, {}, 'the register-wide mapping is never modified');
});

test('drawer: auto-remember cannot save without a hostname', async () => {
    const { drawer, win } = setup({
        printers: ['BIXOLON SRP-350plus'],
        hostname: null,
        config: { autoRememberPcPrinter: 1 }
    });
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
    assert.equal(config.getPcPrinter('pc1', '5'), 'BIXOLON SRP-350plusIII', 'remembered for the rest of the page');
});

test('drawer: picker choice with "Remember" ticked is saved for this PC', async () => {
    const { drawer, win } = setup({
        printers: ['BIXOLON SRP-350plus', 'BIXOLON SRP-350plusIII'],
        picker: async (printers) => ({ printer: printers[0], save: true })
    });
    assert.equal(await drawer._getPrinter(), 'BIXOLON SRP-350plus');
    assert.equal(win.fetchCalls.length, 1);
    assert.match(win.fetchCalls[0].url, /\/set-pc-printer$/);
    assert.equal(win.fetchCalls[0].body.hostname, 'pc1');
});

test('drawer: with no supported printers the OS default is used', async () => {
    const { drawer } = setup({ printers: ['HP LaserJet'], def: 'HP LaserJet' });
    assert.equal(await drawer._getPrinter(), 'HP LaserJet');
});

test('picker: the "Remember" checkbox is unticked by default', async () => {
    const { win } = setup();
    const made = [];
    const el = (tag) => {
        const e = { tag, style: {}, children: [], attrs: {}, listeners: {},
            setAttribute(k, v) { this.attrs[k] = v; },
            appendChild(c) { this.children.push(c); c.parentNode = this; return c; },
            addEventListener(ev, fn) { this.listeners[ev] = fn; },
            focus() {} };
        made.push(e);
        return e;
    };
    win.document.createElement = el;
    win.document.body = el('body');

    new win.QZPrinterPicker().pick(['A', 'B']).catch(() => {});
    const checkbox = made.find((e) => e.tag === 'input');
    assert.ok(checkbox, 'checkbox rendered');
    assert.equal(checkbox.checked, false);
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
    ['missing printer', { registerMappings: { 5: 'Bixolon SRP-350plusIII' } }, [EPSON, 'Fax'], null],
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
    const s = setup(Object.assign({ config: { debugMode: true } }, extra));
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
        assert.equal(JSON.stringify(sent.printers), '["Fax"]');
    });
}
