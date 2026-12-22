# Till Settings Page Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the settings page with a Tills list (one row per branch + register + PC) and a Settings tab.

**Architecture:** A new pure Perl module, `QZTray/Tills.pm`, owns per-PC records, status, the page view model and applying admin changes; `QZTray.pm` only loads and stores JSON around it. The browser gets a persistent PC ID and sends it with every report. The page uses a hidden-attribute tab switch and native `<dialog>` elements, so it does not depend on any Bootstrap JavaScript version.

**Tech Stack:** Perl (Koha plugin, Template Toolkit), plain browser JavaScript, `node:test`, `Test::More`.

**Spec:** `docs/superpowers/specs/2026-12-22-till-settings-page-design.md`

## Global Constraints

- Koha 22.05 to 26.05; no dependency on a particular Bootstrap major version.
- Nothing in data collection may delay or block the drawer or a payment.
- QZ Tray reports a hostname only from 2.2.2, and only while connected.
- `register_printer_mappings` and `pc_printer_overrides` (`{key: {register_id: printer}}`) keep their shape.
- PC key: hostname when known, else `browser-<id>`, else `unidentified`.
- PCs not seen for 30 days are dropped; saved printer choices are not.
- Status order: `cannot_connect`, `update_qz` (< 2.2.2), `drawer_error` (last 7 days), `connected`; `not_seen` for a saved choice with no reports.
- UI copy: "Can't connect", "Update QZ Tray", "Drawer error", "Connected", "Not seen yet", "Automatic", "None", "not found on this PC", "Unnamed (xxxx)", "Unidentified PC", "This PC", "Forget this PC", "Collect till information", "Debug logging", "Only show problems".
- Licence header and style as in existing files. CHANGELOG entry under `[Unreleased]`.

## Review Focus

1. A named PC later fails to connect (no hostname in the report): it must stay on its own row, not create a second one.
2. A till saves a printer while an admin has the page open: saving the page must not overwrite it.
3. Browser storage blocked: the drawer still works and reports land on "Unidentified PC".
4. Malformed or hostile report values (bad ID, `<`, `|` in names, junk stored JSON): sanitised or ignored, never a broken page.
5. The same PC on two registers: two rows with independent printer choices.

## Running tests

- JavaScript: `npm run test:js`
- Perl (in a running KTD container `$C`):

```bash
docker exec $C sh -c 'rm -rf /tmp/qztest; mkdir /tmp/qztest'
tar -cf - Koha t package.json | docker exec -i $C sh -c 'tar -xf - -C /tmp/qztest --no-same-owner && chmod -R a+rX /tmp/qztest'
printf 'export KOHA_PLUGIN_DIR=/tmp/qztest PERL5LIB=/kohadevbox/koha:/kohadevbox/koha/lib\nprove /tmp/qztest/t/*.t\n' | docker exec -i $C sh -c 'cat > /tmp/qztest/run.sh; chmod a+r /tmp/qztest/run.sh'
docker exec $C koha-shell kohadev -c 'sh /tmp/qztest/run.sh'
```

---

### Task 1: Per-PC records and status

**Files:**
- Create: `Koha/Plugin/Com/OpenFifth/QZTray/Tills.pm`
- Test: `t/tills.t`

**Interfaces:**
- Produces (plain functions in `Koha::Plugin::Com::OpenFifth::QZTray::Tills`; `$records` is `{branch}{register_id}{pc_key} = {hostname, pc_ids => {id => 1}, qz_version, printers => {name => {first_seen, last_seen}}, last_printers_report, last_connected, failures => {category => {count, first_seen, last_seen, failure_type, error_message, error_name, timeout_ms, printer, user_agent, page_url}}, last_seen}`):
  - `clean_pc_id($str) -> $str` — 8 to 32 of `[a-z0-9]`, else `''`.
  - `clean_hostname($str) -> $str` — same rules as today's `_sanitize_hostname`.
  - `clean_version($str) -> $str` — same rules as today's `_sanitize_qz_version`.
  - `needs_update($version) -> 0|1` — true below 2.2.2; false for `''`.
  - `record_report($records, $overrides, \%report) -> $pc_key`
  - `record_failure($records, $overrides, \%failure) -> $pc_key`
    Both take `branch, register_id ('none' if empty), pc_id, hostname, qz_version, now`. A report also takes `printers` (arrayref, may be empty); a failure takes `category` and the failure fields.
  - `prune($records, $now)`
  - `status($pc_record, $now) -> 'cannot_connect'|'update_qz'|'drawer_error'|'connected'|'not_seen'`

