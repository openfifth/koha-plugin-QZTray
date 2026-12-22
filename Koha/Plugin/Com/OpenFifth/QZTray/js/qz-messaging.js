/**
 * QZ Tray Messaging System
 * Handles error reporting and user feedback using Koha's native messaging
 */

(function(window) {
    'use strict';

    function QZMessaging(config) {
        this.config = config;
    }

    QZMessaging.prototype = {
        /**
         * Get or create the transient result element
         */
        _getTransientResultElement: function() {
            return document.getElementById('transient_result');
        },

        /**
         * Replace transient result content with new message
         */
        _replaceTransientResult: function(content) {
            var element = this._getTransientResultElement();
            if (element) {
                element.outerHTML = content;
            }
        },

        /**
         * Show success message to user
         */
        showSuccess: function(message) {
            var element = this._getTransientResultElement();
            if (element) {
                this._replaceTransientResult(
                    '<div id="transient_result" class="alert alert-success">' +
                    message +
                    '</div>'
                );
            } else {
                console.log('Success: ' + message);
            }
        },

        /**
         * Show warning message to user
         */
        showWarning: function(message) {
            var element = this._getTransientResultElement();
            if (element) {
                this._replaceTransientResult(
                    '<div id="transient_result" class="alert alert-warning">' +
                    message +
                    '</div>'
                );
            } else {
                // Fallback to browser alert if transient_result div not found
                alert(message);
            }
        },

        /**
         * Show info message to user
         */
        showInfo: function(message) {
            var element = this._getTransientResultElement();
            if (element) {
                this._replaceTransientResult(
                    '<div id="transient_result" class="alert alert-info">' +
                    message +
                    '</div>'
                );
            } else {
                console.log('Info: ' + message);
            }
        },

        /**
         * Show error message to user
         */
        showError: function(message) {
            var element = this._getTransientResultElement();
            if (element) {
                this._replaceTransientResult(
                    '<div id="transient_result" class="alert alert-danger">' +
                    message +
                    '</div>'
                );
            } else {
                alert(message);
            }
        },

        /**
         * Ask whoever is at this PC to get QZ Tray updated. Shown as its own
         * banner (transient_result is overwritten by drawer messages and isn't
         * on every page). Dismissing it hides it until tomorrow.
         */
        showUpdateNotice: function(version) {
            var id = 'qz-update-notice';
            var key = 'qzUpdateNoticeDismissed';
            var today = new Date().toDateString();

            if (document.getElementById(id)) {
                return;
            }
            try {
                if (window.localStorage.getItem(key) === today) {
                    return;
                }
            } catch (e) {
                // Storage blocked: just show it
            }

            var notice = document.createElement('div');
            notice.id = id;
            notice.className = 'alert alert-warning';
            notice.setAttribute('role', 'alert');

            var message = document.createElement('span');
            message.textContent = 'QZ Tray ' + version + ' on this computer is out of date. ' +
                'Please ask your IT team to update it to version 2.2.2 or later.';
            notice.appendChild(message);

            var close = document.createElement('button');
            close.type = 'button';
            close.className = 'btn btn-default btn-sm';
            close.textContent = 'Remind me tomorrow';
            close.setAttribute('style', 'margin-left: 1em;');
            close.addEventListener('click', function() {
                notice.parentNode.removeChild(notice);
                try {
                    window.localStorage.setItem(key, today);
                } catch (e) {
                    // Storage blocked: it will reappear on the next page
                }
            });
            notice.appendChild(close);

            var target = document.querySelector('main') || document.body;
            target.insertBefore(notice, target.firstChild);
        },

        /**
         * Get user-friendly error message based on error type
         */
        getUserFriendlyErrorMessage: function(error) {
            var userMessage = 'Unable to open cash drawer. Please check QZ Tray connection.';

            switch (QZMessaging.classifyError(error)) {
                case 'websocket':
                case 'connection':
                    userMessage = 'QZ Tray is not running or not accessible. Please start QZ Tray and try again.';
                    break;
                case 'printer_not_found':
                    userMessage = 'Printer not found or not accessible. Please check printer configuration.';
                    break;
                case 'certificate':
                    userMessage = 'Certificate authentication failed. Please check plugin configuration.';
                    break;
            }

            return userMessage;
        },

        /**
         * Log error to server for monitoring
         */
        logError: function(errorDetails) {
            if (!this.config || !this.config.getLogUrl) {
                console.error('QZ Tray Error (no logging configured):', errorDetails);
                return Promise.resolve();
            }

            var logData = {
                error: errorDetails.error || 'Unknown error',
                context: errorDetails.context || 'qztray_operation',
                user_agent: navigator.userAgent,
                page_url: window.location.href
            };

            // Add any additional details
            if (errorDetails.details) {
                Object.assign(logData, errorDetails.details);
            }

            return fetch(this.config.getLogUrl(), {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(logData)
            }).catch(function(logError) {
                console.error('Failed to log error to server:', logError);
                console.error('Original error:', errorDetails);
            });
        },

        /**
         * Handle QZ Tray operation error with comprehensive error reporting and user feedback
         */
        handleQZError: function(error, context) {
            context = context || 'qztray_operation';

            // Log detailed error for monitoring
            this.logError({
                error: 'QZ Tray operation failed: ' + (error.message || error),
                context: context,
                details: {
                    error_type: error.name || 'Unknown',
                    stack: error.stack || 'No stack trace'
                }
            });

            // Show user-friendly message with continuation notice
            var userMessage = this.getUserFriendlyErrorMessage(error);
            userMessage += ' The transaction will continue normally.';
            this.showWarning(userMessage);

            // Also log to console for debugging
            console.error('QZ Tray operation failed:', error);
        }
    };

    /**
     * Classify a QZ Tray error by its message. Connection problems are checked
     * first so that e.g. "Unable to establish connection with printer service"
     * is not mistaken for a missing printer just because it contains the word
     * "printer". Returns one of: 'websocket', 'connection', 'printer_not_found',
     * 'certificate', 'error'.
     */
    QZMessaging.classifyError = function(error) {
        var msg = (error && error.message) ? String(error.message) : '';

        if (/websocket/i.test(msg)) {
            return 'websocket';
        }
        if (/unable to establish connection|connection (closed|refused|lost|failed)|not connected/i.test(msg)) {
            return 'connection';
        }
        if (/certificate/i.test(msg)) {
            return 'certificate';
        }
        // QZ reports a missing queue as e.g. "Cannot find printer with name 'X'";
        // our own resolver throws "Printer not found: ...".
        if (/(cannot|could not|can't|unable to) (find|locate)[^.]*printer|printer[^.]*(not found|could not be found|does not exist|not installed)|no (such )?printer|unknown printer|invalid printer/i.test(msg)) {
            return 'printer_not_found';
        }
        return 'error';
    };

    // Export to global scope
    window.QZMessaging = QZMessaging;

})(window);