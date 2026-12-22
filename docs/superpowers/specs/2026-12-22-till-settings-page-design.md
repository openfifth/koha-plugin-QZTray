# Settings page redesign: one list of tills

Status: approved 2026-12-22. Plugin version at time of writing: 1.4.0.

## Intent

Library admins and OpenFifth support staff open the settings page to check what
printers tills have, which tills are failing and how each till is configured.
Today that takes three places on one long page (register dropdowns, a
PC-specific printer table, and diagnostic cards), under a single Save button.
Make it simple and clear again, with the PC as the thing you look at.

## Goals

- One row per branch + register + PC, showing status, printer, QZ Tray version
  and last seen.
- Set the printer for any PC on any register from the page. Printer names can
  differ between PCs.
- Keep the detail of today's diagnostic cards, in a modal opened from the row.
- Find problem tills quickly.

## Non-goals

- A separate report page.
- Recording successful drawer openings.
- Letting admins give PCs friendly names.
- Changing how a printer is chosen when nothing is configured.

## Anti-goals

- Another long wall of cards or explanatory text.
- Claiming a drawer "works". Only connections and failures are recorded.
- Anything in data collection that can delay or block the drawer or a payment.

## Constraints

- QZ Tray can report a hostname only from 2.2.2, and only while connected.
- The plugin declares Koha 22.05 to 26.05, which spans more than one Bootstrap
  major version. Tabs and modals must work across that range.
- Existing settings must survive: register defaults
  (`register_printer_mappings`) and PC choices (`pc_printer_overrides`,
  `{hostname: {register_id: printer}}`).
- Customer sites have many branches and registers (dozens of branches).

## Approaches considered

1. **One list of tills, plus a Settings tab (chosen).** Answers all three
   questions in one place. Largest rewrite.
2. Same sections split into tabs. Cheap, but one till's information stays in
   three places.
3. Separate status page. Tidy, but fixing a problem means moving between pages.

## Design

### PC identity

- Each browser generates a random ID once and keeps it in `localStorage`. It is
  sent with every report. It is not tied to a user.
- A PC's name is its hostname when known, otherwise `Unnamed (xxxx)` using the
  first four characters of the ID.
- Reports sharing a hostname on a register are one row (cleared browser data,
  several Windows logins).
- The row for the browser viewing the page is marked "This PC".
- If storage is blocked there is no ID. The drawer must still work. Reports
  without a hostname or ID share one "Unidentified PC" row per register, with no
  printer dropdown. (Builder's call added after review.)
- When an ID first reports a hostname, its unnamed record is merged into the
  hostname's row, and its saved choice moves to the hostname unless the hostname
  already has one. Until then, two browsers on one PC show as two rows.
  (Builder's call.)

### Page

Two tabs, **Settings** (first and default, changed on review) and **Tills**.

```
[ Tills ]  [ Settings ]
Search: [__________]   [ ] Only show problems                        [Save]

Central Library
  Staff register             Default for this register: [None ▾]
    PC              Status           Printer for this PC          QZ Tray  Last seen
    DT-EXAMPLE1     Connected        [EPSON TM-T88V Receipt ▾]    2.2.4    today    [Details]
    Unnamed (a3f2)  Update QZ Tray   [Automatic ▾]                2.2.1    today    [Details]
    Unnamed (9c1e)  Can't connect    [Automatic ▾]                -        15 Dec   [Details]
  Second register            Default for this register: [None ▾]
    No PCs seen yet
```

- Every register is listed, with or without PCs.
- Both tabs are one form with one Save, so switching tabs keeps unsaved edits.
  (Builder's call.)
- Search matches branch, register, PC name and printer.
- **Printer for this PC** lists "Automatic" and the supported printers found on
  that PC. A saved printer that is no longer found stays selected, marked "not
  found on this PC".
- **Default for this register** lists "None" and the supported printers found on
  any of its PCs, keeping a saved value the same way.
- Order of use: the PC's own choice, then the register default, then automatic
  selection. The existing fallbacks for a missing printer still apply.

### Status

First match wins:

1. **Can't connect**: the latest connection failure is newer than the latest
   successful report.
2. **Update QZ Tray**: the PC's current version is older than 2.2.2.
3. **Drawer error**: a drawer failure in the last 7 days.
4. **Connected**: otherwise.

A PC with a saved choice but no reports shows **Not seen yet**. "Only show
problems" shows the first three.

### Details modal

For one PC: supported and unsupported printers with last-seen times, recent
failures (type, message, count, first and last seen, page, browser), QZ Tray
version, hostname and ID, **Forget this PC** (removes its records and saved
printer on this register). The Diagnostics section and the PC-specific printers
table are removed.

### Settings tab

- Certificate and private key.
- Collect till information (replaces discovery mode; on after upgrade if either
  discovery or debug mode was on).
- Auto-submit after drawer opens.
- Automatically remember the printer for each PC. It only controls whether a
  till saves a choice by itself. Choices made on the page always apply.
  (Builder's call, matching today's behaviour.)
- Connection timeout.
- Debug logging (browser console only).

With collection off, the Tills tab says so and links to the setting.

Dependency and encryption warnings stay visible on both tabs. Remove the leftover
"Refresh Printer List" script.

### Data

- Records are kept per branch, register and PC: hostname, current QZ Tray
  version, printers, last successful report, latest failure per category, last
  seen.
- A successful report is sent on each page load where QZ connects, even if no
  printers are found.
- PCs not seen for 30 days are dropped. Saved printer choices are not.
- Existing discovery and failure records cannot be assigned to a PC, so they are
  discarded on upgrade.
- PC choices stay in `pc_printer_overrides`. The key is the hostname when known,
  otherwise the browser ID with a prefix that marks it as one. Lookup tries the
  hostname, then the ID. This applies to choices made at the till too.

## Testing

- JavaScript (`npm run test:js`): ID creation and blocked storage, lookup order,
  reports carrying the ID.
- Perl (in KTD): per-PC storage, status rules, pruning, upgrade of existing
  settings, saving choices.
- Manual check in a browser on KTD: tabs, search, filter, modal, save.

## Left to the builder

- Storage layout, API field names, template structure.
- Saving only the values the admin changed, so a choice made at a till while the
  page is open is not overwritten.
