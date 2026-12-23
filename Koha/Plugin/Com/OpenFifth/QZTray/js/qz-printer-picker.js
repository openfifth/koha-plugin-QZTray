/**
 * QZ Tray Printer Picker
 * Lightweight, self-contained modal used when the operator has to choose the
 * printer that opens the cash drawer: several supported printers and none
 * configured, or the configured one has gone missing. The choice can be
 * remembered for this PC.
 *
 * Uses Koha's own Bootstrap modal markup, built here so that it works on any
 * staff page. It can open on top of another modal (refunds, payouts, cashups).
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

                function make(tag, className, parent, text) {
                    var element = document.createElement(tag);
                    element.className = className;
                    if (text) {
                        element.textContent = text;
                    }
                    if (parent) {
                        parent.appendChild(element);
                    }
                    return element;
                }

                var modal = make('div', 'modal qz-picker');
                modal.setAttribute('tabindex', '-1');
                modal.setAttribute('role', 'dialog');
                modal.setAttribute('aria-labelledby', 'qz-picker-title');
                var content = make('div', 'modal-content', make('div', 'modal-dialog', modal));

                var header = make('div', 'modal-header', content);
                make('h1', 'modal-title', header, change ? 'Change till printer' : 'Select a till printer')
                    .id = 'qz-picker-title';
                var closeBtn = make('button', 'btn-close', header);
                closeBtn.type = 'button';
                closeBtn.setAttribute('data-bs-dismiss', 'modal');
                closeBtn.setAttribute('aria-label', 'Close');

                var body = make('div', 'modal-body', content);
                make('p', '', body, change
                    ? 'Choose the printer that opens the cash drawer. It will be saved for this PC.'
                    : missing
                    ? 'The saved printer "' + missing + '" was not found. Choose which one should open the cash drawer.'
                    : 'More than one supported printer was found. Choose which one should open the cash drawer.');

                var select = make('select', 'form-select', body);
                select.setAttribute('aria-label', 'Supported printers');
                printers.forEach(function(name) {
                    make('option', '', select, name).value = name;
                });
                if (options && printers.indexOf(options.current) !== -1) {
                    select.value = options.current;
                }

                var saveCb;
                if (offerSave) {
                    var label = make('label', '', make('p', 'mt-3 mb-0', body));
                    saveCb = make('input', '', label);
                    saveCb.type = 'checkbox';
                    // Opt-in, except when replacing a printer that was already saved
                    saveCb.checked = !!missing;
                    make('span', '', label, ' Remember this printer for this PC');
                }

                var footer = make('div', 'modal-footer', content);
                var okBtn = make('button', 'btn btn-primary', footer, change ? 'Save and open drawer' : 'Open drawer');
                okBtn.type = 'button';
                var cancelBtn = make('button', 'btn btn-default', footer, 'Cancel');
                cancelBtn.type = 'button';
                cancelBtn.setAttribute('data-bs-dismiss', 'modal');

                document.body.appendChild(modal);
                var dialog = new window.bootstrap.Modal(modal, { backdrop: 'static' });
                var choice = null;

                okBtn.addEventListener('click', function() {
                    choice = { printer: select.value, save: change || (offerSave && saveCb.checked) };
                    dialog.hide();
                });

                // Every way of closing it ends up here
                modal.addEventListener('hidden.bs.modal', function() {
                    dialog.dispose();
                    modal.parentNode.removeChild(modal);
                    self._active = false;
                    if (choice) {
                        resolve(choice);
                    } else {
                        reject(new Error('PRINTER_SELECTION_CANCELLED'));
                    }
                });

                modal.addEventListener('shown.bs.modal', function() {
                    select.focus();
                });
                dialog.show();
            });
        }
    };

    // Export to global scope
    window.QZPrinterPicker = QZPrinterPicker;

})(window);
