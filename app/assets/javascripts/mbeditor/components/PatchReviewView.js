'use strict';

// Review tab for a queued AI patch: every file and hunk as plain text in one
// scrolling list, with the same ticks the AI panel's Apply uses. The queue
// entry and its selection live in the panel (MbeditorAiReview); this view
// only reads them and writes ticks back, so there is one copy of the choice.
var PatchReviewView = function PatchReviewView(_ref) {
  var h = React.createElement;
  var R = window.MbeditorAiReview;
  var PS = window.MbeditorPatchSelect;

  var _tick = React.useState(0);
  var setTick = _tick[1];
  React.useEffect(function () { return R.subscribe(function () { setTick(function (n) { return n + 1; }); }); }, []);

  var _q = React.useState('');
  var query = _q[0];
  var setQuery = _q[1];
  var _cur = React.useState(0);
  var cur = _cur[0];
  var setCur = _cur[1];
  var bodyRef = React.useRef(null);

  var entry = R.entry(_ref.entryId);
  var parsed = entry && entry.parsed;

  // Hunk text split into numbered lines, once per parse (ticks reuse it).
  var model = React.useMemo(function () {
    return (parsed || []).map(function (f) {
      var added = 0;
      var removed = 0;
      var hunks = f.hunks.map(function (text) {
        var lines = text.replace(/\n$/, '').split('\n');
        var m = /^@@ -(\d+)(?:,\d+)? \+(\d+)/.exec(lines[0]) || [0, 1, 1];
        var o = +m[1];
        var n = +m[2];
        var rows = lines.slice(1).map(function (l) {
          var c = l.charAt(0);
          var row = { c: c, text: l.slice(1), lower: l.slice(1).toLowerCase() };
          if (c === '+') { row.n = n++; added++; } else if (c === '-') { row.o = o++; removed++; } else if (c === ' ') { row.o = o++; row.n = n++; }
          return row;
        });
        return { head: lines[0], rows: rows };
      });
      return { hunks: hunks, added: added, removed: removed, meta: f.header.replace(/\n$/, '').split('\n').filter(function (l) { return !/^(diff --git|index |--- |\+\+\+ )/.test(l); }) };
    });
  }, [parsed]);

  var needle = query.trim().toLowerCase();
  var occurrences = function (lower) {
    var count = 0;
    for (var at = lower.indexOf(needle); at !== -1; at = lower.indexOf(needle, at + needle.length)) count++;
    return count;
  };
  var mark = function (text) {
    if (!needle) return text;
    var out = [];
    var lower = text.toLowerCase();
    var from = 0;
    for (var at = lower.indexOf(needle); at !== -1; at = lower.indexOf(needle, from)) {
      if (at > from) out.push(text.slice(from, at));
      out.push(h('mark', { key: at, className: 'prv-hit' }, text.slice(at, at + needle.length)));
      from = at + needle.length;
    }
    if (!out.length) return text;
    if (from < text.length) out.push(text.slice(from));
    return out;
  };

  // Which hunks of each file show: all when the path matches, else those with a
  // changed line that does. Nothing is filtered without a query.
  var shown = [];
  var matchCount = 0;
  var fileCount = 0;
  var shownFiles = [];
  if (parsed) {
    parsed.forEach(function (f, i) {
      var m = model[i];
      if (!needle) { shown[i] = m.hunks.map(function () { return true; }); shownFiles[i] = true; return; }
      var pathHits = occurrences(f.path.toLowerCase());
      var hunkHits = m.hunks.map(function (hk) {
        return hk.rows.reduce(function (sum, r) { return sum + (r.c === '+' || r.c === '-' ? occurrences(r.lower) : 0); }, 0);
      });
      shown[i] = m.hunks.map(function (_hk, j) { return pathHits > 0 || hunkHits[j] > 0; });
      var hits = pathHits + hunkHits.reduce(function (a, b, j) { return a + (shown[i][j] ? b : 0); }, 0);
      shownFiles[i] = pathHits > 0 || hunkHits.some(Boolean);
      if (shownFiles[i]) fileCount++;
      matchCount += hits;
    });
  }


  React.useEffect(function () { setCur(0); }, [needle]);
  React.useEffect(function () {
    var body = bodyRef.current;
    if (!body) return;
    var marks = body.querySelectorAll('mark.prv-hit');
    marks.forEach(function (m) { m.classList.remove('prv-cur'); });
    var at = marks[matchCount ? cur % matchCount : 0];
    if (!at) return;
    at.classList.add('prv-cur');
    at.scrollIntoView({ block: 'center' });
  }, [needle, cur, matchCount]);

  if (!entry || !parsed) {
    return h('div', { className: 'combined-diff-viewer combined-diff-empty' }, entry ? 'Checking this patch\u2026' : 'This patch is no longer in the AI queue.');
  }

  var settled = entry.status === 'applied' || entry.status === 'skipped';
  var counts = PS.count(parsed, entry.sel);
  var setSel = function (i, next) {
    var sel = entry.sel.slice();
    sel[i] = next;
    R.setSel(entry.id, sel);
  };

  var onKey = function (ev) {
    if (ev.key === 'Enter' && matchCount) {
      ev.preventDefault();
      setCur(function (c) { return (c + (ev.shiftKey ? matchCount - 1 : 1)) % matchCount; });
    } else if (ev.key === 'Escape') {
      setQuery('');
    }
  };

  var renderFile = function (f, i) {
    var m = model[i];
    var s = entry.sel[i];
    var info = entry.byPath && entry.byPath[f.path];
    var skipped = !!(info && info.skipped);
    var locked = skipped || settled;
    var all = s.every(Boolean);
    var some = s.some(Boolean);
    var note = skipped ? (info.outcome === 'conflict' ? 'conflict, not applied' : 'already in the file, skipped') : info && info.outcome === 'merged' ? 'merged with your edits' : '';
    return h('section', { key: i, className: 'cdiff-file-segment prv-file' + (some ? '' : ' prv-off') + (skipped ? ' ai-diff-skipped' : '') },
      h('div', { className: 'cdiff-file-bar prv-file-bar' },
        h('input', {
          type: 'checkbox', checked: all, disabled: locked, 'aria-label': 'Include ' + f.path,
          ref: function (el) { if (el) el.indeterminate = some && !all; },
          onChange: function () { setSel(i, s.map(function () { return !all; })); }
        }),
        h('span', { className: 'ai-status ai-status-' + f.status }, f.status),
        h('span', { className: 'cdiff-file-name' }, f.from ? f.from + ' → ' + f.path : mark(f.path)),
        h('span', { className: 'prv-counts' }, '+' + m.added + ' −' + m.removed),
        note && h('span', { className: 'ai-note' }, note)),
      h('div', { className: 'prv-file-body' },
        m.hunks.length === 0 && m.meta.map(function (l, k) { return h('div', { key: k, className: 'cdiff-line cdiff-meta' }, l); }),
        m.hunks.map(function (hk, j) {
          if (!shown[i][j]) return null;
          var on = f.atomic ? s[0] : s[j];
          return h('div', { key: j, className: on ? 'prv-hunk' : 'prv-hunk prv-off' },
            h('div', { className: 'cdiff-line cdiff-hunk prv-hunk-head' },
              !f.atomic && h('input', {
                type: 'checkbox', checked: !!s[j], disabled: locked, 'aria-label': 'Include hunk',
                onChange: function () { var next = s.slice(); next[j] = !s[j]; setSel(i, next); }
              }),
              hk.head),
            hk.rows.map(function (r, k) {
              var kind = r.c === '+' ? ' cdiff-add' : r.c === '-' ? ' cdiff-del' : ' cdiff-ctx';
              var changed = r.c === '+' || r.c === '-';
              return h('div', { key: k, className: 'cdiff-line prv-line' + kind },
                h('span', { className: 'prv-no' }, r.o),
                h('span', { className: 'prv-no' }, r.n),
                h('span', { className: 'prv-code' }, r.c === '\\' ? '\\' + r.text : (r.c || ' '), r.c === '\\' ? null : changed ? mark(r.text) : r.text));
            }));
        })));
  };

  return h('div', { className: 'combined-diff-viewer prv' + (_ref.wrap ? ' prv-wrap' : '') },
    h('div', { className: 'combined-diff-toolbar' },
      h('span', { className: 'combined-diff-label' }, entry.name),
      h('span', { className: 'combined-diff-file-count' }, counts.selected + ' of ' + counts.total + ' selected'),
      h('input', {
        type: 'search', className: 'prv-search', placeholder: 'Search files and changes', 'aria-label': 'Search this patch',
        value: query, onChange: function (ev) { setQuery(ev.target.value); }, onKeyDown: onKey
      }),
      needle && h('span', { className: 'combined-diff-file-count', role: 'status' },
        matchCount + ' match' + (matchCount === 1 ? '' : 'es') + ' in ' + fileCount + ' file' + (fileCount === 1 ? '' : 's') + (matchCount ? ' (' + ((cur % matchCount) + 1) + ')' : '')),
      h('button', {
        type: 'button', className: 'import-conflict-btn import-conflict-btn-primary',
        disabled: settled || !R.apply || counts.selected === 0 || entry.status !== 'ready',
        title: R.apply ? '' : 'Open the AI panel to apply',
        onClick: function () { R.apply(entry.id); }
      }, 'Apply selected')),
    h('div', { className: 'combined-diff-body', ref: bodyRef },
      needle && matchCount === 0 && h('div', { className: 'combined-diff-empty' }, 'No matches.'),
      parsed.map(function (f, i) { return shownFiles[i] ? renderFile(f, i) : null; })));
};

window.PatchReviewView = PatchReviewView;
