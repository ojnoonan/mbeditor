'use strict';

// Round trip with a web chat, docked as a chat-like panel. The user types a
// task; mbeditor answers with the markdown bundle to upload and a message to
// paste. Patches the chat returns are dropped back in, checked, and applied.
// No AI service is called. Refreshing open tabs after an apply is left to the
// files_changed broadcast the server sends for the write.
// The "Files" view picks what the bundle holds: a set of groups of folders and files (open tabs, related files,
// branch changes, hand-picked), flattened and deduplicated when it is built.
function aiKnownPaths(nodes, into) {
  nodes.forEach(function (n) {
    into[n.path] = n.type;
    aiKnownPaths(n.children || [], into);
  });
  return into;
}

// The Rails starting point: these root folders and files, whichever exist. It is
// the selection whenever nothing is saved (first open, or remembering is off).
var AI_RAILS_DIRS = ['app', 'config', 'db', 'docs', 'lib', 'test', 'spec'];
var AI_RAILS_FILES = /^(Gemfile|Gemfile\.lock|Rakefile|config\.ru|\.rubocop\.yml|README.*)$/;

function aiRailsDefaults(treeData, hidden) {
  return treeData.filter(function (n) {
    if (hidden.indexOf(n.path) !== -1) return false;
    return n.type === 'folder' ? AI_RAILS_DIRS.indexOf(n.name) !== -1 : AI_RAILS_FILES.test(n.name);
  }).map(function (n) { return n.path; });
}

function aiHumanSize(bytes) {
  return bytes >= 1048576 ? (bytes / 1048576).toFixed(1) + ' MB' : Math.max(1, Math.round(bytes / 1024)) + ' KB';
}

// A pasted bundle lands entirely in the chat's context; no sandbox sees it.
var AI_PASTE_TOKEN_WARN = 100000;

// Model constants from the tree: app/models/**/*.rb minus concerns, path
// camelized the way the server camelizes the query (admin/user_role.rb ->
// Admin::UserRole).
function aiModelNames(nodes, into) {
  nodes.forEach(function (n) {
    if (n.type === 'file') {
      var m = /^app\/models\/(.+)\.rb$/.exec(n.path || '');
      if (m && m[1].indexOf('concerns/') !== 0) {
        into.push(m[1].split('/').map(function (seg) {
          return seg.split('_').map(function (w) { return w.charAt(0).toUpperCase() + w.slice(1); }).join('');
        }).join('::'));
      }
    } else {
      aiModelNames(n.children || [], into);
    }
  });
  return into;
}

// What a chip's add did, in words: how many paths were new, and why the rest were not.
function aiAddNote(out) {
  if (out.added > 0) {
    return 'Added ' + out.added + ' file' + (out.added === 1 ? '' : 's') + '.' +
      (out.covered ? ' ' + out.covered + ' already included' + (out.via.length ? ' via ' + out.via.join(', ') : '') + '.' : '');
  }
  return out.covered
    ? 'Nothing new: all ' + out.covered + ' already included' + (out.via.length ? ' via ' + out.via.join(', ') : ' in this export') + '.'
    : 'Nothing to add.';
}

// "Related to model...": pick a model from the datalist, get its files as a checklist.
// Direct hits start ticked, one-step-out hits unticked; nothing joins the export
// until "Add selected" hands the ticked paths to onAdd. The fetch fires on its
// own, debounced, only when the text equals a known model (case-insensitive),
// so half-typed names never hit the server's "Enter a model name" error.
var AiRelatedPicker = function AiRelatedPicker(_ref) {
  var h = React.createElement;
  var _q = React.useState('');
  var q = _q[0];
  var setQ = _q[1];
  var _st = React.useState({ busy: false, error: null, result: null, ticks: {}, added: null });
  var st = _st[0];
  var setSt = _st[1];

  var models = React.useMemo(function () { return aiModelNames(_ref.treeData, []).sort(); }, [_ref.treeData]);

  React.useEffect(function () {
    var typed = q.trim().toLowerCase();
    var model = typed && models.filter(function (m) { return m.toLowerCase() === typed; })[0];
    if (!model) {
      if (q) setSt({ busy: false, error: null, result: null, ticks: {}, added: null });
      return undefined;
    }
    var cancelled = false;
    var timer = setTimeout(function () {
      setSt({ busy: true, error: null, result: null, ticks: {}, added: null });
      fetch(window.mbeditorBasePath() + '/related_files?q=' + encodeURIComponent(model)).then(function (r) {
        return r.json().then(function (body) {
          if (!r.ok) throw new Error(body.error || ('HTTP ' + r.status));
          return body;
        });
      }).then(function (body) {
        if (cancelled) return;
        var ticks = {};
        body.files.forEach(function (f) { ticks[f.path] = f.direct; });
        setSt({ busy: false, error: null, result: Object.assign({ model: model }, body), ticks: ticks, added: null });
      }, function (err) {
        if (!cancelled) setSt({ busy: false, error: err.message || 'Request failed', result: null, ticks: {}, added: null });
      });
    }, 300);
    return function () { cancelled = true; clearTimeout(timer); };
  }, [q, models]);

  var ticked = st.result ? st.result.files.filter(function (f) { return st.ticks[f.path]; }) : [];
  var add = function () {
    var notes = {};
    ticked.forEach(function (f) { notes[f.path] = f.reason; });
    var out = _ref.onAdd(ticked.map(function (f) { return f.path; }), st.result.model, notes);
    setQ('');
    setSt({ busy: false, error: null, result: null, ticks: {}, added: out });
  };

  return h('div', { className: 'ai-related' },
    h('div', { className: 'ai-dir-row' },
      h('input', {
        type: 'text', value: q, list: 'ai-related-models', placeholder: 'Model, e.g. User', 'aria-label': 'Related to model',
        onChange: function (e) { setQ(e.target.value); }
      }),
      h('datalist', { id: 'ai-related-models' }, models.map(function (m) { return h('option', { key: m, value: m }); }))),
    st.busy && h('div', { className: 'ai-hint' }, 'Finding...'),
    st.error && h('div', { className: 'ai-error' }, st.error),
    st.added !== null && h('div', { className: 'ai-result' }, aiAddNote(st.added)),
    st.result && h('div', null,
      h('p', { className: 'ai-hint' }, st.result.files.length ? 'Suggested' : 'Nothing found.'),
      st.result.capped && h('div', { className: 'ai-error' }, 'Many files mention it, so the list of references is cut short.'),
      h('ul', { className: 'ai-dir-list' },
        st.result.files.map(function (f) {
          return h('li', { key: f.path },
            h('label', { title: f.path },
              h('input', {
                type: 'checkbox', checked: !!st.ticks[f.path],
                onChange: function () {
                  var ticks = Object.assign({}, st.ticks);
                  ticks[f.path] = !ticks[f.path];
                  setSt(Object.assign({}, st, { ticks: ticks }));
                }
              }),
              ' ' + f.path + ' ', h('span', { className: 'ai-hint' }, f.reason)));
        })),
      st.result.files.length > 0 && h('button', {
        type: 'button', className: 'import-conflict-btn', disabled: ticked.length === 0, onClick: add
      }, 'Add selected (' + ticked.length + ')')));
};

// related_files?path= answers groups of {path, kind?}, one group (custom) nested a level deeper.
function aiFlattenRelated(data, into, notes) {
  Object.keys(data || {}).forEach(function (k) {
    var v = data[k];
    if (Array.isArray(v)) {
      v.forEach(function (f) { if (f && f.path) { into.push(f.path); notes[f.path] = f.kind || k; } });
    } else if (v && typeof v === 'object') {
      aiFlattenRelated(v, into, notes);
    }
  });
}

// The fenced diff blocks of a chat reply, one per block; the whole text when it has none.
function aiSplitReply(text) {
  var blocks = [];
  var re = /^```[^\n]*\n([\s\S]*?)^```[ \t]*$/gm;
  var m;
  while ((m = re.exec(text))) {
    if (/^(diff --git |--- )/m.test(m[1])) blocks.push(m[1]);
  }
  return blocks.length ? blocks : [text];
}

function aiFirstLine(s) {
  return String(s || '').split('\n')[0];
}

function aiClock() {
  var d = new Date();
  return ('0' + d.getHours()).slice(-2) + ':' + ('0' + d.getMinutes()).slice(-2);
}

