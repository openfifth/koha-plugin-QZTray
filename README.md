# QZ Tray Integration Plugin for Koha

A Koha plugin that opens cash drawers from the staff interface, using
[QZ Tray](https://qz.io/) running on each till PC.

## Features

- **Opens the drawer** when a payment, refund, payout or cashup is confirmed
- **Quick drawer access** from a button on the Point of sale page
- **Printers per PC**, with an optional default for each register
- **Till overview**: every PC on every register, with its status, printers, QZ
  Tray version and recent problems
- **Signed requests**, so QZ Tray doesn't ask staff to allow each connection
- **Update notice** on PCs running an old version of QZ Tray

## Requirements

### Koha

- Koha 24.11 or later, with plugins enabled
- Point of sale and cash registers set up
- `encryption_key` set in `koha-conf.xml` (certificate and key are stored
  encrypted)

### Server

Certificate upload and signing need OpenSSL support for Perl:

```bash
# On Debian/Ubuntu
sudo apt install libcrypt-openssl-rsa-perl libcrypt-openssl-x509-perl
```

Without it the plugin still opens drawers, but staff are asked by QZ Tray to
allow each connection.

### Till PCs

- QZ Tray, running for the logged in user. Use **2.2.2 or later**: older
  versions cannot report the PC's name, and show an update notice.
- A modern web browser
- A receipt printer with a cash drawer attached (see
  [Supported printers](#supported-printers))

### Content-Security-Policy

Where Koha (26.05 or later) enforces a Content-Security-Policy on the staff
interface, the browser must also be allowed to connect to QZ Tray on the PC.
Koha's suggested policy does not allow this. Add a `connect-src` directive:

```
connect-src 'self' ws://localhost:8182 ws://localhost:8283 ws://localhost:8384 ws://localhost:8485 wss://localhost:8181 wss://localhost:8282 wss://localhost:8383 wss://localhost:8484 ws://localhost.qz.io:8182 ws://localhost.qz.io:8283 ws://localhost.qz.io:8384 ws://localhost.qz.io:8485 wss://localhost.qz.io:8181 wss://localhost.qz.io:8282 wss://localhost.qz.io:8383 wss://localhost.qz.io:8484;
```

## Installation

1. Download the latest `.kpz` from the
   [releases page](https://github.com/openfifth/koha-plugin-QZTray/releases).
2. In Koha, go to Administration → Plugins → Upload plugin, and upload it.
3. Restart Plack, so the plugin's API routes are loaded. Do this after every
   upgrade too.
4. Click Actions → Configure next to QZ Tray Integration.

## Configuration

The configuration page has two tabs.

### Settings

- **Auto-submit after drawer opens**: don't require staff to confirm the
  transaction was completed after the till has opened.
- **Block zero-total sales** (off by default): when off, a Point of sale
  totalling zero opens the drawer and clears the sale without submitting it, so
  Koha records nothing. A zero total with money entered as paid, or with no
  items, is always stopped. When on, every zero total is stopped.
- **"Open cash drawer" button**: Normal, Small or Hidden. Remove any custom CSS
  that hides the button, as it overrides this.
- **Record openings without a payment** (off by default): see
  [Drawer openings](#drawer-openings).
- **Payment types that open the drawer** (all by default): for payments,
  refunds and payouts. For an unticked type, "Confirm" submits straight away.
  The drawer still opens when there is change to give, for a zero-total sale and
  from the "Open cash drawer" button.
- **Only supervisors can save printer choices** (off by default): limits
  remembering and changing the printer at a till to staff with the "Add and
  remove cash registers" or "Configure plugins" permission.
- **Connection timeout**: how long to wait for QZ Tray before warning "No till
  connected". Increase it where QZ Tray asks staff to allow the connection.
- **Debug logging**: writes detail to the browser console.
- **Certificate and private key**: in PEM format. Generate them with QZ Tray's
  certificate tools. The key must be RSA, at least 2048 bits, and belong to the
  certificate.

### Tills

Each PC reports its printers, QZ Tray version and any failures, and appears
here as staff use payment pages. There is one row per library, register and PC.

- **Printer for this PC** lists the supported printers found on that PC.
  "Automatic" uses the register default, or picks one as below.
- **Default for this register** applies to PCs without their own choice.
- **Details** shows printers and recent failures, and can forget the PC.
- **Status**: "Can't connect", "Update QZ Tray" (older than 2.2.2),
  "Drawer error" (in the last 7 days) or "Connected".

A PC is named by the hostname QZ Tray reports. Otherwise it shows as "Unnamed",
identified by an ID kept in the browser. Where browser storage is blocked and no
hostname is available, PCs share an "Unidentified PC" row. PCs not seen for 30
days drop off the list; printer choices are kept. Tills with nothing new to say
are recorded at most every 15 minutes.

Upgrading from 1.4.0 or earlier discards the discovery and diagnostic history,
which cannot be assigned to a PC. Saved printer settings are kept.

### Drawer openings

With "Record openings without a payment" on, the plugin adds a cash register
action with no amount for each use of "Open cash drawer", each zero-total sale
and each "Change printer" test opening. It notes the staff member, register and
time. Totals and cashups are unaffected. See them in the plugin's report
(Actions → Run report next to QZ Tray Integration).

A record means the printer was sent the command: nothing can tell whether the
drawer opened. The drawer is opened first, so a failure to record never stops
staff. Koha deletes these records if the cash register, or the staff member's
record, is deleted. Payments, cashups and refunds are not recorded here.

### Permissions

- Configuring the plugin needs Koha's permission to configure plugins.
- Tills need only a staff login with `catalogue` permission to use the plugin's
  API. Recording an opening also needs `cash_management: takepayment`.
- Taking payments, cashups and refunds need Koha's own `cash_management`
  permissions, as they do without the plugin.

## How the printer is chosen

1. The choice saved for this PC
2. Otherwise the register default
3. Otherwise the only supported printer on the PC, or, if there are several,
   the one the staff member picks
4. Otherwise, with no supported printer, the operating system's default
   printer, which is sent a generic ESC/POS drawer code. This may or may not
   open the drawer.

Staff can tick **Remember this printer for this PC** when they pick. A choice
that isn't remembered lasts until the browser is closed. **Change printer**, on
the right of the toolbar on the Point of sale page, saves a different printer at
any time. Both can be limited to supervisors on the Settings tab.

If a saved printer or register default is missing from the PC, the plugin tries
the same name ignoring a "(Copy n)" suffix, then the only installed printer of
the same model. Failing that, staff are asked to choose from the supported
printers, even if there is only one, with "Remember" already ticked. With no
supported printer, the drawer is not opened and the printer is reported as not
found.

QZ Tray lists the printers installed on the PC, whether or not they are plugged
in. After replacing a printer, remove the old one from the operating system, or
change the choice on the Tills tab.

## Where it works

| Page | Actions |
|---|---|
| Point of sale (`pos/pay.pl`) | Payment confirmation, and the "Open cash drawer" button |
| Cash register (`pos/register.pl`) | Cashups and refunds |
| Cash registers (`pos/registers.pl`) | Cashups for the register you are signed in to |
| Patron account (`members/boraccount.pl`) | Payouts |
| Patron payment (`members/paycollect.pl`) | Payments (not writeoffs) |

If QZ Tray can't be reached, staff are warned and the transaction carries on
without opening the drawer.

## Supported printers

- Bixolon SRP-330, SRP-332, SRP-350, SRP-380 and SRP-382 series
- Epson TM-T88 series (the original through to the VII)
- Epson TM-H6000 series (receipt and slip)
- Epson TM-T20 series
- Epson TM-T70, TM-T81, TM-T82, TM-T83, TM-m30 and TM-m50 series
- Epson TM-T(180dpi) and TM-T(203dpi), the names some Epson drivers use
- Metapace T-series
- Citizen CBM1000, including Type II
- Citizen CT-S310, CT-S601, CT-S651, CT-S801, CT-S851, CT-S2000, CT-S4000 and
  CT-E351

Other printers are not offered in the dropdowns.

**Citizen CT-S2000:** if the driver opens the drawer on every print, set up two
printers: one for receipts, with the drawer set to never open, and a
Generic/Text Only one for the drawer, chosen in this plugin.

## Troubleshooting

Start with the Tills tab: find the PC and open **Details**.

**"Can't connect" / "No till connected"**

- Check QZ Tray is running for the logged in user
- If QZ Tray asks to allow the connection, allow it, or upload a certificate
- Where a Content-Security-Policy is enforced, see above
- PCs without a till also appear this way if they open payment pages. Use
  "Forget this PC" to remove one.

**Printer not found**

- Check the printer is on, connected and installed on that PC
- Visit a payment page on the PC to refresh its printer list, then choose again

**QZ Tray asks to allow every time**

- Check a certificate and key are uploaded and in date
- Save the configuration page: it reports a pair that doesn't match

**More detail**

- Turn on **Debug logging** and watch the browser console
- Server messages are logged under the `plugin.qztray` category

## Development

See [DEVELOPMENT.md](DEVELOPMENT.md) for tests, conventions and releases.

```
Koha/Plugin/Com/OpenFifth/
├── QZTray.pm                   # Main plugin file
└── QZTray/
    ├── Tills.pm                # Per-PC records, status and the till list
    ├── Controllers/Auth.pm     # API: certificate, signing and reports
    ├── api/                    # API and static route specifications
    ├── templates/configure.tt  # Configuration page
    └── js/
        ├── qz-tray-integration.js  # Starts everything on payment pages
        ├── qz-identity.js          # Identifies the PC
        ├── qz-config.js            # Settings and printer lookup
        ├── qz-auth.js              # Certificate and signing
        ├── qz-availability.js      # Connection and diagnostics
        ├── qz-drawer.js            # Printer choice and drawer command
        ├── qz-printer-picker.js    # Asks staff to choose a printer
        ├── qz-page-detector.js     # Which buttons to replace
        ├── qz-button-manager.js    # Drawer buttons on payment pages
        ├── qz-pos-toolbar.js       # "Open cash drawer" button
        ├── qz-transaction-lock.js  # Prevents double submission
        ├── qz-messaging.js         # Messages shown to staff
        ├── qz-config-page.js       # Behaviour of the configuration page
        └── qz-tray.js and others   # Third party libraries
```

## Support

Please report problems on the
[issue tracker](https://github.com/openfifth/koha-plugin-QZTray/issues).

Version history is in [CHANGELOG.md](CHANGELOG.md).

## Licence

GNU Affero General Public License v3.0 or later, see [LICENSE](LICENSE).
Bundled libraries are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
