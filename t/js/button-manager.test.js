'use strict';

// Tests for the drawer buttons that replace Koha's own submit buttons. Run with:
//
//   npm run test:js

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const JS_DIR = path.join(__dirname, '..', '..', 'Koha', 'Plugin', 'Com', 'OpenFifth', 'QZTray', 'js');

// Let the drawer promise chain and any zero-length timers finish
const settle = () => new Promise((resolve) => setTimeout(resolve, 10));

function element() {
    const listeners = [];
    return {
        style: {},
        className: '',
        setAttribute() {},
        addEventListener(type, fn) { if (type === 'click') listeners.push(fn); },
        click() { listeners.forEach((fn) => fn({ preventDefault() {}, stopPropagation() {} })); },
        closest: () => null
    };
}

/**
 * A page with one of Koha's payment buttons, replaced by the plugin.
 *
 * @param {object}  opts
 * @param {string}  opts.page       script the page is served by
 * @param {boolean} opts.autoSubmit the auto-submit setting
 * @param {boolean} opts.inForm     whether Koha's button sits in a form
 * @param {string}  opts.total      value of the POS "Total" field
 * @param {string}  opts.tendered   value of the POS "Amount being paid" field
 * @param {number}  opts.items      number of lines in the POS sale
 * @param {boolean} opts.block      the "block zero-total sales" setting
 * @param {string}  opts.record     what recording an opening comes to
 * @param {string}  opts.type       selected payment type
 * @param {string}  opts.field      name of the payment type dropdown
 * @param {Array}   opts.noDrawer   payment types set not to open the drawer
 */
function setup(opts) {
    opts = Object.assign({ page: 'pos/pay.pl', autoSubmit: false, inForm: true, total: '1.50', tendered: '0', items: 1, block: false, record: 'off',
        type: 'CASH', field: 'payment_type', noDrawer: [] }, opts);
    const state = { drawerOpens: 0, sources: [], submits: 0, warnings: [], successes: [], valid: true,
        total: opts.total, items: opts.items, drawerError: null };
    const tendered = { value: opts.tendered };
    // Koha's DataTable of the items being sold
    const saleTable = {
        rows: () => ({ count: () => state.items }),
        clear: () => ({ draw: () => { state.items = 0; } })
    };
    const inserted = [];

    const form = {
        reportValidity: () => state.valid,
        querySelectorAll: () => [],
        querySelector: (selector) => {
            if (selector.includes(`select[name="${opts.field}"]`)) return { value: opts.type };
            if (selector === '[name="paid"]') return { value: state.total };
            return selector === '[name="tendered"]' ? tendered : null;
        }
    };
    const original = element();
    original.type = 'submit';
    original.closest = () => (opts.inForm ? form : null);
    original.parentNode = { insertBefore: (node) => inserted.push(node) };
    original.addEventListener('click', () => { state.submits++; });

    // Koha's "change to give" pop-up and its "Yes" button
    const modal = element();
    const yes = element();
    const byId = { confirm_change_form: modal, modal_submit: yes };
    const win = {
        jQuery: (el) => ({
            modal: (action) => { if (el === modal) state.popup = action; },
            DataTable: el === '#sale' ? () => saleTable : undefined
        }),
        console: { log() {}, warn() {}, error() {} },
        setTimeout,
        location: { href: 'https://koha.example.org/cgi-bin/koha/' + opts.page },
        qzConfig: { autoSubmitAfterDrawer: opts.autoSubmit ? 1 : 0, currentRegister: '1',
            blockZeroSales: opts.block ? 1 : 0, noDrawerPaymentTypes: opts.noDrawer },
        document: {
            createElement: element,
            getElementById: (id) => byId[id] || null,
            querySelector: (selector) => {
                if (selector === '#paid') return { value: state.total };
                return selector === '#tendered' ? tendered : null;
            },
            querySelectorAll: () => [original]
        }
    };
    win.window = win;
    vm.createContext(win);
    for (const f of ['qz-transaction-lock.js', 'qz-page-detector.js', 'qz-button-manager.js']) {
        vm.runInContext(fs.readFileSync(path.join(JS_DIR, f), 'utf8'), win, { filename: f });
    }

    const drawer = {
        availability: { isAvailable: () => true },
        messaging: {
            showWarning: (message) => state.warnings.push(message),
            showSuccess: (message) => state.successes.push(message)
        },
        openDrawer: () => {
            state.drawerOpens++;
            return state.drawerError ? Promise.reject(state.drawerError) : Promise.resolve();
        },
        openForNoSale: (source) => {
            state.sources.push(source);
            return drawer.openDrawer().then(() => opts.record);
        }
    };
    const detector = new win.QZPageDetector();
    // One config per page is enough: every selector resolves to the one fake button
    const configs = detector.detectCurrentPage().slice(0, 1);
    detector.detectCurrentPage = () => configs;
    new win.QZButtonManager(drawer, detector).initialize();

    const drawerButton = inserted[1];
    const shown = (el) => el.style.display !== 'none';

    return {
        state,
        tendered,
        pressYes: async () => { yes.click(); await settle(); },
        pressConfirm: async () => { drawerButton.click(); await settle(); },
        pressCommit: async () => { original.click(); await settle(); },
        buttons: () => ({ confirm: shown(drawerButton), commit: shown(original) })
    };
}