Key resolution: hostname if given; else the existing record on that branch and register whose `pc_ids` holds `pc_id`; else `browser-<id>`; else `unidentified`. When a hostname arrives and `browser-<id>` exists on that register, merge it into the hostname record (newest values win) and move `$overrides->{"browser-<id>"}{register_id}` to the hostname unless the hostname already has one; delete the browser entry.

- [ ] **Step 1: Write the failing test** `t/tills.t`

```perl
use Modern::Perl;
use Test::More;
my $dir = $ENV{KOHA_PLUGIN_DIR} || '.';
unshift @INC, $dir;
require_ok('Koha::Plugin::Com::OpenFifth::QZTray::Tills');
my $T = 'Koha::Plugin::Com::OpenFifth::QZTray::Tills';
sub f { my $n = shift; no strict 'refs'; return &{"${T}::$n"}(@_) }

my $id  = 'a3f2a3f2a3f2a3f2';
my %at  = ( branch => 'CPL', register_id => 1, pc_id => $id );
my $now = 1_000_000_000;

subtest 'a named PC stays one row when it cannot connect' => sub {
    my ( $r, $o ) = ( {}, {} );
    is( f( 'record_report', $r, $o, { %at, hostname => 'TILL1', qz_version => '2.2.4', printers => ['Fax'], now => $now } ), 'till1' );
    is( f( 'record_failure', $r, $o, { %at, category => 'connection', error_message => 'x', now => $now + 5 } ), 'till1' );
    is_deeply( [ keys %{ $r->{CPL}{1} } ], ['till1'] );
    is( f( 'status', $r->{CPL}{1}{till1}, $now + 6 ), 'cannot_connect' );
    f( 'record_report', $r, $o, { %at, hostname => 'till1', qz_version => '2.2.4', printers => [], now => $now + 10 } );
    is( f( 'status', $r->{CPL}{1}{till1}, $now + 11 ), 'connected' );
};

subtest 'unnamed row merges into the hostname row with its choice' => sub {
    my ( $r, $o ) = ( {}, { "browser-$id" => { 1 => 'Printer A' } } );
    is( f( 'record_report', $r, $o, { %at, qz_version => '2.2.1', printers => ['Printer A'], now => $now } ), "browser-$id" );
    is( f( 'status', $r->{CPL}{1}{"browser-$id"}, $now ), 'update_qz' );
    f( 'record_report', $r, $o, { %at, hostname => 'till1', qz_version => '2.2.4', printers => ['Printer A'], now => $now + 1 } );
    is_deeply( [ keys %{ $r->{CPL}{1} } ], ['till1'] );
    is_deeply( $o, { till1 => { 1 => 'Printer A' } } );
    is( $r->{CPL}{1}{till1}{printers}{'Printer A'}{first_seen}, $now );
};

subtest 'an existing hostname choice wins over the browser one' => sub {
    my ( $r, $o ) = ( {}, { "browser-$id" => { 1 => 'Old' }, till1 => { 1 => 'Kept' } } );
    f( 'record_report', $r, $o, { %at, printers => [], now => $now } );
    f( 'record_report', $r, $o, { %at, hostname => 'till1', printers => [], now => $now } );
    is_deeply( $o, { till1 => { 1 => 'Kept' } } );
};

subtest 'no ID, bad values, no register' => sub {
    my ( $r, $o ) = ( {}, {} );
    is( f( 'record_failure', $r, $o, { branch => 'CPL', register_id => 1, pc_id => '<x>', category => 'connection', now => $now } ), 'unidentified' );
    is( f( 'clean_pc_id', 'short' ), '' );
    is( f( 'clean_version', '<b>' ), '' );
    f( 'record_report', $r, $o, { branch => 'CPL', register_id => '', pc_id => $id, printers => 'junk', now => $now } );
    ok( $r->{CPL}{none}{"browser-$id"} );
};

subtest 'drawer errors age out, old PCs are pruned' => sub {
    my ( $r, $o ) = ( {}, {} );
    f( 'record_report', $r, $o, { %at, qz_version => '2.2.4', printers => [], now => $now } );
    f( 'record_failure', $r, $o, { %at, category => 'drawer', now => $now } );
    my $pc = $r->{CPL}{1}{"browser-$id"};
    is( f( 'status', $pc, $now + 86_400 ),     'drawer_error' );
    is( f( 'status', $pc, $now + 8 * 86_400 ), 'connected' );
    f( 'prune', $r, $now + 31 * 86_400 );
    is_deeply( $r, {} );
};

done_testing;
```

