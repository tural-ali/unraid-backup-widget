/* Dashboard tile behaviour (tile.php): one detail panel open at a time, kept
   across the 15 s refresh and across reloads; Escape closes it. */
(function () {
  'use strict';
  var KEY = 'bw2Open';
  var open = null;
  try { open = localStorage.getItem(KEY) || null; } catch (e) { open = null; }

  function save() {
    try { if (open) { localStorage.setItem(KEY, open); } else { localStorage.removeItem(KEY); } } catch (e) {}
  }

  function apply(root) {
    var dots = root.querySelectorAll('.bw2-dot');
    var rows = root.querySelectorAll('.bw2-prow');
    var panes = root.querySelectorAll('.bw2-pn');
    var i, found = false;
    for (i = 0; i < rows.length; i++) { rows[i].hidden = true; }
    for (i = 0; i < panes.length; i++) { panes[i].hidden = true; }
    for (i = 0; i < dots.length; i++) {
      var on = dots[i].getAttribute('data-cell') === open;
      dots[i].setAttribute('aria-expanded', on ? 'true' : 'false');
      if (on) {
        found = true;
        var row = document.getElementById(dots[i].getAttribute('aria-controls'));
        var pane = row ? row.querySelector('.bw2-pn[data-cell="' + open + '"]') : null;
        if (row) { row.hidden = false; }
        if (pane) { pane.hidden = false; }
      }
    }
    if (!found) { open = null; }
  }

  function bind(root) {
    root.addEventListener('click', function (ev) {
      var dot = ev.target.closest ? ev.target.closest('.bw2-dot') : null;
      if (!dot) { return; }
      var cell = dot.getAttribute('data-cell');
      open = open === cell ? null : cell;
      save();
      apply(root);
    });
    root.addEventListener('keydown', function (ev) {
      if (ev.key !== 'Escape' || !open) { return; }
      var dot = root.querySelector('.bw2-dot[data-cell="' + open + '"]');
      open = null;
      save();
      apply(root);
      if (dot) { dot.focus(); }
    });
  }

  function refresh() {
    var host = document.getElementById('bw2-host');
    if (!host) { return; }
    var req = new XMLHttpRequest();
    req.open('GET', '/plugins/backup-widget/tile-poll.php', true);
    req.onload = function () {
      if (req.status !== 200) { return; }
      var doc = new DOMParser().parseFromString(req.responseText, 'text/html');
      var next = doc.querySelector('#bw2');
      var cur = document.getElementById('bw2');
      if (!next || !cur) { return; }
      var focused = document.activeElement && cur.contains(document.activeElement)
        ? document.activeElement.getAttribute('data-cell') : null;
      var fresh = document.importNode(next, true);
      cur.parentNode.replaceChild(fresh, cur);
      bind(fresh);
      apply(fresh);
      if (focused) {
        var again = fresh.querySelector('.bw2-dot[data-cell="' + focused + '"]');
        if (again) { again.focus(); }
      }
    };
    req.send();
  }

  function start() {
    var root = document.getElementById('bw2');
    if (!root) { return; }
    bind(root);
    apply(root);
    if (window.bw2Timer) { clearInterval(window.bw2Timer); }
    window.bw2Timer = setInterval(function () {
      if (!document.getElementById('bw2')) { clearInterval(window.bw2Timer); window.bw2Timer = null; return; }
      if (document.hidden) { return; }
      refresh();
    }, 15000);
  }

  if (document.readyState === 'loading') { document.addEventListener('DOMContentLoaded', start); } else { start(); }
}());
