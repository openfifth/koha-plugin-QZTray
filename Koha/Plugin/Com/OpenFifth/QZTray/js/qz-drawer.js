/**
 * QZ Tray Cash Drawer Operations
 * Handles printer communication and drawer opening logic
 */

(function(window) {
    'use strict';

    var HOSTNAME_TIMEOUT_MS = 2000;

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
         *     It is only remembered (for this PC, never for the register) when
         *     the admin has enabled "automatically remember the printer".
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
         *  4. the OS default printer, but only if it is a supported model
         * Otherwise reject with a "Printer not found" error. A fallback is used
         * for this operation only and is never saved.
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

            return qz.printers.getDefault().then(function(def) {
                if (def && self.isSupportedPrinter(def)) {
                    return use(def, 'system default');
                }
                throw new Error('Printer not found: "' + pinned + '" is not installed on this PC and no suitable fallback printer was found');
            });
        },

        /**
         * No printer configured for this PC/register: pick one from what is
         * installed (see _getPrinter for the order).
         */
        _chooseUnmapped: function(printers) {
            var self = this;

            var supported = printers.filter(function(p) {
                return self.isSupportedPrinter(p);
            });

            if (window.qzConfig.debugMode) {
                console.log('QZ Tray: No printer mapping; supported printers detected:', supported);
            }

            if (supported.length === 1) {
                var only = supported[0];
                if (window.qzConfig.autoRememberPcPrinter) {
                    self._savePcPrinter(only);
                }
                return only;
            }

            if (supported.length > 1 && self.picker) {
                return self.picker.pick(supported).then(function(result) {
                    // Keep the choice for this page regardless, so the operator
                    // isn't asked again on the same page; persist only if asked.
                    self._rememberInMemory(result.printer);
                    if (result.save) {
                        self._savePcPrinter(result.printer);
                    }
                    return result.printer;
                });
            }

            // Nothing supported found — fall back to the system default.
            return qz.printers.getDefault();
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
         * Fire-and-forget.
         */
        _savePcPrinter: function(printer) {
            var registerId = this.config.getCurrentRegister ? this.config.getCurrentRegister() : '';
            if (!registerId || !this._pcKey() || !printer) {
                return; // Nothing to persist without a register and PC identity
            }

            this._rememberInMemory(printer);

            try {
                fetch(this.config.getApiUrl('/set-pc-printer'), {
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
                }).catch(function(err) {
                    if (window.qzConfig.debugMode) {
                        console.log('QZ Tray: Failed to save PC printer:', err);
                    }
                });
            } catch (e) {
                if (window.qzConfig.debugMode) {
                    console.log('QZ Tray: Error saving PC printer:', e);
                }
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
