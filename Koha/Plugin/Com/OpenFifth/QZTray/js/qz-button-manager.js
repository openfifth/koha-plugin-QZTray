/**
 * QZ Tray Button Manager
 * Handles button replacement and UI manipulation for cash drawer integration
 */

(function(window) {
    'use strict';

    function QZButtonManager(drawer, pageDetector) {
        this.drawer = drawer;
        this.pageDetector = pageDetector;
        this.buttonRegistry = new Map();
    }

    QZButtonManager.prototype = {
        /**
         * Initialize button replacement on current page
         */
        initialize: function() {
            var matchedConfigs = this.pageDetector.detectCurrentPage();

            if (matchedConfigs.length === 0) {
                console.log('QZ Tray: Current page not configured for cash drawer integration');
                return;
            }

            console.log('QZ Tray: Initializing button replacement for', matchedConfigs.length, 'configuration(s)');

            matchedConfigs.forEach(function(config) {
                this._replaceButtonsForConfig(config);
            }.bind(this));

            // Harden Koha's "change to give" confirmation modal so a payment can't
            // be lost by walking away from it.
            this._hardenChangeConfirmModal();
        },

        /**
         * Force an explicit decision on Koha's "amount collected is more than
         * outstanding" (change to give) modal.
         *
         * On payment pages this modal appears when the amount tendered exceeds the
         * amount due. The drawer has already opened at this point (staff need cash
         * to give change), but the payment is only recorded if the modal is
         * confirmed with "Yes". By default the modal can be dismissed by clicking
         * the backdrop or pressing Escape, which silently abandons the payment -
         * staff take the money, give change, close the drawer and walk away, and
         * nothing reaches the account or till roll (cash-up surplus).
         *
         * Making the modal "static" keeps its backdrop blocking the rest of the
         * page and removes the accidental-dismiss paths, so staff must click either
         * "Yes" (submit) or "No" (cancel - e.g. not enough change in the register)
         * before doing anything else. Koha only instantiates this modal lazily on
         * submit, so setting the data attributes now is honoured when it is shown.
         */
        _hardenChangeConfirmModal: function() {
            var modal = document.getElementById('confirm_change_form');
            if (!modal) {
                return; // Not a page with the change-to-give modal
            }

            modal.setAttribute('data-bs-backdrop', 'static');
            modal.setAttribute('data-bs-keyboard', 'false');

            // Before bug 44009 Koha leaves the pop-up open after "Yes". Where
            // the till page stays put, only "No" would then get rid of it
            var yes = document.getElementById('modal_submit');
            if (yes) {
                yes.addEventListener('click', function() {
                    window.jQuery(modal).modal('hide');
                });
            }

            if (window.qzConfig && window.qzConfig.debugMode) {
                console.log('QZ Tray: Change-confirmation modal hardened (static backdrop, no Escape dismiss)');
            }
        },

        /**
         * Replace buttons based on page configuration
         */
        _replaceButtonsForConfig: function(config) {
            var self = this;
            var elements = document.querySelectorAll(config.selector);

            elements.forEach(function(element) {
                // Check if this is a writeoff operation that should be skipped
                if (config.skipIfWriteoff && self._isWriteoffButton(element)) {
                    console.log('QZ Tray: Skipping writeoff button for', config.description);
                    return;
                }

                // Check if this requires session register match
                if (config.requireSessionRegisterMatch && !self._matchesSessionRegister(element)) {
                    if (window.qzConfig && window.qzConfig.debugMode) {
                        console.log('QZ Tray: Skipping button - register does not match session register for', config.description);
                    }
                    return;
                }

                self._replaceButton(element, config);
            });
        },

        /**
         * Check if a button is for a writeoff operation
         */
        _isWriteoffButton: function(button) {
            // Find the parent form
            var form = button.closest('form');
            if (!form) {
                return false;
            }

            // Check for writeoff operation in hidden inputs
            var opInputs = form.querySelectorAll('input[name="op"]');
            for (var i = 0; i < opInputs.length; i++) {
                var opValue = opInputs[i].value;
                if (opValue && (opValue.indexOf('writeoff') !== -1 || opValue === 'cud-writeoff')) {
                    return true;
                }
            }

            // Check for type=WRITEOFF parameter
            var typeInputs = form.querySelectorAll('input[name="type"]');
            for (var i = 0; i < typeInputs.length; i++) {
                if (typeInputs[i].value === 'WRITEOFF') {
                    return true;
                }
            }

            return false;
        },

        /**
         * Check if button's register ID matches the current session register
         * Used on registers.pl list view - only trigger drawer for YOUR register
         */
        _matchesSessionRegister: function(button) {
            // Get the register ID from the button's data attribute
            var buttonRegisterId = button.getAttribute('data-registerid');
            if (!buttonRegisterId) {
                return false;
            }

            // Get the current session register from config
            var sessionRegisterId = window.qzConfig && window.qzConfig.currentRegister;
            if (!sessionRegisterId) {
                // No session register - don't trigger
                return false;
            }

            // Match if they're the same
            return buttonRegisterId === sessionRegisterId;
        },

        /**
         * Replace individual button with drawer-enabled version
         */
        _replaceButton: function(originalButton, config) {
            if (!originalButton) {
                console.warn('QZ Tray: Button not found for selector:', config.selector);
                return;
            }

            var self = this;
            var buttonId = this._generateButtonId();
            var originalClasses = originalButton.className || '';
            var originalType = originalButton.type || 'button';

            // Store original button state
            this.buttonRegistry.set(buttonId, {
                original: originalButton,
                drawer: null,
                statusMessage: null,
                config: config,
                originalText: originalButton.textContent || originalButton.value,
                originalClasses: originalClasses,
                originalType: originalType
            });

            // Update original button
            originalButton.textContent = config.originalButtonText;
            originalButton.value = config.originalButtonText;
            originalButton.className = originalClasses + ' qz-original-button-' + buttonId;
            originalButton.style.display = 'none';

            // Create status message
            var statusMessage = this._createStatusMessage(buttonId);

            // Create drawer button
            var drawerButton = this._createDrawerButton(buttonId, originalClasses, originalType, config);

            // Insert elements before original button
            originalButton.parentNode.insertBefore(statusMessage, originalButton);
            originalButton.parentNode.insertBefore(drawerButton, originalButton);

            // With FinePaymentAutoPopup a payment form submits into a new tab,
            // so this page stays put: put the drawer button back, ready for the
            // next sale. (The timeout lets the click submit the form first.)
            if (originalButton.closest('form')) {
                originalButton.addEventListener('click', function() {
                    if (self._isPaymentFormValid(originalButton)) {
                        setTimeout(function() { self._showDrawerButton(buttonId); }, 0);
                    }
                });
            }

            // Store drawer button and status message references
            var buttonData = this.buttonRegistry.get(buttonId);
            buttonData.drawer = drawerButton;
            buttonData.statusMessage = statusMessage;
            this.buttonRegistry.set(buttonId, buttonData);

            console.log('QZ Tray: Button replaced for', config.description, 'with ID', buttonId);
        },

        /**
         * Create status message element
         */
        _createStatusMessage: function(buttonId) {
            var statusMessage = document.createElement('div');
            statusMessage.className = 'qz-status-message qz-status-message-' + buttonId;
            statusMessage.style.display = 'none';
            statusMessage.style.padding = '5px 0';
            statusMessage.style.color = '#555';
            statusMessage.style.fontSize = '14px';
            statusMessage.textContent = 'Please wait – payment in progress. Do not leave this page.';

            return statusMessage;
        },

        /**
         * Create drawer button element
         */
        _createDrawerButton: function(buttonId, originalClasses, originalType, config) {
            var self = this;

            var drawerButton = document.createElement('input');
            drawerButton.type = originalType;
            drawerButton.className = originalClasses + ' qz-drawer-button-' + buttonId;
            drawerButton.id = 'qz-drawer-button-' + buttonId;
            drawerButton.value = config.drawerButtonText;

            // Add click handler
            drawerButton.addEventListener('click', function(e) {
                e.preventDefault();
                e.stopPropagation();
                self._handleDrawerButtonClick(buttonId);
                return false;
            });

            return drawerButton;
        },

        /**
         * Handle drawer button click
         */
        _handleDrawerButtonClick: function(buttonId) {
            var self = this;
            var buttonData = this.buttonRegistry.get(buttonId);
            if (!buttonData) {
                console.error('QZ Tray: Button data not found for ID:', buttonId);
                return;
            }

            // Gate the drawer on payment-form validation. The native Koha submit
            // button (which the drawer button replaces) is what normally triggers
            // jQuery Validate / HTML5 required checks. If we open the drawer first
            // and the required cash/card fields are empty, the till opens but the
            // payment is later blocked by validation, leaving nothing on the account
            // or till roll. Validate up front and abort (letting Koha surface its own
            // errors) so the drawer only opens for a payment that can actually commit.
            if (!this._isPaymentFormValid(buttonData.original)) {
                if (window.qzConfig && window.qzConfig.debugMode) {
                    console.log('QZ Tray: Payment form invalid, not opening drawer for', buttonData.config.description);
                }
                return;
            }

            // Koha takes a zero total as nothing to pay: it records nothing and
            // shows the till again, so never submit one
            if (this._isZeroTotal(buttonData.config)) {
                this._handleZeroSale(buttonData);
                return;
            }

            // No drawer to wait for, so there is nothing left to confirm
            if (!this._opensDrawer(buttonData)) {
                buttonData.original.click();
                return;
            }

            // Try to acquire transaction lock
            if (!QZTransactionLock.lock()) {
                console.warn('QZ Tray: Transaction already in progress, ignoring button click');
                return;
            }

            // Check if QZ is available for fast fallback
            var qzAvailable = this.drawer.availability.isAvailable();

            if (qzAvailable === false) {
                // QZ is known to be unavailable, proceed immediately without trying to open drawer
                console.warn('QZ Tray: Not available, proceeding with workflow immediately');
                QZTransactionLock.unlock();
                this._proceedWithWorkflow(buttonData);
                return;
            }

            console.log('QZ Tray: Opening drawer for', buttonData.config.description);

            // Show status message and disable drawer button during operation
            buttonData.statusMessage.style.display = 'block';
            buttonData.drawer.disabled = true;
            buttonData.drawer.value = 'Processing...';

            this.drawer.openDrawer()
                .then(function() {
                    // On success, hide status message and proceed with workflow
                    buttonData.statusMessage.style.display = 'none';
                    self._proceedWithWorkflow(buttonData);
                })
                .catch(function(error) {
                    console.error('QZ Tray: Drawer operation failed:', error);

                    // On error, automatically proceed with workflow after brief delay
                    // This allows the user to continue with their Koha workflow even if the till drawer fails
                    setTimeout(function() {
                        buttonData.statusMessage.style.display = 'none';
                        self._proceedWithWorkflow(buttonData);
                        console.log('QZ Tray: Proceeding with workflow despite drawer error');
                    }, 500); // 1/2 second delay to allow user to see the error message
                })
                .finally(function() {
                    // Always unlock and restore button state
                    QZTransactionLock.unlock();
                    buttonData.drawer.disabled = false;
                    buttonData.drawer.value = buttonData.config.drawerButtonText;
                });
        },

        /**
         * Whether this transaction needs the drawer: it does unless staff have
         * picked a payment type set not to open it, with no change to give.
         */
        _opensDrawer: function(buttonData) {
            var form = buttonData.original.closest('form');
            var type = form && form.querySelector(
                'select[name="payment_type"], select[name="refund_type"], select[name="payout_type"]');
            var closed = (window.qzConfig && window.qzConfig.noDrawerPaymentTypes) || [];
            if (!type || closed.indexOf(type.value) === -1) {
                return true;
            }

            var tendered = form.querySelector('[name="tendered"]');
            var paid = form.querySelector('[name="paid"]');
            var amount = function(field) { return Number(String(field.value).replace(/,/g, '')); };
            return !!(tendered && paid) && amount(tendered) > amount(paid);
        },

        _isZeroTotal: function(config) {
            return !!config.totalSelector && this._amount(config.totalSelector) === 0;
        },

        // The value of a money field, or null if the page has no such field
        _amount: function(selector) {
            var field = document.querySelector(selector);
            return field ? Number(String(field.value).replace(/,/g, '')) : null;
        },

        /**
         * A sale totalling zero is how staff open the till without taking money:
         * open the drawer and clear the sale, without submitting it. With money
         * tendered, or nothing in the sale, it is more likely a mistake.
         */
        _handleZeroSale: function(buttonData) {
            var config = buttonData.config;
            var messaging = this.drawer.messaging;
            var sale = window.jQuery(config.saleTableSelector).DataTable();

            if (window.qzConfig.blockZeroSales) {
                messaging.showWarning('The sale total is zero, so nothing would be recorded. ' +
                    'Check that each item has a price.');
                return;
            }
            if (!sale.rows().count()) {
                messaging.showWarning('There are no items in the sale.');
                return;
            }
            if (this._amount(config.tenderedSelector) > 0) {
                messaging.showWarning('The sale total is zero, so nothing would be recorded. ' +
                    'Check that each item has a price.');
                return;
            }
            if (!QZTransactionLock.lock()) {
                return;
            }

            buttonData.drawer.disabled = true;

            this.drawer.openForNoSale('zero_sale')
                .then(function(record) {
                    // Empty the sale as Koha does after a payment. Redrawing
                    // the table resets the total and the change
                    document.querySelector(config.tenderedSelector).value = '';
                    sale.clear().draw();
                    if (record === 'failed') {
                        messaging.showWarning('Cash drawer opened, but the opening may not have been recorded.');
                    } else {
                        messaging.showSuccess(record === 'recorded'
                            ? 'Cash drawer opened. No payment was taken; the opening was recorded.'
                            : 'Cash drawer opened. Nothing was recorded.');
                    }
                })
                .catch(function(error) {
                    console.error('QZ Tray: Drawer operation failed:', error);
                    if (!error || error.message !== 'PRINTER_SELECTION_CANCELLED') {
                        messaging.showWarning('The cash drawer could not be opened. Nothing was recorded.');
                    }
                })
                .finally(function() {
                    QZTransactionLock.unlock();
                    buttonData.drawer.disabled = false;
                });
        },

        /**
         * Validate the payment form associated with a replaced button.
         *
         * Returns true when the payment can proceed (form is valid, or there is
         * no form / nothing to validate — e.g. cashup buttons), and false when
         * validation fails. On failure the relevant validator is asked to display
         * its errors so staff see why nothing happened.
         */
        _isPaymentFormValid: function(originalButton) {
            var form = originalButton && originalButton.closest
                ? originalButton.closest('form')
                : null;

            // No form to gate on (e.g. cashup triggers) - preserve existing behaviour
            if (!form) {
                return true;
            }

            // Prefer jQuery Validate when present: Koha attaches it to the payment
            // forms and it honours the custom rules (required amount, cash register,
            // payment type, etc.). Calling valid() also renders the error messages.
            try {
                if (window.jQuery) {
                    var $form = window.jQuery(form);
                    if (typeof $form.valid === 'function') {
                        return $form.valid();
                    }
                }
            } catch (e) {
                console.warn('QZ Tray: jQuery validation check failed, falling back to native validation', e);
            }

            // Fallback to native HTML5 constraint validation (fields carry `required`).
            // reportValidity() both checks and shows the browser's own messages.
            if (typeof form.reportValidity === 'function') {
                return form.reportValidity();
            }
            if (typeof form.checkValidity === 'function') {
                return form.checkValidity();
            }

            // Cannot determine validity - preserve existing behaviour rather than block
            return true;
        },

        // Swap Koha's button back for ours
        _showDrawerButton: function(buttonId) {
            var buttonData = this.buttonRegistry.get(buttonId);
            if (!buttonData) {
                return;
            }
            buttonData.original.style.display = 'none';
            buttonData.drawer.style.display = '';
        },

        /**
         * Proceed with the workflow: submit Koha's button for the user, or show
         * it for them to press
         */
        _proceedWithWorkflow: function(buttonData) {
            // Auto-submitted forms never need Koha's button to be seen
            var autoSubmit = window.qzConfig && window.qzConfig.autoSubmitAfterDrawer;
            if (!autoSubmit || !buttonData.original.closest('form')) {
                buttonData.drawer.style.display = 'none';
                buttonData.original.style.display = '';
            }

            // Check if auto-submit is enabled
            if (window.qzConfig && window.qzConfig.autoSubmitAfterDrawer) {
                // Auto-submit: Trigger click on the original button to continue with Koha workflow
                if (window.qzConfig.debugMode) {
                    console.log('QZ Tray: Auto-submitting transaction');
                }
                buttonData.original.click();
            } else {
                // Manual submit: User must click the button again
                if (window.qzConfig && window.qzConfig.debugMode) {
                    console.log('QZ Tray: Waiting for user to confirm transaction');
                }
            }
        },

        /**
         * Generate unique button ID
         */
        _generateButtonId: function() {
            return Math.floor(Math.random() * 1000000) + 1;
        },

        /**
         * Reset button states (useful for testing or cleanup)
         */
        resetButtons: function() {
            this.buttonRegistry.forEach(function(buttonData, buttonId) {
                if (buttonData.statusMessage) {
                    buttonData.statusMessage.remove();
                }
                if (buttonData.drawer) {
                    buttonData.drawer.remove();
                }
                buttonData.original.style.display = '';
                buttonData.original.className = buttonData.original.className.replace(' qz-original-button-' + buttonId, '');
            });

            this.buttonRegistry.clear();
            console.log('QZ Tray: All buttons reset');
        },

        /**
         * Get debug information about managed buttons
         */
        getDebugInfo: function() {
            var buttons = [];

            this.buttonRegistry.forEach(function(buttonData, buttonId) {
                buttons.push({
                    buttonId: buttonId,
                    config: buttonData.config,
                    originalVisible: buttonData.original.style.display !== 'none',
                    drawerVisible: buttonData.drawer ? buttonData.drawer.style.display !== 'none' : false
                });
            });

            return {
                totalButtons: this.buttonRegistry.size,
                buttons: buttons,
                pageSupported: this.pageDetector.isCurrentPageSupported()
            };
        }
    };

    // Export to global scope
    window.QZButtonManager = QZButtonManager;

})(window);
