/**
 * Behaviour of the plugin's settings page: filtering the list of tills, marking
 * the PC you are sitting at, and confirming before a PC is forgotten.
 */

(function(window) {
    'use strict';

    var document = window.document;

    /** Does a till row pass the search box and the "problems" tickbox? */
    function matches(row, query, onlyProblems) {
        if (onlyProblems && !row.problem) {
            return false;
        }
        return row.text.toLowerCase().indexOf(String(query || '').trim().toLowerCase()) !== -1;
    }

    function all(root, selector) {
        return Array.prototype.slice.call(root.querySelectorAll(selector));
    }

    function filter() {
        var query = document.getElementById('qz-search').value;
        var only = document.getElementById('qz-problems').checked;

        all(document, '[data-row]').forEach(function(row) {
            row.hidden = !matches({
                text: row.getAttribute('data-search'),
                problem: row.getAttribute('data-problem') === '1'
            }, query, only);
        });
        ['[data-register-block]', '[data-branch-block]'].forEach(function(selector) {
            all(document, selector).forEach(function(block) {
                block.hidden = !block.querySelector('[data-row]:not([hidden])');
            });
        });
    }

    function markThisPc() {
        var id = window.QZIdentity && window.QZIdentity.getId();
        if (!id) {
            return;
        }
        all(document, '[data-pc-ids]').forEach(function(row) {
            if (row.getAttribute('data-pc-ids').split(' ').indexOf(id) !== -1) {
                row.querySelector('.qz-this-pc').hidden = false;
            }
        });
    }

    /** Reopen the tab named in the address, as after saving from Settings */
    function openTabFromHash(doc, hash) {
        if (!/^#[a-z_]+$/.test(hash || '')) {
            return;
        }
        var tab = doc.querySelector('.nav-tabs a[href="' + hash + '"]');
        if (tab) {
            tab.click();
        }
    }

    /**
     * Bootstrap doesn't put the chosen tab in the address. Saving posts to the
     * form's address and returns to it, so record it in both.
     */
    function rememberTab(history, tab, form) {
        var hash = tab.getAttribute('href');
        history.replaceState(null, '', hash);
        form.setAttribute('action', form.getAttribute('action').split('#')[0] + hash);
    }

    function init() {
        var form = document.getElementById('qz-config');
        if (!form) {
            return;
        }

        markThisPc();

        // Tabs and modals are Bootstrap's, driven by the markup
        all(document, '.toptabs .nav-tabs a').forEach(function(tab) {
            tab.addEventListener('click', function() {
                rememberTab(window.history, tab, form);
            });
        });
        document.addEventListener('click', function(e) {
            var target = e.target.closest ? e.target.closest('[data-goto],[data-confirm]') : null;
            if (!target) {
                return;
            }
            if (target.hasAttribute('data-goto')) {
                e.preventDefault();
                document.getElementById(target.getAttribute('data-goto')).click();
            } else if (!window.confirm(target.getAttribute('data-confirm'))) {
                e.preventDefault();
            }
        });

        openTabFromHash(document, window.location.hash);

        var search = document.getElementById('qz-search');
        search.addEventListener('input', filter);
        // Enter in the search box must not submit (and save) the form
        search.addEventListener('keydown', function(e) {
            if (e.key === 'Enter') {
                e.preventDefault();
            }
        });
        document.getElementById('qz-problems').addEventListener('change', filter);
    }

    window.QZConfigPage = { matches: matches, openTabFromHash: openTabFromHash, rememberTab: rememberTab };

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', init);
    } else {
        init();
    }

})(window);