test('the drawer button comes back after a payment is committed', async () => {
    const page = setup();

    await page.pressConfirm();
    assert.deepEqual(page.buttons(), { confirm: false, commit: true });

    await page.pressCommit();
    assert.deepEqual(page.buttons(), { confirm: true, commit: false });
});

test('auto-submit never shows "Commit payment", and each sale opens the drawer', async () => {
    const page = setup({ autoSubmit: true });

    await page.pressConfirm();
    assert.deepEqual(page.buttons(), { confirm: true, commit: false });

    await page.pressConfirm();
    assert.equal(page.state.drawerOpens, 2);
    assert.equal(page.state.submits, 2);
});

test('an invalid form keeps "Commit payment", so the drawer is not opened again', async () => {
    const page = setup();
    await page.pressConfirm();

    page.state.valid = false;
    await page.pressCommit();

    assert.deepEqual(page.buttons(), { confirm: false, commit: true });
});

test('cashup buttons outside a form are left as they were', async () => {
    const page = setup({ page: 'pos/register.pl', autoSubmit: true, inForm: false });

    await page.pressConfirm();

    assert.deepEqual(page.buttons(), { confirm: false, commit: true });
});

// "Open till" sales: Koha records nothing for a zero total, so the drawer is
// opened here and the form is never submitted
for (const autoSubmit of [true, false]) {
    test(`a zero sale opens the drawer and clears the sale (auto-submit ${autoSubmit})`, async () => {
        const page = setup({ autoSubmit, total: '0.00', tendered: '0.00' });

        await page.pressConfirm();

        assert.equal(page.state.drawerOpens, 1);
        assert.equal(page.state.submits, 0);
        assert.equal(page.state.items, 0);
        assert.equal(page.tendered.value, '');
        assert.match(page.state.successes[0], /Nothing was recorded/);
        assert.deepEqual(page.buttons(), { confirm: true, commit: false });
    });
}

for (const [record, list, message] of [
    ['off', 'successes', /Nothing was recorded/],
    ['recorded', 'successes', /opening was recorded/],
    ['failed', 'warnings', /may not have been recorded/]
]) {
    test(`a zero sale reports that recording was "${record}"`, async () => {
        const page = setup({ total: '0.00', record });

        await page.pressConfirm();

        assert.deepEqual(page.state.sources, ['zero_sale']);
        assert.equal(page.state.items, 0);
        assert.match(page.state[list][0], message);
    });
}

test('with zero-total sales blocked, the drawer stays shut and the sale stays', async () => {
    const page = setup({ autoSubmit: true, total: '0.00', block: true });

    await page.pressConfirm();

    assert.equal(page.state.drawerOpens, 0);
    assert.equal(page.state.submits, 0);
    assert.equal(page.state.items, 1);
    assert.match(page.state.warnings[0], /total is zero/);
});

test('a zero sale with money tendered is stopped, as a price is probably missing', async () => {
    const page = setup({ autoSubmit: true, total: '0.00', tendered: '5.00' });

    await page.pressConfirm();

    assert.equal(page.state.drawerOpens, 0);
    assert.equal(page.state.submits, 0);
    assert.equal(page.state.items, 1);
    assert.match(page.state.warnings[0], /price/);
});