// A reference the user attached to a message: { type: 'lines', path, start, end },
// { type: 'file', path }, or a Live site pick { type: 'element', selector, text,
// template?, components?: [{ name, path?, line?, bundle? }] }. The text form is
// what the chat sees.
function aiLineSpan(r) {
  return r.start === r.end ? String(r.start) : r.start + '-' + r.end;
}
function aiQuoted(text) {
  return text ? ' "' + text + '"' : '';
}
function aiElementText(r) {
  return ['element ' + r.selector + aiQuoted(r.text) + (r.template ? ' in ' + r.template : '')].concat((r.components || []).map(function (c) {
    return 'component ' + c.name + (c.path ? ' ' + c.path + (c.line ? ':' + c.line : '') : '') + (c.bundle ? ' (bundle ' + c.bundle + ')' : '');
  })).join('; ');
}
function aiRefText(r) {
  if (r.type === 'element') return aiElementText(r);
  return r.type === 'lines' ? r.path + ':' + aiLineSpan(r) : r.path;
}
function aiRefLabel(r) {
  if (r.type === 'element') return r.selector.split(' > ').pop() + aiQuoted(r.text && r.text.length > 30 ? r.text.slice(0, 29) + '…' : r.text);
  var name = r.path.split('/').pop();
  return r.type === 'lines' ? name + ':' + aiLineSpan(r) : name;
}

// The message to paste. Only the task and its references: the bundle .md
// already carries the protocol and prompt.
function aiMessage(round) {
  var text = 'TASK: ' + round.task;
  if (round.refs.length) text += '\n\nReferences:\n' + round.refs.map(function (r) { return '- ' + aiRefText(r); }).join('\n');
  return text;
}

function aiFileIcon(path) {
  return window.getFileIcon ? window.getFileIcon(String(path || '').split('/').pop()) : 'codicon codicon-file-code';
}

function aiLooksLikeDiff(text) {
  return /^(diff --git |--- |From [0-9a-f]{7,40} )/m.test(text) && /^@@ /m.test(text);
}

// Adds a reference to the composer and opens the panel. Called by the editor's
// "Add to AI message" action as well as the @ picker.
window.MbeditorAiAddRef = function (ref) {
  var refs = EditorStore.getState().aiDraftRefs || [];
  if (!refs.some(function (r) { return aiRefText(r) === aiRefText(ref); })) refs = refs.concat(ref);
  EditorStore.setState({ aiDraftRefs: refs, isAiPanelVisible: true });
};

// Server-saved panel state under the workspace's tmp dir, loaded once per
// page. Saves wait for a good load so a failed GET never overwrites the file
// with an empty list.
function aiPersisted(path, key) {
  var p = { loaded: false, saved: null, timer: null, promise: null };
  p.load = function (base) {
    if (!p.promise) {
      p.promise = axios.get(base + path).then(function (resp) {
        var v = (resp.data && resp.data[key]) || [];
        p.saved = JSON.stringify(v);
        p.loaded = true;
        return v;
      }, function () { return null; });
    }
    return p.promise;
  };
  p.save = function (base, value) {
    if (!p.loaded) return;
    clearTimeout(p.timer);
    p.timer = setTimeout(function () {
      var json = JSON.stringify(value);
      if (json === p.saved) return;
      p.saved = json;
      var body = {};
      body[key] = value;
      axios.post(base + path, body)["catch"](function () { p.saved = null; });
    }, 500);
  };
  return p;
}
var aiQueueStore = aiPersisted('/ai_queue', 'queue');
var aiThreadStore = aiPersisted('/ai_thread', 'rounds');

// The panel's state outlives the panel: closing and reopening it keeps the
// thread, the apply queue and the half-typed message.
var aiKept = { queue: [], rounds: [], nextId: 1, pasted: 0, draft: '', load: null };

// What the review tab sees of the panel. The tab reads the queue straight from
// aiKept and writes ticks back here; the panel, when mounted, follows via
// aiPublish. `apply` exists only while the panel is mounted.
var aiListeners = [];
var aiPublish = function () { aiListeners.slice().forEach(function (f) { f(); }); };
window.MbeditorAiReview = {
  entry: function (id) { return aiKept.queue.filter(function (e) { return e.id === id; })[0]; },
  subscribe: function (fn) {
    aiListeners.push(fn);
    return function () { aiListeners = aiListeners.filter(function (f) { return f !== fn; }); };
  },
  setSel: function (id, sel) {
    aiKept.queue = aiKept.queue.map(function (e) { return e.id === id ? Object.assign({}, e, { sel: sel }) : e; });
    aiPublish();
  },
  apply: null
};

var aiQueueWire = function (queue) {
  return queue.map(function (e) {
    var o = { name: e.name, patch: e.patch, status: e.status };
    if (e.appliedAt) o.appliedAt = e.appliedAt;
    if (e.round) o.round = e.round;
    return o;
  });
};

// Applied and skipped entries are never rechecked, so their preview comes
// from the saved text.
var aiRestoreEntry = function (e) {
  var settled = e.status === 'applied' || e.status === 'skipped';
  var entry = { id: aiKept.nextId++, name: e.name, patch: e.patch, status: settled ? e.status : 'checking' };
  if (e.appliedAt) entry.appliedAt = e.appliedAt;
  if (e.round) entry.round = e.round;
  if (settled) {
    var parsed = window.MbeditorPatchSelect.parse(e.patch || '');
    Object.assign(entry, { parsed: parsed, sel: window.MbeditorPatchSelect.defaultSelection(parsed), byPath: {} });
  }
  return entry;
};

// Adopts what the server saved, once per page, unless something was already
// added locally while the GETs were in flight.
var aiLoadKept = function (base) {
  if (!aiKept.load) {
    aiKept.load = Promise.all([aiQueueStore.load(base), aiThreadStore.load(base)]).then(function (res) {
      if (res[0] && !aiKept.queue.length) {
        aiKept.queue = res[0].map(aiRestoreEntry);
      }
      if (res[1] && !aiKept.rounds.length) aiKept.rounds = res[1];
    });
  }
  return aiKept.load;
};

