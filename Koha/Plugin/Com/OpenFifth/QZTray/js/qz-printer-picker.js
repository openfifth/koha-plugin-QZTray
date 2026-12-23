/**
 * QZ Tray Printer Picker
 * Lightweight, self-contained modal used when the operator has to choose the
 * printer that opens the cash drawer: several supported printers and none
 * configured, or the configured one has gone missing. The choice can be
 * remembered for this PC.
 *
 * Pure vanilla JS with no dependency on Bootstrap's JavaScript — it builds its
 * own overlay so it works regardless of what the host page has loaded.
 */

(function(window) {
    'use strict';

    function QZPrinterPicker() {
        this._active = false;
    }

    QZPrinterPicker.prototype = {
        /**
         * Present the picker.
         *
         * @param {string[]} printers - supported printer names to choose from
         * @param {object}   [options]
         * @param {string}   [options.missing] - saved printer this one replaces
         * @param {boolean}  [options.canSave] - false to leave out "Remember"
         * @param {boolean}  [options.change]  - changing printer: always saved
         * @param {string}   [options.current] - printer to preselect
         * @returns {Promise<{printer: string, save: boolean}>} resolves with the
         *          chosen printer; rejects with Error('PRINTER_SELECTION_CANCELLED')
         *          if the operator dismisses the dialog.
         */
        pick: function(printers, options) {
            var self = this;
            var missing = options && options.missing;
            var change = options && options.change;
            var offerSave = !change && !(options && options.canSave === false);

            return new Promise(function(resolve, reject) {
                if (self._active) {
                    reject(new Error('PRINTER_SELECTION_CANCELLED'));
                    return;
                }
                self._active = true;

                var overlay = document.createElement('div');
                overlay.className = 'qz-picker-overlay';
                overlay.setAttribute('style',
                    'position:fixed;top:0;left:0;right:0;bottom:0;z-index:2050;' +
                    'display:flex;align-items:center;justify-content:center;' +
                    'background:rgba(0,0,0,0.5);');

                var box = document.createElement('div');
                box.className = 'qz-picker-dialog';
                box.setAttribute('style',
                    'background:#fff;color:#000;border-radius:6px;max-width:440px;' +
                    'width:90%;padding:20px;box-shadow:0 4px 24px rgba(0,0,0,0.35);');

                var title = document.createElement('h3');
                title.textContent = change ? 'Change till printer' : 'Select a till printer';
                title.style.marginTop = '0';

                var intro = document.createElement('p');
                intro.className = 'text-muted';
                intro.textContent = change
                    ? 'Choose the printer that opens the cash drawer. It will be saved for this PC.'
                    : missing
                    ? 'The saved printer "' + missing + '" was not found. Choose which one should open the cash drawer.'
                    : 'More than one supported printer was found. Choose which one should open the cash drawer.';

                var select = document.createElement('select');
                select.className = 'form-select form-control';
                select.setAttribute('aria-label', 'Supported printers');
                select.style.width = '100%';
                select.style.marginBottom = '12px';
                printers.forEach(function(name) {
                    var opt = document.createElement('option');
                    opt.value = name;
                    opt.textContent = name;
                    select.appendChild(opt);
                });
                if (options && printers.indexOf(options.current) !== -1) {
                    select.value = options.current;
                }

                var saveWrap, saveCb, saveLbl;
                if (offerSave) {
                    saveWrap = document.createElement('div');
                    saveWrap.style.margin = '4px 0 18px';
                    saveCb = document.createElement('input');
                    saveCb.type = 'checkbox';
                    saveCb.id = 'qz-picker-save';
                    // Opt-in, except when replacing a printer that was already saved
                    saveCb.checked = !!missing;
                    saveLbl = document.createElement('label');
                    saveLbl.htmlFor = 'qz-picker-save';
                    saveLbl.textContent = ' Remember this printer for this PC';
                    saveLbl.style.marginLeft = '6px';
                    saveWrap.appendChild(saveCb);
                    saveWrap.appendChild(saveLbl);
                }

                var btnRow = document.createElement('div');
                btnRow.style.textAlign = 'right';

                var cancelBtn = document.createElement('button');
                cancelBtn.type = 'button';
                cancelBtn.className = 'btn btn-default btn-secondary';
                cancelBtn.textContent = 'Cancel';
                cancelBtn.style.marginRight = '8px';

                var okBtn = document.createElement('button');
                okBtn.type = 'button';
                okBtn.className = 'btn btn-primary';
                okBtn.textContent = change ? 'Save and open drawer' : 'Open drawer';

                btnRow.appendChild(cancelBtn);
                btnRow.appendChild(okBtn);

                box.appendChild(title);
                box.appendChild(intro);
                box.appendChild(select);
                if (offerSave) {
                    box.appendChild(saveWrap);
                }
                box.appendChild(btnRow);
                overlay.appendChild(box);
                document.body.appendChild(overlay);

                // Focus the select so keyboard users land in the dialog.
                try { select.focus(); } catch (e) { /* ignore */ }

                function cleanup() {
                    if (overlay.parentNode) {
                        overlay.parentNode.removeChild(overlay);
                    }
                    self._active = false;
                }

                function cancel() {
                    cleanup();
                    reject(new Error('PRINTER_SELECTION_CANCELLED'));
                }

                cancelBtn.addEventListener('click', cancel);

                okBtn.addEventListener('click', function() {
                    var chosen = select.value;
                    var save = change || (offerSave && saveCb.checked);
                    cleanup();
                    resolve({ printer: chosen, save: save });
                });

                overlay.addEventListener('keydown', function(e) {
                    if (e.key === 'Escape') {
                        cancel();
                    }
                });
            });
        }
    };

    // Export to global scope
    window.QZPrinterPicker = QZPrinterPicker;

})(window);