- [ ] **Step 2: Run it** — expected FAIL: `Can't locate Koha/Plugin/Com/OpenFifth/QZTray/Tills.pm`.
- [ ] **Step 3: Implement the module.** No Koha dependencies. Non-arrayref `printers` is treated as empty. `last_connected` is set by reports only.
- [ ] **Step 4: Run it** — expected PASS.
- [ ] **Step 5: Commit** `feat: add per-PC till records and status`

### Task 2: Page view model and applying changes

**Files:**
- Modify: `Koha/Plugin/Com/OpenFifth/QZTray/Tills.pm`
- Test: `t/tills.t`

**Interfaces:**
- Consumes: Task 1 record shape and `status`.
- Produces:
  - `build_view(registers => [{id, name, branch_code, branch_name}], records => $records, overrides => $o, mappings => $m, is_supported => sub, now => $t) -> [ {code, name, registers => [ {id, name, default, default_options => [{name, missing}], pcs => [ {key, label, hostname, pc_ids => [..], status, problem, qz_version, saved, options => [{name, missing}], supported => [{name, last_seen}], unsupported => [..], failures => [..sorted by category], last_seen} ]} ]} ]`
    Branches sorted by name, registers by name, PCs by label. `label` is the hostname, `Unnamed (` + first four of the ID + `)`, or `Unidentified PC`. `problem` is true for the first three statuses. `options` are supported printers whose `last_seen == last_printers_report`, plus the saved one with `missing => 1` if absent. A saved choice with no record adds a `not_seen` PC. Records with register `none` appear under `{id => 'none', name => 'No register selected'}`. PCs older than 30 days are omitted.
  - `apply_changes(\%params, $mappings, $overrides) -> $changed_count` — params `default|<rid>` and `pc|<rid>|<pc_key>`, each with `orig|<name>`. Only values differing from `orig` are applied; empty deletes. `<rid>` must be digits, `<pc_key>` must match `[a-z0-9._-]+` and not be `unidentified`. Printer values have `[<>&"']` and control characters removed.

- [ ] **Step 1: Add failing tests**

```perl
subtest 'view' => sub {
    my ( $r, $o ) = ( {}, { till9 => { 1 => 'Gone' } } );
    f( 'record_report', $r, $o, { %at, printers => [ 'Good', 'Fax' ], now => $now } );
    f( 'record_report', $r, $o, { %at, register_id => 2, printers => ['Good'], now => $now } );
    my $view = f( 'build_view',
        registers => [ map { { id => $_, name => "R$_", branch_code => 'CPL', branch_name => 'Centre' } } 1, 2, 3 ],
        records => $r, overrides => $o, mappings => { 1 => 'Old default' },
        is_supported => sub { $_[0] ne 'Fax' }, now => $now );
    my ( $one, $two, $three ) = @{ $view->[0]{registers} };
    is_deeply( [ map { $_->{label} } @{ $one->{pcs} } ], [ 'till9', 'Unnamed (a3f2)' ] );
    is( $one->{pcs}[0]{status}, 'not_seen' );
    is_deeply( $one->{pcs}[1]{options}, [ { name => 'Good', missing => 0 } ] );
    is_deeply( $one->{default_options}, [ { name => 'Good', missing => 0 }, { name => 'Old default', missing => 1 } ] );
    is( scalar @{ $two->{pcs} }, 1 );
    is_deeply( $three->{pcs}, [] );
};

subtest 'apply_changes only applies what the admin changed' => sub {
    my $m = { 1 => 'Till saved' };
    my $o = { till1 => { 1 => 'Till picked' } };
    my $n = f( 'apply_changes', {
        'default|1'  => '',  'orig|default|1'  => '',      # unchanged on the page
        'pc|1|till1' => '',  'orig|pc|1|till1' => '',      # unchanged, till saved meanwhile
        'pc|2|till1' => 'New<', 'orig|pc|2|till1' => '',
        'pc|1|unidentified' => 'X', 'orig|pc|1|unidentified' => '',
        'pc|x|till1' => 'X', 'orig|pc|x|till1' => '',
    }, $m, $o );
    is( $n, 1 );
    is_deeply( $m, { 1 => 'Till saved' } );
    is_deeply( $o, { till1 => { 1 => 'Till picked', 2 => 'New' } } );
    f( 'apply_changes', { 'pc|1|till1' => '', 'orig|pc|1|till1' => 'Till picked' }, $m, $o );
    is_deeply( $o, { till1 => { 2 => 'New' } } );
};
```