test('a sale with no items opens no drawer and is not submitted', async () => {
    const page = setup({ autoSubmit: true, total: '0.00', items: 0 });

    await page.pressConfirm();

    assert.equal(page.state.drawerOpens, 0);
    assert.equal(page.state.submits, 0);
    assert.match(page.state.warnings[0], /no items/);
});

test('a zero sale is kept if the drawer fails to open, and can be retried', async () => {
    const page = setup({ autoSubmit: true, total: '0.00' });
    page.state.drawerError = new Error('Unable to find printer');

    await page.pressConfirm();

    assert.equal(page.state.items, 1);
    assert.equal(page.state.submits, 0);
    assert.equal(page.state.successes.length, 0);
    assert.match(page.state.warnings[0], /could not be opened/);

    page.state.drawerError = null;
    await page.pressConfirm();

    assert.equal(page.state.drawerOpens, 2);
    assert.equal(page.state.items, 0);
});

test('closing the printer pop-up leaves a zero sale alone, without a warning', async () => {
    const page = setup({ total: '0.00' });
    page.state.drawerError = new Error('PRINTER_SELECTION_CANCELLED');

    await page.pressConfirm();

    assert.equal(page.state.items, 1);
    assert.equal(page.state.warnings.length, 0);
});

test('a corrected total goes through, including one with a thousands separator', async () => {
    const page = setup({ autoSubmit: true, total: '0.00', tendered: '1,250.00' });
    await page.pressConfirm();

    page.state.total = '1,250.00';
    await page.pressConfirm();

    assert.equal(page.state.drawerOpens, 1);
    assert.equal(page.state.submits, 1);
});

test('other payment pages are not checked for a POS total', async () => {
    const page = setup({ page: 'members/paycollect.pl', autoSubmit: true, total: '0.00' });

    await page.pressConfirm();

    assert.equal(page.state.drawerOpens, 1);
});

// Koha without bug 44009 leaves the pop-up open after "Yes", and with the
// backdrop made static only "No" would then close it
test('answering "Yes" to the change pop-up closes it', async () => {
    const page = setup();

    await page.pressYes();

    assert.equal(page.state.popup, 'hide');
});

// Which payment types open the drawer
for (const autoSubmit of [true, false]) {
    test(`an unticked payment type is submitted without the drawer (auto-submit ${autoSubmit})`, async () => {
        const page = setup({ autoSubmit, type: 'CARD', noDrawer: ['CARD'], tendered: '1.50' });

        await page.pressConfirm();

        assert.equal(page.state.drawerOpens, 0);
        assert.equal(page.state.submits, 1);
        assert.deepEqual(page.buttons(), { confirm: true, commit: false });
    });
}

test('a ticked payment type still opens the drawer', async () => {
    const page = setup({ autoSubmit: true, type: 'CASH', noDrawer: ['CARD'] });

    await page.pressConfirm();

    assert.equal(page.state.drawerOpens, 1);
    assert.equal(page.state.submits, 1);
});

test('with change to give, the drawer opens whatever the payment type', async () => {
    const page = setup({ autoSubmit: true, type: 'CARD', noDrawer: ['CARD'], tendered: '5.00' });

    await page.pressConfirm();

    assert.equal(page.state.drawerOpens, 1);
});

test('a zero sale opens the drawer whatever the payment type', async () => {
    const page = setup({ type: 'CARD', noDrawer: ['CARD'], total: '0.00' });

    await page.pressConfirm();

    assert.equal(page.state.drawerOpens, 1);
    assert.equal(page.state.submits, 0);
});

test('an invalid form is not submitted for an unticked type', async () => {
    const page = setup({ type: 'CARD', noDrawer: ['CARD'] });
    page.state.valid = false;

    await page.pressConfirm();

    assert.equal(page.state.submits, 0);
});

for (const [what, pageName, field] of [['payout', 'members/boraccount.pl', 'payout_type'],
    ['refund', 'pos/register.pl', 'refund_type']]) {
    test(`a ${what} of an unticked type does not open the drawer`, async () => {
        const page = setup({ page: pageName, field, type: 'CARD', noDrawer: ['CARD'] });

        await page.pressConfirm();

        assert.equal(page.state.drawerOpens, 0);
        assert.equal(page.state.submits, 1);
    });
}
