/**
 * QZ Tray Cash Drawer Operations
 * Handles printer communication and drawer opening logic
 */

(function(window) {
    'use strict';

    var HOSTNAME_TIMEOUT_MS = 2000;
    var RECORD_TIMEOUT_MS = 5000;

    function QZDrawer(config, messaging, auth, availability, picker) {
        this.config = config;
        this.messaging = messaging;
        this.auth = auth;
        this.availability = availability;
        this.picker = picker;
        this.operationInProgress = false;
    }

    QZDrawer.prototype = {
        /**
         * Get drawer control code based on printer model
         * Uses printer support mapping from config for case-insensitive matching
         */
        getDrawerCode: function(printer) {
            var chr = function(i) {
                return String.fromCharCode(i);
            };

            var bytesToString = function(bytes) {
                var result = '';
                for (var i = 0; i < bytes.length; i++) {
                    result += chr(bytes[i]);
                }
                return result;
            };

            // Get default code
            var defaultBytes = window.qzConfig.printerSupport._default.bytes;
            var defaultCode = [bytesToString(defaultBytes)];

            // Handle case where printer is undefined or null
            if (!printer || typeof printer !== 'string') {
                if (window.qzConfig.debugMode) {
                    console.log('No printer name provided, using default drawer code');
                }
                return defaultCode;
            }

            // Case-insensitive matching against supported printer patterns
            var printerLower = printer.toLowerCase();
            var supportMapping = window.qzConfig.printerSupport;

            for (var pattern in supportMapping) {
                if (pattern === '_default') continue; // Skip default entry

                var patternLower = pattern.toLowerCase();
                if (printerLower.indexOf(patternLower) !== -1) {
                    var bytes = supportMapping[pattern].bytes;
                    if (window.qzConfig.debugMode) {
                        console.log('Matched printer pattern:', pattern, '- Using drawer code:', supportMapping[pattern].description);
                    }
                    return [bytesToString(bytes)];
                }
            }

            // No match found, use default
            if (window.qzConfig.debugMode) {
                console.log('No matching printer pattern found for:', printer, '- Using default drawer code');
            }
            return defaultCode;
        },

        /**
         * Test whether a printer name matches a supported printer pattern.
         * Mirrors getDrawerCode's case-insensitive matching.
         */
        isSupportedPrinter: function(printer) {
            if (!printer || typeof printer !== 'string') {
                return false;
            }
            var printerLower = printer.toLowerCase();
            var supportMapping = window.qzConfig.printerSupport;
            for (var pattern in supportMapping) {
                if (pattern === '_default') continue;
                if (printerLower.indexOf(pattern.toLowerCase()) !== -1) {
                    return true;
                }
            }
            return false;
        },

        /**
         * Open cash drawer with comprehensive error handling
         */
        openDrawer: function() {
            var self = this;

            // Prevent duplicate operations
            if (this.operationInProgress) {
                if (window.qzConfig.debugMode) {
                    console.log('Drawer operation already in progress, skipping');
                }
                return Promise.reject(new Error('Operation already in progress'));
            }

            this.operationInProgress = true;

            // Check QZ availability first for fast fallback
            var qzAvailable = this.availability.isAvailable();

            if (qzAvailable === false) {
                // QZ is known to be unavailable, skip connection attempt
                if (window.qzConfig.debugMode) {
                    console.log('QZ Tray not available, skipping drawer operation');
                }
                this.operationInProgress = false;
                return Promise.reject(new Error('QZ Tray not available'));
            }

            // Set up authentication
            this.auth.setupSecurity();

            // Track the printer we actually tried so drawer failures can be
            // reported against it in the diagnostics store.
            var attemptedPrinter = '';

            // Reuse the socket opened at page load instead of reconnecting —
            // avoids a second "Allow" prompt and connect/disconnect churn.
            return this.availability.ensureConnected()
                .then(function() {
                    if (window.qzConfig.debugMode) {
                        console.log('QZ Tray connection ready (reused if already open)');
                    }
                    return self._getPrinter();
                })
                .then(function(printer) {
                    attemptedPrinter = printer;
                    if (window.qzConfig.debugMode) {
                        console.log('QZ Tray: Using printer:', printer);
                        console.log('QZ Tray: Drawer code for this printer:', self.getDrawerCode(printer));
                    }
                    return self._sendDrawerCommand(printer);
                })
                .then(function() {
                    if (window.qzConfig.debugMode) {
                        console.log('Cash drawer command sent successfully');
                    }
                    self.messaging.showSuccess('Cash drawer opened successfully');
                    // Intentionally keep the socket open for the next operation.
                })
                .catch(function(error) {
                    // Staff dismissed the printer picker — benign, let the
                    // transaction continue without a scary warning or a
                    // diagnostics entry.
                    if (error && error.message === 'PRINTER_SELECTION_CANCELLED') {
                        if (window.qzConfig.debugMode) {
                            console.log('QZ Tray: Printer selection cancelled by user');
                        }
                        throw error;
                    }

                    // Mark QZ as unavailable if connection fails
                    if (error.message && error.message.indexOf('Unable to establish connection') !== -1) {
                        self.availability.markUnavailable();
                    }

                    self.messaging.handleQZError(error, 'qztray_drawer_operation');

                    // Feed drawer-operation failures into the same diagnostics
                    // store as connection failures (kept alongside the warning).
                    self.availability.logDiagnostic({
                        category: 'drawer',
                        failureType: self._drawerFailureType(error),
                        error: error,
                        printer: attemptedPrinter
                    });

                    throw error; // Re-throw to maintain promise chain
                })
                .finally(function() {
                    // Reset operation flag after a short delay to prevent rapid-fire clicking
                    setTimeout(function() {
                        self.operationInProgress = false;
                    }, 500);
                });
        },

        /**
         * Open the drawer with no payment to go with it, and record that.
         * Resolves to 'recorded', 'failed' (to record) or 'off'; rejects if
         * the drawer command fails, having recorded the failure.
         */
        openForNoSale: function(source) {
            var self = this;
            return this.openDrawer().then(function() {
                return self._recordOpening(source, true);
            }, function(error) {
                // Neither of these got as far as trying the drawer
                var reason = error && error.message;
                if (reason === 'PRINTER_SELECTION_CANCELLED' || reason === 'Operation already in progress') {
                    throw error;
                }
                return self._recordOpening(source, false).then(function() { throw error; });
            });
        },

        // Never rejects, and never holds up the till for long
        _recordOpening: function(source, sent) {
            if (!window.qzConfig.recordOpenings) {
                return Promise.resolve('off');
            }
            var registerId = this.config.getCurrentRegister();
            if (!registerId) {
                return Promise.resolve('failed');
            }

            var meta = window.document.querySelector('meta[name="csrf-token"]');
            var url = this.config.getApiUrl('/record-opening');
            var timer;
            var request = Promise.resolve().then(function() {
                return window.fetch(url, {
                    method: 'POST',
                    headers: {
                        'Content-Type': 'application/json',
                        'Accept': 'application/json',
                        'CSRF-TOKEN': meta ? meta.getAttribute('content') : ''
                    },
                    credentials: 'same-origin',
                    keepalive: true, // finish even if staff leave the page
                    body: JSON.stringify({ register_id: String(registerId), source: source, sent: sent })
                });
            });
            var timeout = new Promise(function(resolve) {
                timer = setTimeout(function() { resolve({ ok: false }); }, RECORD_TIMEOUT_MS);
            });

            return Promise.race([request, timeout]).then(function(response) {
                clearTimeout(timer);
                return response.ok ? 'recorded' : 'failed';
            }, function(error) {
                clearTimeout(timer);
                console.error('QZ Tray: Could not record the drawer opening:', error);
                return 'failed';
            });
        },

        /**
         * Classify a drawer-operation failure for diagnostics.
         */
        _drawerFailureType: function(error) {
            var type = QZMessaging.classifyError(error);
            return (type === 'certificate') ? 'error' : type;
        },

        /**
         * The supported-printer pattern a printer name matches ('' if none).
         */
        _matchedPattern: function(printer) {
            if (!printer || typeof printer !== 'string') {
                return '';
            }
            var printerLower = printer.toLowerCase();
            var supportMapping = window.qzConfig.printerSupport;
            for (var pattern in supportMapping) {
                if (pattern === '_default') continue;
                if (printerLower.indexOf(pattern.toLowerCase()) !== -1) {
                    return pattern;
                }
            }
            return '';
        },

        /**
         * Hostname of this PC as reported by QZ Tray, normalised like the
         * server keys. '' if it cannot be determined (older QZ, permission
         * denied) — callers then simply skip the per-PC features.
         */
        _getHostname: function() {
            var self = this;
            if (this._hostname) {
                return Promise.resolve(this._hostname);
            }
            var timer;
            var lookup = Promise.resolve()
                .then(function() { return qz.api.getVersion(); })
                .then(function(version) {
                    // Before QZ Tray 2.2.2, qz.networking.hostname() is emulated
                    // with networking.device by a wrapper that never settles if
                    // that call fails. Don't ask those versions at all.
                    if (!self._hasHostnameCall(version)) {
                        return '';
                    }
                    return qz.networking.hostname();
                });
            // The per-PC features are optional: never let them block the drawer.
            var timeout = new Promise(function(resolve, reject) {
                timer = setTimeout(function() {
                    reject(new Error('Timed out asking QZ Tray for the hostname'));
                }, HOSTNAME_TIMEOUT_MS);
            });

            return Promise.race([lookup, timeout])
                .then(function(host) {
                    clearTimeout(timer);
                    self._hostname = self.config.normaliseHostname(host);
                    window.QZIdentity.setHostname(self._hostname);
                    return self._hostname || window.QZIdentity.getHostname();
                })
                .catch(function(err) {
                    clearTimeout(timer);
                    if (window.qzConfig.debugMode) {
                        console.log('QZ Tray: Could not determine PC hostname:', err);
                    }
                    self.availability.logDiagnostic({
                        category: 'hostname',
                        failureType: 'error',
                        error: err
                    });
                    return window.QZIdentity.getHostname();
                });
        },

        _hasHostnameCall: function(version) {
            var v = String(version || '').split(/[.\-+]/).map(function(n) { return parseInt(n, 10) || 0; });
            return (v[0] - 2 || (v[1] || 0) - 2 || (v[2] || 0) - 2) >= 0;
        },

        _listPrinters: function() {
            return qz.printers.find().then(function(printers) {
                if (!Array.isArray(printers)) {
                    printers = printers ? [printers] : [];
                }
                return printers;
            });
        },

        /**
         * Strip Windows' duplicate-queue suffix ("(Copy 1)") and compare
         * case-insensitively.
         */
        _normalisePrinterName: function(name) {
            return String(name || '').replace(/\s*\(copy(?:\s*\d+)?\)\s*$/i, '').trim().toLowerCase();
        },

        /**
         * Get printer to use for this operation.
         *
         * Order of preference:
         *  1. A printer remembered for THIS PC (by hostname) for this register,
         *     then the register's configured mapping. If that named printer
         *     isn't installed on this PC, fall back (see _resolvePinned)
         *     instead of failing.
         *  2. No mapping: if exactly one supported printer is detected, use it.
         *  3. If several supported printers are detected, ask the operator to
         *     choose; remembering the choice (for this PC) is opt-in.
         *  4. Otherwise use the system default printer, preserving the prior
         *     behaviour when nothing supported is attached.
         */
        _getPrinter: function() {
            var self = this;

            return this._getHostname().then(function(hostname) {
                var pinned = self.config.getPrinter(hostname);

                return self._listPrinters().then(function(printers) {
                    // A choice the staff member didn't save stands until
                    // the saved printer it stood in for changes
                    var choice = self._heldChoice();
                    if (choice && choice.replacing === pinned && printers.indexOf(choice.printer) !== -1) {
                        return choice.printer;
                    }
                    if (pinned) {
                        return self._resolvePinned(pinned, printers);
                    }
                    return self._chooseUnmapped(printers);
                }, function(err) {
                    // Couldn't enumerate printers: if we have a pinned name just
                    // try it and let any real failure surface from the print.
                    if (pinned) {
                        return pinned;
                    }
                    throw err;
                });
            });
        },

        /**
         * Resolve a configured printer name against what this PC actually has.
         * Fallback order:
         *  1. exact name
         *  2. same name ignoring a "(Copy n)" suffix
         *  3. the single installed printer of the same supported model
         * These are used for this operation only and are never saved.
         *  4. ask the operator to choose a replacement from the supported
         *     printers, even if there is only one
         * With no supported printer, reject with a "Printer not found" error.
         */
        _resolvePinned: function(pinned, printers) {
            var self = this;

            if (printers.indexOf(pinned) !== -1) {
                return pinned;
            }

            var use = function(printer, how) {
                if (window.qzConfig.debugMode) {
                    console.log('QZ Tray: Configured printer "' + pinned + '" not on this PC; using "' + printer + '" (' + how + ')');
                }
                return printer;
            };

            var normalised = this._normalisePrinterName(pinned);
            var sameName = printers.filter(function(p) {
                return self._normalisePrinterName(p) === normalised;
            }).sort();
            if (sameName.length) {
                return use(sameName[0], 'same name, different copy suffix');
            }

            var pattern = this._matchedPattern(pinned);
            if (pattern) {
                var sameModel = printers.filter(function(p) {
                    return self._matchedPattern(p) === pattern;
                });
                if (sameModel.length === 1) {
                    return use(sameModel[0], 'same printer model');
                }
            }

            var supported = this._supportedPrinters(printers);
            if (supported.length && this.picker) {
                return this._askForPrinter(supported, { missing: pinned });
            }

            throw new Error('Printer not found: "' + pinned + '" is not installed on this PC and no supported printer was found');
        },

        /**
         * No printer configured for this PC/register: pick one from what is
         * installed (see _getPrinter for the order).
         */
        _chooseUnmapped: function(printers) {
            var self = this;

            var supported = this._supportedPrinters(printers);

            if (window.qzConfig.debugMode) {
                console.log('QZ Tray: No printer mapping; supported printers detected:', supported);
            }

            if (supported.length === 1) {
                return supported[0];
            }

            if (supported.length > 1 && self.picker) {
                return self._askForPrinter(supported);
            }

            // Nothing supported found — fall back to the system default.
            return qz.printers.getDefault();
        },

        _supportedPrinters: function(printers) {
            var self = this;
            return printers.filter(function(p) {
                return self.isSupportedPrinter(p);
            });
        },

        _askForPrinter: function(supported, options) {
            var self = this;
            var canSave = !!window.qzConfig.canSavePrinter;
            var replacing = (options && options.missing) || '';
            var pickerOptions = Object.assign({ canSave: canSave }, options);

            return this.picker.pick(supported, pickerOptions).then(function(result) {
                if (result.save && canSave && self._canKeep()) {
                    self._savePcPrinter(result.printer);
                } else {
                    self._holdChoice(result.printer, replacing);
                }
                return result.printer;
            });
        },

        /**
         * Let the staff member pick a different printer for this PC, save it,
         * and open the drawer to prove it works.
         */
        changePrinter: function() {
            var self = this;
            if (this.operationInProgress) {
                return Promise.reject(new Error('Operation already in progress'));
            }
            this.operationInProgress = true;
            this.auth.setupSecurity();

            var done = function() { self.operationInProgress = false; };

            return this.availability.ensureConnected()
                .then(function() { return self._getHostname(); })
                .then(function(hostname) {
                    return self._listPrinters().then(function(printers) {
                        var supported = self._supportedPrinters(printers);
                        if (!supported.length) {
                            self.messaging.showWarning('No supported printer was found on this PC.');
                            return false;
                        }
                        var held = self._heldChoice();
                        var current = (held && held.printer) || self.config.getPrinter(hostname);
                        return self.picker.pick(supported, { change: true, current: current }).then(function(result) {
                            return self._savePcPrinter(result.printer).then(function(saved) {
                                if (!saved) {
                                    self.messaging.showWarning('The printer choice could not be saved.');
                                }
                                return saved;
                            });
                        });
                    });
                })
                .then(function(saved) {
                    done();
                    if (!saved) {
                        return undefined;
                    }
                    return self.openForNoSale('printer').then(function(record) {
                        if (record === 'failed') {
                            self.messaging.showWarning('The drawer opening may not have been recorded.');
                        }
                    });
                }, function(error) {
                    done();
                    throw error;
                });
        },

        // Whether there is a register and a PC identity to save a choice under
        _canKeep: function() {
            var registerId = this.config.getCurrentRegister ? this.config.getCurrentRegister() : '';
            return !!(registerId && this._pcKey());
        },

        /**
         * A choice that isn't saved lasts for the browser session, in a
         * session cookie so that other tabs see it too.
         */
        _holdChoice: function(printer, replacing) {
            var choices = this._heldChoices();
            choices[this.config.getCurrentRegister() || 'none'] = { printer: printer, replacing: replacing };
            this._writeChoices(choices);
        },

        _heldChoice: function() {
            return this._heldChoices()[this.config.getCurrentRegister() || 'none'];
        },

        _heldChoices: function() {
            var match = /(?:^|;\s*)qzPrinterChoice=([^;]*)/.exec(window.document.cookie || '');
            try {
                return (match && JSON.parse(decodeURIComponent(match[1]))) || this._choices || {};
            } catch (e) {
                return this._choices || {};
            }
        },

        _writeChoices: function(choices) {
            this._choices = choices; // in case cookies are blocked
            window.document.cookie = 'qzPrinterChoice=' + encodeURIComponent(JSON.stringify(choices)) +
                '; path=/; SameSite=Strict';
        },

        // What a choice made at this PC is filed under
        _pcKey: function() {
            var hostname = this._hostname || window.QZIdentity.getHostname();
            var id = window.QZIdentity.getId();
            return hostname || (id ? 'browser-' + id : '');
        },

        _rememberInMemory: function(printer) {
            this.config.setPcPrinter(this._pcKey(), this.config.getCurrentRegister(), printer);
        },

        /**
         * Persist a printer choice for THIS PC (keyed by hostname, else browser
         * ID) and the current register. Never changes the register-wide setting.
         * Resolves to whether the server saved it; never rejects.
         */
        _savePcPrinter: function(printer) {
            var registerId = this.config.getCurrentRegister ? this.config.getCurrentRegister() : '';
            if (!registerId || !this._pcKey() || !printer) {
                return Promise.resolve(false); // Nothing to persist without a register and PC identity
            }

            this._rememberInMemory(printer);
            var held = this._heldChoices();
            delete held[registerId];
            this._writeChoices(held);

            try {
                return fetch(this.config.getApiUrl('/set-pc-printer'), {
                    method: 'POST',
                    headers: {
                        'Content-Type': 'application/json',
                        'Accept': 'application/json'
                    },
                    credentials: 'same-origin',
                    body: JSON.stringify(window.QZIdentity.report({ register_id: String(registerId), printer: printer }))
                }).then(function(response) {
                    if (window.qzConfig.debugMode && response.ok) {
                        console.log('QZ Tray: Saved PC printer:', printer);
                    }
                    return response.ok;
                }).catch(function(err) {
                    if (window.qzConfig.debugMode) {
                        console.log('QZ Tray: Failed to save PC printer:', err);
                    }
                    return false;
                });
            } catch (e) {
                if (window.qzConfig.debugMode) {
                    console.log('QZ Tray: Error saving PC printer:', e);
                }
                return Promise.resolve(false);
            }
        },

        /**
         * Send drawer command to printer
         */
        _sendDrawerCommand: function(printer) {
            var config = qz.configs.create(printer);
            var data = this.getDrawerCode(printer);
            return qz.print(config, data);
        },

        /**
         * Check if drawer operation is in progress
         */
        isOperationInProgress: function() {
            return this.operationInProgress;
        }
    };

    // Export to global scope
    window.QZDrawer = QZDrawer;

})(window);