- [ ] **Step 2: Run** — expected FAIL: `Undefined subroutine ... build_view`.
- [ ] **Step 3: Implement both functions.**
- [ ] **Step 4: Run** — expected PASS.
- [ ] **Step 5: Commit** `feat: build the till view and apply admin changes`

### Task 3: Server wiring

**Files:**
- Modify: `Koha/Plugin/Com/OpenFifth/QZTray.pm`, `QZTray/Controllers/Auth.pm`, `QZTray/api/openapi.json`
- Test: `t/pc_printer_overrides.t`

**Interfaces:**
- Consumes: Tasks 1 and 2.
- Produces:
  - `$plugin->_collect_enabled -> 0|1` — `collect_till_information` if defined, else `discovery_mode || debug_mode`.
  - `$plugin->_get_till_records -> \%records` (`till_records`; invalid JSON gives `{}`).
  - `$plugin->_record_till_report(\%report)` and `_record_till_failure(\%failure)` — load records and overrides, call Task 1, prune, store both.
  - `$plugin->_forget_pc($branch, $register_id, $pc_key)` — removes the record and that register's choice.
  - API: `/log-printer`, `/log-connection` and `/set-pc-printer` accept `pc_id` and `hostname`. `/set-pc-printer` no longer requires `hostname`; it needs a clean hostname or ID, else 400 `INVALID_PC`.
  - `window.qzConfig.collectTillInfo` (0|1) replaces `discoveryMode`.
  - `upgrade()` stores `printer_discovery` and `connection_failures` as `undef`.

- [ ] **Step 1: Update tests.** Delete the `qz_versions`, `_sanitize_qz_version` and failure-version subtests (covered by `t/tills.t`); add:

```perl
subtest 'collect setting migrates from the old switches' => sub {
    reset_store();
    ok( !$plugin->_collect_enabled );
    $data{debug_mode} = 1;
    ok( $plugin->_collect_enabled );
    $data{collect_till_information} = 0;
    ok( !$plugin->_collect_enabled );
};

subtest 'reports and forgetting are stored' => sub {
    reset_store();
    my %at = ( branch => 'CPL', register_id => 1, pc_id => 'a3f2a3f2a3f2a3f2' );
    $plugin->_record_till_report( { %at, hostname => 'PC1', printers => ['Fax'] } );
    ok( $plugin->_get_till_records->{CPL}{1}{pc1} );
    $plugin->_set_pc_printer_override( 'pc1', 1, 'Fax' );
    $plugin->_forget_pc( 'CPL', 1, 'pc1' );
    is_deeply( $plugin->_get_till_records, {} );
    is_deeply( $plugin->_get_pc_printer_overrides, {} );
};
```

Set the plan counts to match.

- [ ] **Step 2: Run** — expected FAIL: no method `_collect_enabled`.
- [ ] **Step 3: Implement.** Controllers pass `branch` from `userenv`, `now => time`, and use `_collect_enabled` where they test discovery/debug now. Remove `_log_printer_discovery`, `_get_printer_discovery`, `_log_connection_failure`, `_get_connection_failures`, the two clear methods, `_format_qz_versions`, `_sanitize_qz_version`; `_sanitize_hostname` delegates to `clean_hostname`. Keep the warning log line for failures. `configure()` is rewritten in Task 5; until then pass it empty discovery data so it still compiles.
- [ ] **Step 4: Run all Perl tests** and `perl -c` on `Auth.pm` — expected PASS / `syntax OK`.
- [ ] **Step 5: Commit** `feat: store till reports per PC`

### Task 4: Browser identity, lookup order and reports

**Files:**
- Create: `QZTray/js/qz-identity.js`
- Modify: `QZTray/js/qz-config.js`, `qz-drawer.js`, `qz-availability.js`, `qz-messaging.js` (no change to the update notice), `qz-tray-integration.js`, `QZTray/api/staticapi.json`, `QZTray.pm` (script list, before `qz-config.js`)
- Test: `t/js/printer-selection.test.js` (add `qz-identity.js` to the files `setup()` loads and a `localStorage` stub with a `store` option)

