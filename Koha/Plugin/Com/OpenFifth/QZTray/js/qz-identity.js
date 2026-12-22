/**
 * Which PC is this? QZ Tray can only say from 2.2.2, and only while connected,
 * so each browser also keeps a random ID of its own. It is not tied to a user.
 */

(function(window) {
    'use strict';

    var ID_KEY = 'qzPcId';
    var HOSTNAME_KEY = 'qzPcHostname';

    // The hostname is also held for this page, in case storage is blocked
    var pageHostname = '';

    // Storage can be blocked by browser policy: everything here copes with that
    function read(key) {
        try {
            return window.localStorage.getItem(key) || '';
        } catch (e) {
            return '';
        }
    }

    function write(key, value) {
        try {
            window.localStorage.setItem(key, value);
            return true;
        } catch (e) {
            return false;
        }
    }

    window.QZIdentity = {
        /** 16 hex characters, or '' when it cannot be kept */
        getId: function() {
            var id = read(ID_KEY);
            if (id) {
                return id;
            }
            var bytes = window.crypto.getRandomValues(new Uint8Array(8));
            id = Array.prototype.map.call(bytes, function(b) {
                return (b < 16 ? '0' : '') + b.toString(16);
            }).join('');
            return write(ID_KEY, id) ? id : '';
        },

        /** The last hostname QZ Tray reported in this browser, or '' */
        getHostname: function() {
            return pageHostname || read(HOSTNAME_KEY);
        },

        setHostname: function(hostname) {
            if (hostname) {
                pageHostname = hostname;
                write(HOSTNAME_KEY, hostname);
            }
        },

        /** Add whatever identifies this PC to a report */
        report: function(fields) {
            var id = this.getId();
            var hostname = this.getHostname();
            if (id) {
                fields.pc_id = id;
            }
            if (hostname) {
                fields.hostname = hostname;
            }
            return fields;
        }
    };

})(window);