var AiPanel = function AiPanel(_ref) {
  var h = React.createElement;
  var treeData = _ref.treeData || [];
  var onClose = _ref.onClose;
  var prefs = _ref.editorPrefs || {};
  var setPrefs = _ref.setEditorPrefs;
  var draftRefs = _ref.draftRefs || [];
  var remember = prefs.rememberAiSelection !== false;
  var base = window.mbeditorBasePath();
  var PS = window.MbeditorPatchSelect;

  // 'thread' (the chat) or 'files' (what goes into the bundle).
  var _view = React.useState('thread');
  var view = _view[0];
  var setView = _view[1];

  // Export groups: [{id, label, paths, notes}]; null until the server's saved
  // selection (and the hidden list) has arrived. The export is their union.
  var _groups = React.useState(null);
  var groups = _groups[0] || [];
  var loaded = _groups[0] !== null;
  var groupsRef = React.useRef([]);
  var _hidden = React.useState([]);
  var hidden = _hidden[0];
  var setHidden = _hidden[1];
  var _open = React.useState({});
  var open = _open[0];
  var setOpen = _open[1];
  var _filter = React.useState('');
  var filter = _filter[0];
  var setFilter = _filter[1];
  var _chip = React.useState({ busy: false, note: null });
  var chip = _chip[0];
  var setChip = _chip[1];
  var _historyPop = React.useState(null);
  var historyPop = _historyPop[0];
  var setHistoryPop = _historyPop[1];
  var _modelPop = React.useState(null);
  var modelPop = _modelPop[0];
  var setModelPop = _modelPop[1];
  var _exp = React.useState({ busy: false, error: null, stats: null, pendingCopy: null, notice: null });
  var exp = _exp[0];
  var setExp = _exp[1];
  var _showPrompt = React.useState(false);
  var showPrompt = _showPrompt[0];
  var setShowPrompt = _showPrompt[1];

  // The prompt for what Download would produce right now, plus the part count
  // and size the server computed for it. Fetched ahead of the click so
  // writeText can run synchronously and keep the user gesture in Safari.
  var _split = React.useState(false);
  var split = _split[0];
  var setSplit = _split[1];
  var _prompt = React.useState(null);
  var promptInfo = _prompt[0];
  var setPromptInfo = _prompt[1];

  // The editable guidance text (null until loaded) and a counter that makes
  // the preview refetch once a save has landed.
  var _ptext = React.useState(null);
  var promptText = _ptext[0];
  var setPromptText = _ptext[1];
  var _prev = React.useState(0);
  var promptRev = _prev[0];
  var setPromptRev = _prev[1];
  var saveTimer = React.useRef(null);
  var pendingText = React.useRef(null);

  // The file name template. Until the one-time migration has run, an old
  // name/branch/timestamp triple is shown as the template it becomes.
  var _migrated = React.useState(false);
  var migrated = _migrated[0];
  var setMigrated = _migrated[1];
  var legacyName = function () {
    return (prefs.aiBundleName || '{project}') + '-' + (prefs.aiBundleBranch || '{branch}') + (prefs.aiBundleTimestamp === false ? '' : '-{timestamp}');
  };
  var template = migrated || (prefs.aiBundleName || '').indexOf('{') !== -1 ? (prefs.aiBundleName || '') : legacyName();
  React.useEffect(function () {
    if ((prefs.aiBundleName || '').indexOf('{') === -1) {
      var t = legacyName();
      setPrefs(function (p) { return Object.assign({}, p, { aiBundleName: t }); });
    }
    setMigrated(true);
  }, []);

  // Apply queue, restored from aiKept. qRef mirrors it so a sequence of
  // applies reads what the previous step wrote.
  var _queue = React.useState(aiKept.queue);
  var queue = _queue[0];
  var setQueue = _queue[1];
  var qRef = React.useRef(aiKept.queue);
  var _result = React.useState({ text: '', error: false, busy: false });
  var result = _result[0];
  var setResult = _result[1];
  var nextId = React.useRef(aiKept.nextId);
  var pastedCount = React.useRef(aiKept.pasted);

  // The thread: rounds of { id, task, refs, createdAt, bundleName? }.
  var _rounds = React.useState(aiKept.rounds);
  var rounds = _rounds[0];
  var setRounds = function (next) {
    aiKept.rounds = next;
    _rounds[1](next);
  };
  var _draft = React.useState(aiKept.draft);
  var draft = _draft[0];
  var setDraft = function (text) {
    aiKept.draft = text;
    _draft[1](text);
  };
  var _copiedId = React.useState(null);
  var copiedId = _copiedId[0];
  var setCopiedId = _copiedId[1];
  // The @ picker: { start, query, active } while typing a mention.
  var _mention = React.useState(null);
  var mention = _mention[0];
  var setMention = _mention[1];
  var composerRef = React.useRef(null);
  var threadRef = React.useRef(null);

  var defaultsPending = React.useRef(false);
  React.useEffect(function () {
    if (!defaultsPending.current || !treeData.length) return;
    defaultsPending.current = false;
    setGroups([{ id: 'rails', label: 'Rails defaults', paths: aiRailsDefaults(treeData, hidden), notes: {} }]);
  }, [treeData]);

  var knownPaths = React.useMemo(function () { return aiKnownPaths(treeData, {}); }, [treeData]);

  var setGroups = function (next) {
    groupsRef.current = next;
    _groups[1](next);
  };

  // A saved path that has since been deleted would 404 the whole export, so
  // saved paths are checked against the tree (when it has loaded).
  React.useEffect(function () {
    var cancelled = false;
    axios.get(base + '/ai_selection').then(function (resp) {
      if (cancelled) return;
      var hide = resp.data.hidden || [];
      var saved = remember && Array.isArray(resp.data.groups) ? resp.data.groups
        : remember && Array.isArray(resp.data.dirs) ? [{ id: 'picked', label: 'Picked', paths: resp.data.dirs, notes: {} }] : null;
      if (saved && treeData.length) saved = saved.map(function (g) { return Object.assign({}, g, { paths: g.paths.filter(function (d) { return knownPaths[d]; }) }); });
      setHidden(hide);
      // Defaults need the tree; if it has not arrived yet the effect below fills them in.
      defaultsPending.current = !saved && !treeData.length;
      setGroups(saved || [{ id: 'rails', label: 'Rails defaults', paths: aiRailsDefaults(treeData, hide), notes: {} }]);
    }, function () {
      if (!cancelled) setGroups([{ id: 'rails', label: 'Rails defaults', paths: aiRailsDefaults(treeData, []), notes: {} }]);
    });
    return function () { cancelled = true; };
  }, []);

  var flushPrompt = function () {
    clearTimeout(saveTimer.current);
    var text = pendingText.current;
    if (text === null) return;
    pendingText.current = null;
    axios.post(base + '/ai_prompt', { text: text }).then(function () {
      setPromptRev(function (n) { return n + 1; });
    }, function () { /* the preview keeps showing the last saved prompt */ });
  };
  var editPrompt = function (text) {
    setPromptText(text);
    pendingText.current = text;
    clearTimeout(saveTimer.current);
    saveTimer.current = setTimeout(flushPrompt, 500);
  };
  React.useEffect(function () {
    axios.get(base + '/ai_prompt').then(function (resp) {
      if (pendingText.current === null) setPromptText(resp.data.text);
    }, function () { /* the textarea stays disabled */ });
    return flushPrompt;
  }, []);

  // Paths the export names, once each, minus any inside another named folder.
  var uniquePaths = function (gs) {
    var seen = {};
    gs.forEach(function (g) { g.paths.forEach(function (p) { seen[p] = true; }); });
    return Object.keys(seen);
  };
  var rootsOf = function (all) {
    return all.filter(function (p) { return !all.some(function (d) { return d !== p && p.indexOf(d + '/') === 0; }); });
  };
  var selectedPaths = rootsOf(uniquePaths(groups));
  var selectedSet = {};
  selectedPaths.forEach(function (p) { selectedSet[p] = true; });

  var commit = function (next) {
    setGroups(next);
    if (remember) axios.post(base + '/ai_selection', { dirs: rootsOf(uniquePaths(next)), groups: next })["catch"](function () { /* the selection just is not remembered */ });
  };

  // Adds paths as one group (merging into a group of the same id). Paths already
  // in the export are not new; the result says how many were and which folders
  // covered the rest.
  var addGroup = function (id, label, paths, notes) {
    var current = groupsRef.current;
    var all = uniquePaths(current);
    var fresh = [];
    var via = [];
    var covered = 0;
    paths.forEach(function (p) {
      var dir = all.filter(function (d) { return d === p || p.indexOf(d + '/') === 0; })[0];
      if (!dir) { fresh.push(p); return; }
      covered++;
      if (dir !== p && via.indexOf(dir) === -1) via.push(dir);
    });
    if (fresh.length) {
      var existing = current.filter(function (g) { return g.id === id; })[0];
      var merged = { id: id, label: label, paths: (existing ? existing.paths : []).concat(fresh), notes: Object.assign({}, existing && existing.notes, notes) };
      commit(existing ? current.map(function (g) { return g.id === id ? merged : g; }) : current.concat(merged));
    }
    return { added: fresh.length, covered: covered, via: via };
  };
  var addPicked = function (path) { addGroup('picked', 'Picked', [path], {}); };
  var removePath = function (path) {
    commit(groupsRef.current.map(function (g) {
      return Object.assign({}, g, { paths: g.paths.filter(function (p) { return p !== path; }) });
    }).filter(function (g) { return g.paths.length; }));
  };

  var openTabPaths = [];
  EditorStore.getState().panes.forEach(function (p) {
    p.tabs.forEach(function (t) { if (knownPaths[t.path] === 'file' && openTabPaths.indexOf(t.path) === -1) openTabPaths.push(t.path); });
  });
  var gitInfo = EditorStore.getState().gitInfo;
  // unpushedFiles is the branch's commits since its merge-base with the base
  // branch; workingTree adds what is not committed yet.
  var branchPaths = gitInfo && gitInfo.ok !== false
    ? (gitInfo.unpushedFiles || []).concat(gitInfo.workingTree || []).map(function (f) {
        // An untracked folder comes back as one "dir/" entry.
        return { path: f.path.replace(/\/$/, ''), status: f.status || '' };
      }).filter(function (f, i, all) {
        return !/D/.test(f.status) && knownPaths[f.path] &&
          all.findIndex(function (g) { return g.path === f.path; }) === i;
      }).map(function (f) { return f.path; }) : [];

  var chipAdd = function (id, label, paths, notes) {
    setChip({ busy: false, note: paths.length ? aiAddNote(addGroup(id, label, paths, notes || {})) : 'No files found for that.' });
  };
  var addRelatedToTabs = function () {
    setChip({ busy: true, note: null });
    Promise.all(openTabPaths.map(function (p) {
      return axios.get(base + '/related_files', { params: { path: p } }).then(function (r) { return r.data; }, function () { return {}; });
    })).then(function (all) {
      var paths = [];
      var notes = {};
      all.forEach(function (data) { aiFlattenRelated(data, paths, notes); });
      var seen = {};
      paths = paths.filter(function (p) { if (seen[p] || openTabPaths.indexOf(p) !== -1) return false; seen[p] = true; return true; });
      chipAdd('rel-tabs', 'Related to open tabs', paths, notes);
    });
  };

  var bundleBody = { paths: selectedPaths, split: split, name: template };
  var postBundle = function (extra) {
    return fetch(base + '/ai_bundle', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Mbeditor-Client': '1' },
      body: JSON.stringify(Object.assign({}, bundleBody, extra))
    });
  };
  var selectionKey = JSON.stringify(bundleBody);

  // Debounced; a response for an older selection is dropped.
  React.useEffect(function () {
    if (!loaded) return undefined;
    setPromptInfo(null);
    var cancelled = false;
    var timer = setTimeout(function () {
      postBundle({ prompt: 1 }).then(function (r) {
        if (r.ok) {
          return r.text().then(function (text) {
            return {
              text: text, parts: parseInt(r.headers.get('X-Mbeditor-Bundle-Parts'), 10) || 1, bytes: parseInt(r.headers.get('X-Mbeditor-Bundle-Bytes'), 10) || 0,
              files: parseInt(r.headers.get('X-Mbeditor-Bundle-Files'), 10) || 0, filename: r.headers.get('X-Mbeditor-Bundle-Filename') || ''
            };
          });
        }
        return r.json().catch(function () { return {}; }).then(function (body) {
          return { error: (body && body.error) || ('HTTP ' + r.status) };
        });
      }).then(function (info) {
        if (!cancelled) setPromptInfo(info);
      }, function () {
        if (!cancelled) setPromptInfo({ error: 'Could not check the selection' });
      });
    }, 300);
    return function () { cancelled = true; clearTimeout(timer); };
  }, [selectionKey, loaded, promptRev]);

  var errorMessage = function (err) {
    return (err && err.response && err.response.data && err.response.data.error) || (err && err.message) || 'Request failed';
  };

  var fetchBundle = function () {
    return postBundle().then(function (resp) {
      if (!resp.ok) {
        return resp.json().catch(function () { return {}; }).then(function (body) {
          throw new Error((body && body.error) || ('HTTP ' + resp.status));
        });
      }
      var disposition = resp.headers.get('Content-Disposition');
      var match = disposition && disposition.match(/filename="([^"]+)"/);
      var num = function (name) { return parseInt(resp.headers.get(name), 10) || 0; };
      return resp.blob().then(function (blob) {
        return {
          blob: blob, filename: (match && match[1]) || 'bundle.md',
          stats: {
            files: num('X-Mbeditor-Bundle-Files'), bytes: num('X-Mbeditor-Bundle-Bytes')
          }
        };
      });
    });
  };

  var idle = { busy: false, error: null, stats: null, pendingCopy: null, notice: null };

  // roundId: the thread round whose card started it, which keeps the name.
  var download = function (roundId) {
    setExp(Object.assign({}, idle, { busy: true }));
    fetchBundle().then(function (r) {
      var objectUrl = URL.createObjectURL(r.blob);
      var link = document.createElement('a');
      link.href = objectUrl;
      link.download = r.filename;
      link.rel = 'noopener';
      document.body.appendChild(link);
      link.click();
      document.body.removeChild(link);
      setTimeout(function () { URL.revokeObjectURL(objectUrl); }, 60000);
      setExp(Object.assign({}, idle, { stats: Object.assign({ filename: r.filename }, r.stats) }));
      if (typeof roundId === 'string') {
        setRounds(aiKept.rounds.map(function (x) { return x.id === roundId ? Object.assign({}, x, { bundleName: r.filename }) : x; }));
      }
    }).catch(function (err) {
      setExp(Object.assign({}, idle, { error: err.message || 'network error' }));
    });
  };

  var copied = function (stats) {
    setExp(Object.assign({}, idle, { stats: Object.assign({ filename: 'Copied' }, stats), notice: 'Copied to clipboard.' }));
  };

  var copyFailed = function (err) {
    setExp(Object.assign({}, idle, { error: 'Could not copy: ' + (err && err.message || 'clipboard unavailable') }));
  };

  var writeClipboard = function (text, stats) {
    return navigator.clipboard.writeText(text).then(function () { copied(stats); }, copyFailed);
  };

  // Safari drops the user gesture across an async fetch, so where ClipboardItem
  // exists the write starts synchronously inside the click and is handed a
  // promise for the text. An oversized bundle rejects that promise, so nothing
  // is copied, and the text kept in `big` goes to "Copy anyway", which writes
  // inside its own click.
  var copyBundle = function () {
    setExp(Object.assign({}, idle, { busy: true }));
    var big = null;
    var stats = null;
    var buildError = null;
    var load = fetchBundle().then(function (r) {
      stats = r.stats;
      return r.blob.text().then(function (text) {
        if (r.stats.bytes / 4 > AI_PASTE_TOKEN_WARN) {
          big = text;
          throw new Error('Over ' + AI_PASTE_TOKEN_WARN.toLocaleString() + ' tokens, not copied');
        }
        return text;
      });
    }, function (err) {
      buildError = err;
      throw err;
    });
    var fail = function (err) {
      if (big !== null) setExp(Object.assign({}, idle, { pendingCopy: { text: big, stats: stats } }));
      else if (buildError) setExp(Object.assign({}, idle, { error: 'Could not build bundle: ' + (buildError.message || 'request failed') }));
      else copyFailed(err);
    };
    if (window.ClipboardItem && navigator.clipboard && navigator.clipboard.write) {
      var item = new ClipboardItem({
        'text/plain': load.then(function (text) { return new Blob([text], { type: 'text/plain' }); })
      });
      navigator.clipboard.write([item]).then(function () { copied(stats); }, fail);
    } else {
      load.then(function (text) { return writeClipboard(text, stats); }, fail);
    }
  };

  // ---- Apply queue ----------------------------------------------------------

  var setQueueAll = function (next) {
    qRef.current = next;
    aiKept.queue = next;
    setQueue(next);
    aiPublish();
  };
  var upd = function (id, fields) {
    setQueueAll(qRef.current.map(function (e) { return e.id === id ? Object.assign({}, e, fields) : e; }));
  };
  var entryOf = function (id) { return qRef.current.filter(function (e) { return e.id === id; })[0]; };

  var postPatch = function (text, extra) {
    return axios.post(base + '/apply_patch', Object.assign({ patch: text }, extra));
  };

  // Checks an entry against the workspace as it is now. A check with conflicts
  // still answers 200 with ok:false; a missing outcome is a clean file (old server).
  var checkEntry = function (id) {
    var e = entryOf(id);
    if (!e) return Promise.resolve();
    upd(id, { status: 'checking', error: null });
    return postPatch(e.patch, { check: true }).then(function (resp) {
      var data = resp.data;
      var files = (data.files || []).map(function (f) {
        var o = Object.assign({ outcome: 'clean' }, f);
        o.skipped = o.outcome === 'already_applied' || o.outcome === 'conflict';
        return o;
      });
      var diff = data.patch || '';
      var parsed = PS.parse(diff);
      var byPath = {};
      files.forEach(function (f) { byPath[f.path] = f; });
      var sel = PS.defaultSelection(parsed).map(function (s, i) { return byPath[parsed[i].path] && byPath[parsed[i].path].skipped ? s.map(function () { return false; }) : s; });
      var conflicts = files.filter(function (f) { return f.outcome === 'conflict'; });
      var already = files.filter(function (f) { return f.outcome === 'already_applied'; }).length;
      var status = conflicts.length || data.ok === false ? 'conflict' : files.length && already === files.length ? 'already' : 'ready';
      upd(id, {
        exportBranches: data.export_branches || [],
        status: status, files: files, diff: diff, parsed: parsed, sel: sel, byPath: byPath, already: already,
        merged: files.filter(function (f) { return f.outcome === 'merged'; }).length,
        conflicts: conflicts.length, error: conflicts.length || data.ok === false ? aiFirstLine((conflicts[0] && conflicts[0].error) || data.error) || 'Does not apply' : null
      });
    }, function (err) {
      upd(id, { status: 'error', error: errorMessage(err), files: null, parsed: null });
    });
  };

  // New entries belong to the latest round: the message they answer.
  var enqueue = function (items) {
    var last = aiKept.rounds[aiKept.rounds.length - 1];
    var ids = [];
    var next = qRef.current.concat(items.map(function (it) {
      var id = nextId.current++;
      ids.push(id);
      var entry = { id: id, name: it.name || 'Pasted ' + (++pastedCount.current), patch: it.text, status: 'checking' };
      if (last) entry.round = last.id;
      return entry;
    }));
    setQueueAll(next);
    ids.forEach(checkEntry);
  };
  var addReply = function (text) {
    if (!text.trim()) return;
    enqueue(aiSplitReply(text).map(function (t) { return { text: t }; }));
  };
  var addFiles = function (files) {
    Array.prototype.slice.call(files || []).forEach(function (f) {
      f.text().then(function (text) { if (text.trim()) enqueue([{ name: f.name, text: text }]); });
    });
  };

  var dirtyTouched = function (e) {
    var touched = {};
    PS.touchedPaths(e.parsed, e.sel, e.files).forEach(function (p) { touched[p] = true; });
    var names = [];
    EditorStore.getState().panes.forEach(function (p) {
      p.tabs.forEach(function (t) { if (t.dirty && touched[t.path]) names.push(t.path); });
    });
    return names;
  };

  var unsettled = function (e) { return e.status !== 'applied' && e.status !== 'skipped'; };
  var recheckRest = function () {
    return qRef.current.filter(function (e) { return unsettled(e) && e.status !== 'checking'; }).reduce(function (chain, e) {
      return chain.then(function () { return checkEntry(e.id); });
    }, Promise.resolve());
  };

  React.useEffect(function () {
    Object.assign(aiKept, { nextId: nextId.current, pasted: pastedCount.current });
  }, [queue]);

  // Save when the persisted fields change (the timers outlive the panel).
  React.useEffect(function () { aiQueueStore.save(base, aiQueueWire(queue)); }, [queue]);
  React.useEffect(function () { aiThreadStore.save(base, rounds); }, [rounds]);

  // Opened: on the first open this page, load the saved thread and queue
  // first. Then an entry not yet settled may no longer match the workspace,
  // and one still checking when the panel closed never got its answer.
  React.useEffect(function () {
    var alive = true;
    aiLoadKept(base).then(function () {
      if (!alive) return;
      nextId.current = Math.max(nextId.current, aiKept.nextId);
      setQueueAll(aiKept.queue);
      _rounds[1](aiKept.rounds);
      qRef.current.filter(unsettled).reduce(function (chain, e) {
        return chain.then(function () { return checkEntry(e.id); });
      }, Promise.resolve());
    });
    return function () { alive = false; };
  }, []);

  // Follow the conversation as it grows.
  React.useEffect(function () {
    var el = threadRef.current;
    if (el) el.scrollTop = el.scrollHeight;
  }, [rounds.length, queue.length, view]);

  // A reference added from the editor lands here; the next words go after it.
  React.useEffect(function () {
    if (draftRefs.length && composerRef.current) composerRef.current.focus();
  }, [draftRefs.length]);

  // Resolves true when the entry was applied. Closing is left to the caller.
  var applyEntry = function (id, skipConflicts) {
    var e = entryOf(id);
    var dirty = dirtyTouched(e);
    if (dirty.length) {
      setResult({ text: 'Save or close these files first, they have unsaved changes: ' + dirty.join(', '), error: true, busy: false });
      return Promise.resolve(false);
    }
    var text = PS.build(e.parsed, e.sel) || e.patch;
    var fileCount = e.sel.filter(function (s) { return s.some(Boolean); }).length;
    setResult({ text: 'Applying ' + e.name + '...', error: false, busy: true });
    return postPatch(text, { check: false, skip_conflicts: !!skipConflicts }).then(function () {
      upd(id, { status: 'applied', appliedAt: aiClock() });
      setResult({ text: 'Applied ' + e.name + ': ' + fileCount + ' file' + (fileCount === 1 ? '' : 's') + '.', error: false, busy: false });
      return recheckRest().then(function () { return true; });
    }, function (err) {
      setResult({ text: e.name + ': ' + errorMessage(err), error: true, busy: false });
      return false;
    });
  };
  var finishApply = function (applied) {
    if (applied && prefs.aiAutoCloseAfterApply === true) onClose();
  };

  // A review tab belongs to its queued patch: once that is applied, skipped or
  // removed the tab is stale, so it closes.
  React.useEffect(function () {
    EditorStore.getState().panes.forEach(function (p) {
      p.tabs.forEach(function (t) {
        if (!t.isPatchReview) return;
        var e = queue.filter(function (q) { return q.id === t.patchReviewId; })[0];
        if (!e || e.status === 'applied' || e.status === 'skipped') TabManager.closeTab(p.id, t.id);
      });
    });
  }, [queue]);

  var applyOne = function (id, skipConflicts) {
    applyEntry(id, skipConflicts).then(finishApply);
  };
  var applyRef = React.useRef(null);
  applyRef.current = applyOne;
  React.useEffect(function () {
    var follow = function () {
      if (qRef.current === aiKept.queue) return;
      qRef.current = aiKept.queue;
      setQueue(aiKept.queue);
    };
    aiListeners.push(follow);
    window.MbeditorAiReview.apply = function (id) { applyRef.current(id); };
    aiPublish();
    return function () {
      aiListeners = aiListeners.filter(function (f) { return f !== follow; });
      window.MbeditorAiReview.apply = null;
      aiPublish();
    };
  }, []);
  var applyAll = function () {
    var ids = qRef.current.filter(function (e) { return e.status === 'ready'; }).map(function (e) { return e.id; });
    var any = false;
    ids.reduce(function (chain, id) {
      return chain.then(function (go) {
        var e = entryOf(id);
        if (!go || !e || e.status !== 'ready') return go;
        return applyEntry(id).then(function (ok) { any = any || ok; return ok; });
      });
    }, Promise.resolve(true)).then(function () { finishApply(any); });
  };
  var removeEntry = function (id) {
    setQueueAll(qRef.current.filter(function (q) { return q.id !== id; }));
  };

  // ---- Thread ---------------------------------------------------------------

  var send = function () {
    var task = draft.trim();
    if (!task) return;
    var round = { id: 'r' + Date.now().toString(36), task: task, refs: draftRefs, createdAt: new Date().toISOString() };
    setRounds(aiKept.rounds.concat(round));
    setDraft('');
    setMention(null);
    EditorStore.setState({ aiDraftRefs: [] });
  };

  var copyMessage = function (round) {
    navigator.clipboard.writeText(aiMessage(round)).then(function () { setCopiedId(round.id); },
      function (err) { setResult({ text: 'Could not copy: ' + (err && err.message || 'clipboard unavailable'), error: true, busy: false }); });
  };

  var newThread = function () {
    axios.post(base + '/ai_threads', { rounds: rounds, queue: aiQueueWire(qRef.current) })["catch"](function () { /* the thread is cleared either way */ });
    setQueueAll([]);
    setRounds([]);
    setCopiedId(null);
    setResult({ text: '', error: false, busy: false });
  };

  var openHistory = function (e) {
    var el = e.currentTarget;
    if (historyPop) { setHistoryPop(null); return; }
    var r = el.getBoundingClientRect();
    setHistoryPop({ el: el, top: r.bottom + 4, right: window.innerWidth - r.right, threads: null });
    var show = function (threads) { setHistoryPop(function (p) { return p && Object.assign({}, p, { threads: threads }); }); };
    axios.get(base + '/ai_threads').then(function (resp) { show(resp.data.threads || []); }, function () { show([]); });
  };

  var restoreThread = function (id) {
    setHistoryPop(null);
    axios.post(base + '/ai_threads/' + id + '/restore', { rounds: rounds, queue: aiQueueWire(qRef.current) }).then(function (resp) {
      setRounds(resp.data.rounds || []);
      setQueueAll((resp.data.queue || []).map(aiRestoreEntry));
      qRef.current.filter(unsettled).reduce(function (chain, e) {
        return chain.then(function () { return checkEntry(e.id); });
      }, Promise.resolve());
      setCopiedId(null);
      setResult({ text: '', error: false, busy: false });
      setView('thread');
    }, function () {
      setResult({ text: 'Could not restore that thread.', error: true, busy: false });
    });
  };

  var removeDraftRef = function (ref) {
    EditorStore.setState({ aiDraftRefs: draftRefs.filter(function (r) { return aiRefText(r) !== aiRefText(ref); }) });
  };

  var mentionHits = !mention ? []
    : (mention.query
      ? SearchService.searchFiles(mention.query).filter(function (d) { return d.type === 'file'; })
      : openTabPaths.map(function (p) { return { path: p }; })).slice(0, 8);

  var updateMention = function (el) {
    var before = el.value.slice(0, el.selectionStart);
    var m = /(^|\s)@([^\s@]*)$/.exec(before);
    setMention(m ? { start: before.length - m[2].length - 1, query: m[2], active: 0 } : null);
  };
  var pickMention = function (hit) {
    var el = composerRef.current;
    var start = mention.start;
    var end = el ? el.selectionStart : draft.length;
    // The name stays in the sentence ("see order.rb"); the chip carries the path.
    var name = hit.path.split('/').pop() + ' ';
    setDraft(draft.slice(0, start) + name + draft.slice(end));
    setMention(null);
    window.MbeditorAiAddRef({ type: 'file', path: hit.path });
    var caret = start + name.length;
    if (el) setTimeout(function () { el.focus(); el.setSelectionRange(caret, caret); }, 0);
  };

  var onComposerKeyDown = function (e) {
    if (mention && mentionHits.length) {
      var n = mentionHits.length;
      if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
        e.preventDefault();
        setMention(Object.assign({}, mention, { active: (mention.active + (e.key === 'ArrowDown' ? 1 : n - 1)) % n }));
        return;
      }
      if (e.key === 'Enter' || e.key === 'Tab') {
        e.preventDefault();
        pickMention(mentionHits[mention.active]);
        return;
      }
    }
    if (mention && e.key === 'Escape') {
      e.preventDefault();
      setMention(null);
      return;
    }
    if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) {
      e.preventDefault();
      send();
    }
  };

  // Cmd+V of a patch anywhere in the panel (or with nothing focused) queues it. Other editable
  // fields (the prompt editor, Monaco) keep their own paste; the composer is the one that yields.
  var pasteRef = React.useRef(null);
  pasteRef.current = function (e) {
    var t = e.target;
    var inPanel = t && t.closest && t.closest('.ai-panel');
    var editable = t && t.closest && t.closest('input, textarea, [contenteditable="true"]');
    if (!(inPanel || t === document.body) || (editable && t !== composerRef.current)) return;
    var text = e.clipboardData && e.clipboardData.getData('text');
    if (!text || !aiLooksLikeDiff(text)) return;
    e.preventDefault();
    addReply(text);
  };
  React.useEffect(function () {
    var on = function (e) { pasteRef.current(e); };
    document.addEventListener('paste', on);
    return function () { document.removeEventListener('paste', on); };
  }, []);

  var hasFiles = function (dt) { return !!dt && Array.prototype.indexOf.call(dt.types || [], 'Files') !== -1; };
  var onPanelDragOver = function (e) {
    if (hasFiles(e.dataTransfer)) e.preventDefault();
  };
  var onPanelDrop = function (e) {
    if (!hasFiles(e.dataTransfer)) return;
    e.preventDefault();
    e.stopPropagation();
    addFiles(e.dataTransfer.files);
  };

  // ---- Files view -----------------------------------------------------------

  // Per path: how many files sit under it and how many of those the export takes.
  var treeInfo = React.useMemo(function () {
    var info = {};
    var skip = function (n) { return hidden.indexOf(n.path) !== -1 || n.name === '.git'; };
    var walk = function (node, covered) {
      var on = covered || !!selectedSet[node.path];
      if (node.type === 'file') {
        info[node.path] = { n: 1, k: on ? 1 : 0, checked: on, covered: covered };
        return info[node.path];
      }
      var total = { n: 0, k: 0 };
      (node.children || []).filter(function (c) { return !skip(c); }).forEach(function (c) {
        var r = walk(c, on);
        total.n += r.n;
        total.k += r.k;
      });
      info[node.path] = { n: total.n, k: total.k, checked: on, covered: covered };
      return total;
    };
    var all = { n: 0, k: 0 };
    treeData.filter(function (n) { return !skip(n); }).forEach(function (n) {
      var r = walk(n, false);
      all.n += r.n;
      all.k += r.k;
    });
    info.total = all;
    return info;
  }, [treeData, hidden, selectionKey]);

  var rowInfo = function (node) {
    var i = treeInfo[node.path] || { n: 0, k: 0, checked: false, covered: false };
    return Object.assign({}, i, { text: node.type === 'folder' && i.n ? (i.k === i.n ? 'all ' + i.n : i.k + ' of ' + i.n) : '' });
  };

  var needle = filter.trim().toLowerCase();
  var narrow = function (node) {
    if (!needle) return node;
    if (node.type === 'file') return node.path.toLowerCase().indexOf(needle) !== -1 ? node : null;
    if (node.name.toLowerCase().indexOf(needle) !== -1) return node;
    var kids = (node.children || []).map(narrow).filter(Boolean);
    return kids.length ? Object.assign({}, node, { children: kids }) : null;
  };

  var renderNode = function (node) {
    var kids = (node.children || []).filter(function (c) { return hidden.indexOf(c.path) === -1 && c.name !== '.git'; });
    var isFolder = node.type === 'folder';
    var isOpen = !!needle || open[node.path];
    var r = rowInfo(node);
    var partial = isFolder && !r.checked && r.k > 0;
    return h('li', { key: node.path },
      h('div', { className: 'ai-dir-row' },
        h('button', {
          type: 'button', className: 'ai-dir-toggle', disabled: !isFolder || kids.length === 0,
          'aria-label': (isOpen ? 'Collapse ' : 'Expand ') + node.name,
          onClick: function () { var o = Object.assign({}, open); o[node.path] = !open[node.path]; setOpen(o); }
        }, h('i', { className: 'codicon codicon-chevron-' + (isOpen ? 'down' : 'right'), style: { opacity: isFolder && kids.length ? 1 : 0 } })),
        h('label', { className: 'ai-tree-label', title: node.path },
          h('input', {
            type: 'checkbox', checked: !!r.checked, disabled: r.covered,
            ref: function (el) { if (el) el.indeterminate = partial; },
            onChange: function () { if (r.checked) removePath(node.path); else addPicked(node.path); }
          }),
          ' ' + node.name),
        r.text && h('span', { className: 'ai-count' }, r.text)),
      isOpen && isFolder && kids.length > 0 && h('ul', { className: 'ai-dir-list' }, kids.map(renderNode)));
  };

  var treeRoots = treeData.filter(function (n) { return n.name !== '.git' && hidden.indexOf(n.path) === -1; }).map(narrow).filter(Boolean);
  var treeFolders = treeRoots.filter(function (n) { return n.type === 'folder'; });
  var treeFiles = treeRoots.filter(function (n) { return n.type === 'file'; });

  var splits = !!promptInfo && promptInfo.parts > 1;
  var fileCount = promptInfo && promptInfo.files ? promptInfo.files : treeInfo.total.k;
  var summary = !loaded ? 'Loading...'
    : selectedPaths.length === 0 ? 'Nothing selected'
    : !promptInfo ? 'Checking size...'
    : promptInfo.error ? promptInfo.error
    : fileCount + ' file' + (fileCount === 1 ? '' : 's') + ' · ' + aiHumanSize(promptInfo.bytes) + ' · ~' + Math.round(promptInfo.bytes / 4000) + 'k tokens' +
      (split && splits ? ' · splits into ' + promptInfo.parts + ' parts (.zip)' : '');

  var chipButton = function (id, label, onClick, disabled, extra) {
    var on = groups.some(function (g) { return g.id === id; });
    return h('button', Object.assign({
      type: 'button', className: 'ai-chip' + (on ? ' ai-chip-on' : ''), disabled: !loaded || chip.busy || !!disabled, onClick: onClick
    }, extra), label);
  };

  var exportDisabled = exp.busy || selectedPaths.length === 0;

  var filesView = h('div', { className: 'ai-pane ai-export' },
    h('div', { className: 'ai-chips-head' },
      h('span', { className: 'ai-group-title' }, 'Add files'),
      h('button', { type: 'button', className: 'ai-link', disabled: !loaded || groups.length === 0, onClick: function () { commit([]); setChip({ busy: false, note: null }); } }, 'Clear all')),
    h('div', { className: 'ai-chips' },
      chipButton('tabs', 'Open tabs (' + openTabPaths.length + ')', function () { chipAdd('tabs', 'Open tabs', openTabPaths); }, openTabPaths.length === 0),
      chipButton('rel-tabs', '+ related to open tabs', addRelatedToTabs, openTabPaths.length === 0),
      chipButton('model', 'Related to model…', function (e) {
        var el = e.currentTarget;
        if (modelPop) { setModelPop(null); return; }
        var r = el.getBoundingClientRect();
        setModelPop({ el: el, top: r.bottom + 4, left: r.left });
      }, false, { className: 'ai-chip' + (groups.some(function (g) { return g.id.indexOf('model:') === 0; }) ? ' ai-chip-on' : '') }),
      branchPaths.length > 0 && chipButton('branch', 'Changed on branch (' + branchPaths.length + ')', function () { chipAdd('branch', 'Changed on branch', branchPaths); }),
      chipButton('rails', 'Rails defaults', function () { chipAdd('rails', 'Rails defaults', aiRailsDefaults(treeData, hidden)); },
        false, { title: 'app, config, db, docs, lib, test, spec and the root Gemfile, Rakefile, README and similar files' })),
    (chip.busy || chip.note) && h('div', { className: 'ai-hint ai-chip-note', role: 'status' }, chip.busy ? 'Finding related files...' : chip.note),
    modelPop && h(window.Popover, {
      className: 'ai-model-pop', source: modelPop.el, style: { top: modelPop.top, left: modelPop.left }, onDismiss: function () { setModelPop(null); }
    }, h(AiRelatedPicker, {
      treeData: treeData,
      onAdd: function (paths, model, notes) { return addGroup('model:' + model, 'Related to ' + model, paths, notes); }
    })),
    h('div', { className: 'ai-columns' },
      h('div', { className: 'ai-col ai-tree-col' },
        h('label', { className: 'ai-field' }, 'Filter tree',
          h('input', { type: 'text', value: filter, onChange: function (e) { setFilter(e.target.value); } })),
        h('ul', { className: 'ai-dir-list ai-tree' }, treeFolders.map(renderNode), treeFiles.map(renderNode)),
        h('div', { className: 'ai-hint ai-tree-foot' }, 'Ticking a folder adds the folder. Ticking a file adds just that file.')),
      h('div', { className: 'ai-col' },
        h('div', { className: 'ai-in-head' },
          h('span', { className: 'ai-in-title' }, 'Bundle'),
          h('span', { className: 'ai-hint' }, summary)),
        h('div', { className: 'ai-hint' }, 'Always included: root .md files and docs/'),
        h('div', { className: 'ai-name' },
          h('label', { className: 'ai-field' }, 'File name',
            h('input', {
              type: 'text', value: template, spellCheck: false,
              onChange: function (e) { var v = e.target.value; setPrefs(function (p) { return Object.assign({}, p, { aiBundleName: v }); }); }
            })),
          h('div', { className: 'ai-hint' },
            promptInfo && promptInfo.filename ? ['→ ', h('code', { key: 'n' }, promptInfo.filename), ' · '] : null,
            'placeholders ', h('code', null, '{project} {branch} {date} {time} {timestamp}'))))),
    showPrompt && h('textarea', {
      className: 'ai-prompt-text', rows: 6, spellCheck: false, disabled: promptText === null, 'aria-label': 'Prompt in the bundle',
      value: promptText === null ? '' : promptText, onChange: function (e) { editPrompt(e.target.value); }
    }),
    exp.error && h('div', { className: 'ai-error' }, exp.error),
    exp.pendingCopy && h('div', { className: 'ai-error' },
      'About ' + Math.round(exp.pendingCopy.stats.bytes / 4).toLocaleString() + ' tokens. Pasted text goes entirely into the chat context and no sandbox sees it. Prefer Download .md. ',
      h('button', {
        type: 'button', className: 'import-conflict-btn',
        onClick: function () { writeClipboard(exp.pendingCopy.text, exp.pendingCopy.stats); }
      }, 'Copy anyway')),
    exp.stats && h('div', { className: 'ai-result' },
      exp.stats.filename + ': ' + exp.stats.files + ' files, ' + aiHumanSize(exp.stats.bytes) +
      ', about ' + Math.round(exp.stats.bytes / 4).toLocaleString() + ' tokens'),
    exp.notice && h('div', { className: 'ai-result' }, exp.notice),
    h('div', { className: 'ai-files-actions' },
      h('button', { type: 'button', className: 'import-conflict-btn', 'aria-expanded': showPrompt, onClick: function () { setShowPrompt(!showPrompt); } }, 'Edit prompt'),
      h('label', { className: 'ai-wrap-toggle' },
        h('input', { type: 'checkbox', checked: split, onChange: function () { setSplit(!split); } }),
        'Split into up to 3 files (.zip)'),
      h('span', { className: 'ai-spacer' }),
      h('button', {
        type: 'button', className: 'import-conflict-btn', disabled: exportDisabled || splits,
        title: splits ? 'Split bundles download as a zip' : undefined, onClick: copyBundle
      }, 'Copy to clipboard'),
      h('button', {
        type: 'button', className: 'import-conflict-btn import-conflict-btn-primary', disabled: exportDisabled, onClick: download
      }, exp.busy ? 'Building...' : 'Download ' + (splits ? '.zip' : '.md'))));

  // ---- Thread view ----------------------------------------------------------

  var readyCount = queue.filter(function (e) { return e.status === 'ready'; }).length;

  var statusText = function (e) {
    return e.status === 'checking' ? 'checking...' : e.status === 'ready' ? 'applies cleanly' : e.status === 'applied' ? '✓ applied ' + e.appliedAt
      : e.status === 'skipped' ? 'skipped' : e.status === 'already' ? 'already applied'
      : e.status === 'conflict' ? '✕ ' + (e.conflicts || 1) + ' conflict' + (e.conflicts === 1 ? '' : 's') : '✕ error';
  };
  var sumLine = function (e) {
    if (!e.files) return '';
    var added = 0;
    var removed = 0;
    e.files.forEach(function (f) { added += f.added || 0; removed += f.removed || 0; });
    var bits = [(e.files.length === 1 ? '' : e.files.length + ' files · ') + '+' + added + ' −' + removed];
    if (e.already) bits.push(e.already + ' file' + (e.already === 1 ? '' : 's') + ' already applied, skipped');
    if (e.merged) bits.push(e.merged + ' merged');
    return bits.join(' · ');
  };
  var copyError = function (e) {
    var lines = (e.files || []).filter(function (f) { return f.outcome === 'conflict'; }).map(function (f) { return f.path + ': ' + (f.error || 'does not apply'); });
    var text = 'This diff does not apply cleanly:\n' + (lines.length ? lines.join('\n') : e.error) + '\nPlease send a corrected diff against the current files.';
    navigator.clipboard.writeText(text).then(function () { setResult({ text: 'Error copied for the chat.', error: false, busy: false }); },
      function (err) { setResult({ text: 'Could not copy: ' + (err && err.message || 'clipboard unavailable'), error: true, busy: false }); });
  };

  var curBranch = ((EditorStore.getState().gitInfo || {}).branch) || '';
  var renderPatch = function (e) {
    var counts = e.parsed ? PS.count(e.parsed, e.sel) : null;
    var btn = function (label, onClick, extra) {
      return h('button', Object.assign({ type: 'button', className: 'import-conflict-btn import-conflict-btn-ghost', onClick: onClick }, extra), label);
    };
    return h('div', { key: e.id, className: 'ai-patch ai-card-' + e.status },
      h('div', { className: 'ai-patch-head' },
        h('i', { className: 'ai-patch-icon ' + aiFileIcon(e.files && e.files.length === 1 ? e.files[0].path : e.name), 'aria-hidden': 'true' }),
        h('div', { className: 'ai-patch-info' },
          h('div', { className: 'ai-card-name', title: e.name }, e.name),
          h('div', { className: 'ai-card-status' }, [sumLine(e), statusText(e)].filter(Boolean).join(' · '))),
        e.parsed && btn('Diff', function () { TabManager.openPatchReviewTab(e.id, e.name); }),
        e.status === 'ready' && btn('Skip', function () { upd(e.id, { status: 'skipped' }); }),
        e.status === 'ready' && btn('Apply', function () { applyOne(e.id); }, {
          className: 'import-conflict-btn import-conflict-btn-primary', disabled: result.busy || !counts || counts.selected === 0
        }),
        e.status !== 'applied' && h('button', {
          type: 'button', className: 'ide-icon-btn', 'aria-label': 'Remove ' + e.name, title: 'Remove', onClick: function () { removeEntry(e.id); }
        }, h('i', { className: 'codicon codicon-close', 'aria-hidden': 'true' }))),
      e.error && h('div', { className: 'ai-card-sub ai-card-err' }, e.error),
      e.exportBranches && e.exportBranches.length > 0 && h('div', { className: 'ai-card-sub ai-card-err' },
        'Exported on ' + e.exportBranches.join(', ') + (curBranch ? ' — you\'re on ' + curBranch : '')),
      e.status === 'conflict' && h('div', { className: 'ai-card-links' },
        h('button', { type: 'button', className: 'ai-link', onClick: function () { copyError(e); } }, 'Copy error for the chat'),
        h('button', {
          type: 'button', className: 'ai-link', disabled: result.busy || !e.parsed || !e.parsed.length,
          onClick: function () { applyOne(e.id, true); }
        }, 'Apply the rest')));
  };

  var renderRefs = function (refs, onRemove) {
    return h('div', { className: 'ai-refs' }, refs.map(function (r) {
      return h('span', { key: aiRefText(r), className: 'ai-ref', title: aiRefText(r) },
        h('i', { className: 'ai-ref-icon ' + (r.type === 'element' ? 'codicon codicon-code' : aiFileIcon(r.path)), 'aria-hidden': 'true' }),
        h('span', { className: 'ai-ref-label' }, aiRefLabel(r)),
        onRemove && h('button', {
          type: 'button', className: 'ai-ref-x', 'aria-label': 'Remove ' + aiRefText(r), onClick: function () { onRemove(r); }
        }, h('i', { className: 'codicon codicon-close', 'aria-hidden': 'true' })));
    }));
  };

  var bundleLabel = splits ? '.ZIP' : '.MD';
  var renderRound = function (r, first) {
    var name = r.bundleName || (promptInfo && promptInfo.filename) || 'bundle';
    var copiedThis = copiedId === r.id;
    return h(React.Fragment, { key: r.id },
      h('div', { className: 'ai-turn-user' },
        r.refs.length > 0 && renderRefs(r.refs),
        h('div', { className: 'ai-bubble ai-bubble-user' },
          h('div', { className: 'ai-bubble-text' }, r.task))),
      h('div', { className: 'ai-bubble ai-bubble-reply' },
        h('p', { className: 'ai-reply-text' }, 'Ready for the chat. ',
          h('span', { className: 'ai-reply-note' }, first ? 'Upload the ' + bundleLabel.toLowerCase() + ', then paste the message.' : 'Paste the message into the same chat.')),
        first && h('div', { className: 'ai-bundle' },
          h('i', { className: 'ai-bundle-icon ' + (splits ? 'codicon codicon-file-zip' : 'codicon codicon-file-text'), 'aria-hidden': 'true' }),
          h('div', { className: 'ai-patch-info' },
            h('div', { className: 'ai-card-name', title: name }, name),
            h('div', { className: 'ai-card-status' }, summary)),
          h('button', {
            type: 'button', className: 'import-conflict-btn import-conflict-btn-ghost', disabled: exportDisabled, onClick: function () { download(r.id); }
          }, h('i', { className: 'codicon codicon-cloud-download', 'aria-hidden': 'true' }), exp.busy ? 'Building...' : 'Download')),
        h('div', { className: 'ai-message-wrap' },
          h('pre', { className: 'ai-message' }, aiMessage(r)),
          h('button', {
            type: 'button', className: 'ide-icon-btn ai-copy-btn', 'aria-label': copiedThis ? 'Copied' : 'Copy message', title: copiedThis ? 'Copied' : 'Copy message',
            onClick: function () { copyMessage(r); }
          }, h('i', { className: copiedThis ? 'codicon codicon-check' : 'codicon codicon-copy', 'aria-hidden': 'true' }))),
        !first && h('div', { className: 'ai-reply-actions' },
          h('button', {
            type: 'button', className: 'import-conflict-btn import-conflict-btn-ghost', disabled: exportDisabled, title: 'The bundle again, for a new chat', onClick: function () { download(r.id); }
          }, h('i', { className: 'codicon codicon-cloud-download', 'aria-hidden': 'true' }), 'Download again'))),
      queue.filter(function (e) { return e.round === r.id; }).map(renderPatch));
  };

  var roundIds = {};
  rounds.forEach(function (r) { roundIds[r.id] = true; });
  var loose = queue.filter(function (e) { return !e.round || !roundIds[e.round]; });
  var statusLine = result.text || exp.error;

  var composerRect = mention && mentionHits.length && composerRef.current ? composerRef.current.getBoundingClientRect() : null;

  var threadView = h(React.Fragment, null,
    h('div', { className: 'ai-thread', ref: threadRef },
      rounds.length === 0 && loose.length === 0 && h('div', { className: 'ai-hint ai-thread-empty' },
        'Describe a change below. mbeditor answers with the bundle to upload and a message to paste into your AI chat. ' +
        'Drop or paste the patch it sends back here to check and apply it. Cmd/Ctrl+L in the editor adds the selected lines.'),
      loose.map(renderPatch),
      rounds.map(function (r, i) { return renderRound(r, i === 0); })),
    statusLine && h('div', { className: 'ai-status-line' },
      h('span', { className: (result.text ? result.error : !!exp.error) ? 'ai-error ai-footer-msg' : 'ai-result ai-footer-msg', role: 'status' }, statusLine)),
    h('div', { className: 'ai-composer' },
      readyCount > 1 && h('div', { className: 'ai-composer-summary' },
        h('span', null, readyCount + ' patches ready'),
        h('span', { className: 'ai-spacer' }),
        h('button', {
          type: 'button', className: 'import-conflict-btn import-conflict-btn-ghost', disabled: result.busy, onClick: applyAll
        }, 'Apply all')),
      draftRefs.length > 0 && renderRefs(draftRefs, removeDraftRef),
      h('textarea', {
        ref: composerRef, value: draft, rows: 2, spellCheck: true, 'aria-label': 'Message to mbeditor',
        placeholder: rounds.length ? 'Next change… type @ for files' : 'Describe the change… type @ for files',
        'aria-expanded': !!composerRect, 'aria-controls': composerRect ? 'ai-mention-list' : undefined,
        'aria-activedescendant': composerRect ? 'ai-mention-' + mention.active : undefined,
        onChange: function (e) { setDraft(e.target.value); updateMention(e.target); },
        onClick: function (e) { updateMention(e.target); },
        onKeyDown: onComposerKeyDown
      }),
      h('div', { className: 'ai-composer-actions' },
        h('label', { className: 'import-conflict-btn import-conflict-btn-ghost ai-file-btn', title: 'Add a .patch file' },
          h('i', { className: 'codicon codicon-attach', 'aria-hidden': 'true' }), 'Patch',
          h('input', {
            type: 'file', multiple: true, accept: '.patch,.diff,.txt',
            onChange: function (e) { addFiles(e.target.files); e.target.value = ''; }
          })),
        h('span', { className: 'ai-hint ai-composer-hint' }, 'or drop / paste one'),
        h('button', {
          type: 'button', className: 'ide-icon-btn ai-send', disabled: !draft.trim(), onClick: send, 'aria-label': 'Send', title: 'Send (Enter)'
        }, h('i', { className: 'codicon codicon-send', 'aria-hidden': 'true' })))),
    composerRect && h(window.Popover, {
      className: 'ai-mention-pop', id: 'ai-mention-list', role: 'listbox', source: composerRef.current,
      style: { left: composerRect.left, bottom: window.innerHeight - composerRect.top + 4, width: composerRect.width },
      onDismiss: function () { setMention(null); }
    }, mentionHits.map(function (hit, i) {
      var dir = hit.path.split('/').slice(0, -1).join('/');
      return h('button', {
        key: hit.path, id: 'ai-mention-' + i, type: 'button', role: 'option', tabIndex: -1, 'aria-selected': i === mention.active,
        className: 'ai-mention-item' + (i === mention.active ? ' active' : ''),
        onMouseDown: function (e) { e.preventDefault(); },
        onClick: function () { pickMention(hit); }
      }, h('i', { className: 'ai-ref-icon ' + aiFileIcon(hit.path), 'aria-hidden': 'true' }),
        h('span', { className: 'ai-mention-name' }, hit.path.split('/').pop()), dir && h('span', { className: 'ai-note' }, dir));
    })));

  return h('div', { className: 'ai-panel', onDragOver: onPanelDragOver, onDrop: onPanelDrop },
    h('div', { className: 'ai-panel-header' },
      h('span', { className: 'ide-git-panel-title' }, 'AI'),
      h('span', { className: 'ai-hint ai-panel-sub' }, view === 'files' ? 'Files in the bundle'
        : 'Thread' + (promptInfo && promptInfo.files ? ' · bundle of ' + promptInfo.files + ' files' : '')),
      h('span', { className: 'ai-spacer' }),
      h('button', {
        type: 'button', className: 'ide-icon-btn', 'aria-pressed': view === 'files', 'aria-label': 'Files in the bundle', title: 'Files in the bundle',
        onClick: function () { setView(view === 'files' ? 'thread' : 'files'); }
      }, h('i', { className: 'codicon codicon-list-tree', 'aria-hidden': 'true' })),
      h('button', {
        type: 'button', className: 'ide-icon-btn', 'aria-label': 'Thread history', title: 'Thread history', onClick: openHistory
      }, h('i', { className: 'codicon codicon-history', 'aria-hidden': 'true' })),
      historyPop && h(window.Popover, {
        className: 'ai-model-pop ai-history-pop', source: historyPop.el, style: { top: historyPop.top, right: historyPop.right }, onDismiss: function () { setHistoryPop(null); }
      }, historyPop.threads === null ? h('div', { className: 'ai-hint' }, 'Loading...')
        : historyPop.threads.length === 0 ? h('div', { className: 'ai-hint' }, 'No earlier threads on this branch.')
        : historyPop.threads.map(function (t) {
          return h('button', { key: t.id, type: 'button', className: 'ai-history-row', onClick: function () { restoreThread(t.id); } },
            h('span', { className: 'ai-history-title' }, t.title),
            h('span', { className: 'ai-hint' }, new Date(t.savedAt).toLocaleString() + ' · ' + t.rounds + (t.rounds === 1 ? ' message' : ' messages')));
        })),
      h('button', {
        type: 'button', className: 'ide-icon-btn', disabled: !rounds.length && !queue.length, 'aria-label': 'New thread', title: 'New thread', onClick: newThread
      }, h('i', { className: 'codicon codicon-add', 'aria-hidden': 'true' })),
      h('button', {
        type: 'button', className: 'ide-icon-btn', 'aria-label': 'Close AI panel', title: 'Close', onClick: onClose
      }, h('i', { className: 'codicon codicon-close', 'aria-hidden': 'true' }))),
    view === 'files' ? filesView : threadView);
};

window.AiPanel = AiPanel;