**Interfaces:**
- Consumes: Task 3 API fields.
- Produces:
  - `window.QZIdentity.getId() -> string` — 16 hex characters from `crypto.getRandomValues`, stored under `qzPcId`; `''` if storage throws.
  - `QZIdentity.getHostname() / setHostname(h)` — last known hostname under `qzPcHostname`; never throws.
  - `QZIdentity.report(fields) -> fields` with `pc_id` and `hostname` added when non-empty.
  - `QZConfig.getPrinter(hostname)` — tries the hostname choice, then `browser-<id>`, then the register default. Without a hostname argument it still tries the ID.
  - `QZDrawer._getHostname()` saves a resolved name, and returns the saved one when the lookup is skipped or fails.

- [ ] **Step 1: Add failing tests**

```js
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
    const { drawer, win } = setup({ store: { qzPcId: 'a3f2a3f2a3f2a3f2' }, hostname: null, printers: ['Bixolon SRP-350'], config: { autoRememberPcPrinter: 1 } });
    await drawer._getPrinter();
    assert.equal(win.fetchCalls.at(-1).body.pc_id, 'a3f2a3f2a3f2a3f2');
});

test('blocked storage does not stop the drawer', async () => {
    const { drawer, win } = setup({ printers: ['Bixolon SRP-350'] });
    win.localStorage = { getItem() { throw new Error('x'); }, setItem() { throw new Error('x'); } };
    assert.equal(await drawer._getPrinter(), 'Bixolon SRP-350');
});
```

Also change the existing discovery tests to set `collectTillInfo: 1`, expect `pc_id`, and add one with `printers: []` that still posts `/log-printer`; failure-diagnostic tests expect `pc_id`.

- [ ] **Step 2: Run `npm run test:js`** — expected FAIL: `qz-identity.js` not found.
- [ ] **Step 3: Implement.** Reports are gated on `collectTillInfo`; `debugMode` only controls console output. Add the static route copied from an existing `/js/` entry.
- [ ] **Step 4: Run** — expected all pass.
- [ ] **Step 5: Commit** `feat: identify each PC and report against it`

### Task 5: The page

**Files:**
- Modify: `QZTray/templates/configure.tt` (rewrite), `QZTray.pm` (`configure`), `QZTray/api/staticapi.json`, `CHANGELOG.md`, `README.md`
- Create: `QZTray/js/qz-config-page.js`
- Test: `t/js/config-page.test.js`

**Interfaces:**
- Consumes: `build_view`, `apply_changes`, `_get_till_records`, `_forget_pc`, `_collect_enabled`, `QZIdentity`.
- Produces: `window.QZConfigPage.matches({text, problem}, query, onlyProblems) -> boolean` (case-insensitive substring of `text`).

- [ ] **Step 1: Write the failing test**

```js
test('filter: search text and problems only', () => {
    const { matches } = win.QZConfigPage;
    const row = { text: 'Central Library Staff DT-1 EPSON', problem: false };
    assert.equal(matches(row, 'central', false), true);
    assert.equal(matches(row, 'branch', false), false);
    assert.equal(matches(row, '', true), false);
    assert.equal(matches({ text: 'x', problem: true }, '', true), true);
});
```

(`win` is a `vm` context with `window`, a `document` whose `readyState` is `'loading'` and a no-op `addEventListener`.)

- [ ] **Step 2: Run** — expected FAIL: file not found.
- [ ] **Step 3: Implement `qz-config-page.js`:** tab switching by `hidden` (remember the tab in the URL hash), filtering rows (hide a register or branch with no visible rows only while a search or filter is active), `dialog.showModal()` from each Details button, and a "This PC" badge on rows whose `data-pc-ids` contains `QZIdentity.getId()`.
- [ ] **Step 4: Run** — expected PASS.
- [ ] **Step 5: Rewrite `configure()` and the template** to the layout in the spec: one `<form>`, one Save (`save_printer_config`), Tills tab from `build_view` over all non-archived registers, `forget_pc` value `<branch>|<register_id>|<pc_key>` handled like the old clear actions, `apply_changes` over `$cgi` params, settings saved with `collect_till_information`. Certificate upload and dependency/encryption warnings stay. With collection off the Tills tab says so and links to `#settings`. Delete the old diagnostics section, PC table, "Refresh Printer List" script and QZ library includes. Every value goes through `| html`.
- [ ] **Step 6: Run all tests** (JavaScript and Perl) — expected PASS.
- [ ] **Step 7: Check in a browser** on a KTD instance with the plugin installed: seed reports by visiting a POS page, then check tabs, search, "Only show problems", Details, saving a default and a PC choice, Forget, and "This PC". Screenshot the page.
- [ ] **Step 8: CHANGELOG and README**, including: history is discarded on upgrade, saved printers are kept.
- [ ] **Step 9: Commit** `feat: replace the settings page with a list of tills`
