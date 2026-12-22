/**
 * Behaviour of the plugin's settings page: tabs, filtering the list of tills,
 * the details dialogs and marking the PC you are sitting at. Uses no Bootstrap
 * JavaScript, so it behaves the same on every supported Koha version.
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

    function showTab(name) {
        all(document, '[data-panel]').forEach(function(panel) {
            panel.hidden = panel.getAttribute('data-panel') !== name;
        });
        all(document, '[data-tab]').forEach(function(tab) {
            var active = tab.getAttribute('data-tab') === name;
            tab.className = active ? 'qz-tab qz-tab-active' : 'qz-tab';
            tab.setAttribute('aria-selected', active ? 'true' : 'false');
        });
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

    function init() {
        var form = document.getElementById('qz-config');
        if (!form) {
            return;
        }

        showTab(window.location.hash === '#settings' ? 'settings' : 'tills');
        markThisPc();

        document.addEventListener('click', function(e) {
            var target = e.target.closest ? e.target.closest('[data-tab],[data-details],[data-close],[data-confirm]') : null;
            if (!target) {
                return;
            }
            if (target.hasAttribute('data-tab')) {
                window.location.hash = target.getAttribute('data-tab');
                showTab(target.getAttribute('data-tab'));
            } else if (target.hasAttribute('data-details')) {
                document.getElementById(target.getAttribute('data-details')).showModal();
            } else if (target.hasAttribute('data-close')) {
                target.closest('dialog').close();
            } else if (!window.confirm(target.getAttribute('data-confirm'))) {
                e.preventDefault();
            }
        });

        window.addEventListener('hashchange', function() {
            showTab(window.location.hash === '#settings' ? 'settings' : 'tills');
        });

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

    window.QZConfigPage = { matches: matches };

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', init);
    } else {
        init();
    }

})(window);
