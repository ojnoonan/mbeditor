var TabManager = (function () {
  var MAX_MODELS = 25;
  var RECENT_FILES_KEY = 'mbeditor_recent_files';
  var MAX_RECENT_FILES = 12;

  function _loadRecentFiles() {
    try { return JSON.parse(localStorage.getItem(RECENT_FILES_KEY)) || []; }
    catch (e) { return []; }
  }

  function _recordRecentFile(path, name) {
    if (!path) return;
    // Skip virtual/special tabs — only real files belong in recents.
    if (path.indexOf('diff://') === 0 || path.indexOf('combined-diff://') === 0 ||
        path.indexOf('mbeditor://') === 0 || path === '__settings__') return;
    var list = _loadRecentFiles().filter(function (e) { return e.path !== path; });
    list.unshift({ path: path, name: name || path.split('/').pop() });
    list = list.slice(0, MAX_RECENT_FILES);
    try { localStorage.setItem(RECENT_FILES_KEY, JSON.stringify(list)); } catch (e) {}
  }

  function getRecentFiles() {
    // Return a defensive copy.
    return _loadRecentFiles().slice();
  }

  // Evict the least-recently-used Monaco model that is not currently open in
  // any pane. Call this before creating a new model entry.
  function _evictLruModel() {
    if (!window.__mbeditorModels) return;
    var keys = Object.keys(window.__mbeditorModels);
    if (keys.length < MAX_MODELS) return; // room available — evict one to make room for one new entry

    // Collect the set of paths currently open in any pane.
    var state = EditorStore.getState();
    var openPaths = {};
    state.panes.forEach(function(pane) {
      pane.tabs.forEach(function(tab) {
        openPaths[tab.path] = true;
      });
    });

    // Find the eviction candidate: oldest lastAccessed that is not open.
    var candidate = null;
    var candidateTime = Infinity;
    keys.forEach(function(path) {
      if (openPaths[path]) return; // skip currently-open files
      var entry = window.__mbeditorModels[path];
      var t = entry.lastAccessed || 0; // || 0 treats pre-existing entries (no lastAccessed) as oldest, so they evict first
      if (t < candidateTime) {
        candidateTime = t;
        candidate = path;
      }
    });

    // If every cached model is currently open in a pane, skip eviction — never evict an active file.
    // The cache may temporarily exceed MAX_MODELS; this is acceptable.
    if (candidate) {
      var entry = window.__mbeditorModels[candidate];
      if (entry.model && !entry.model.isDisposed()) {
        entry.model.dispose();
      }
      delete window.__mbeditorModels[candidate];
      // The evicted file is not open in any pane — tear down its collaboration room.
      if (typeof CollaborationService !== 'undefined') {
        CollaborationService.leaveRoom(candidate);
      }
    }
  }

  function _isImagePath(path) {
    return /\.(png|jpe?g|gif|svg|ico|webp|bmp|avif)$/i.test(path || "");
  }

  function _isMarkdownPath(path) {
    return /\.(md|markdown)$/i.test(path || "");
  }

  function _previewPath(path) {
    return path + "::preview";
  }

  function _previewName(name) {
    return (name || "preview") + "-preview";
  }

  function _ensureMarkdownPreview(sourcePaneId, sourcePath, sourceName, sourceContent) {
    var state = EditorStore.getState();
    var targetPaneId = sourcePaneId === 1 ? 2 : 1;
    var previewPath = _previewPath(sourcePath);
    var targetPane = state.panes.find(function(p) { return p.id === targetPaneId; });
    if (!targetPane) return;

    var existing = targetPane.tabs.find(function(t) { return t.path === previewPath; });
    if (existing) {
      _updateTab(targetPaneId, previewPath, {
        name: _previewName(sourceName),
        isPreview: true,
        previewFor: sourcePath,
        content: typeof sourceContent === 'string' ? sourceContent : existing.content
      });
      return;
    }

    var previewTab = {
      id: previewPath,
      path: previewPath,
      name: _previewName(sourceName),
      dirty: false,
      content: typeof sourceContent === 'string' ? sourceContent : "",
      viewState: null,
      isPreview: true,
      previewFor: sourcePath
    };

    var newPanes = state.panes.map(function(p) {
      if (p.id === targetPaneId) {
        return Object.assign({}, p, {
          tabs: p.tabs.concat(previewTab),
          activeTabId: previewPath
        });
      }
      return p;
    });

    EditorStore.setState({ panes: newPanes, focusedPaneId: sourcePaneId, activeTabId: sourcePath });
  }

  function _syncMarkdownPreviewContent(sourcePath, sourceContent) {
    var state = EditorStore.getState();
    var previewPath = _previewPath(sourcePath);

    state.panes.forEach(function(pane) {
      var previewTab = pane.tabs.find(function(tab) {
        return tab.path === previewPath || (tab.isPreview && tab.previewFor === sourcePath);
      });

      if (previewTab) {
        _updateTab(pane.id, previewTab.path, {
          content: sourceContent,
          previewFor: sourcePath,
          isPreview: true
        });
      }
    });
  }

  // Back/forward navigation history: every real jump or file change pushes
  // an entry; PageUp/PageDown walk it like browser back/forward.
  var _navStack = [];
  var _navIndex = -1;
  var _navigating = false;
  var NAV_STACK_MAX = 50;

  function _snapshotPosition() {
    var editor = window.__mbeditorActiveEditor;
    var pos = editor && editor.getPosition ? editor.getPosition() : null;
    if (!pos) return null;
    var state = EditorStore.getState();
    var pane = state.panes.find(function(p) { return p.id === state.focusedPaneId; });
    var tab = pane && pane.tabs.find(function(t) { return t.id === pane.activeTabId; });
    if (!tab || !tab.path) return null;
    return { path: tab.path, name: tab.name, line: pos.lineNumber, col: pos.column };
  }

  // Truncates any forward entries, then pushes. Skips a push that would
  // duplicate the current top entry's path+line, and is a no-op entirely
  // while a navigateBack/navigateForward-driven openTab is replaying.
  function _pushNavEntry(entry) {
    if (_navigating || !entry || !entry.path) return;
    if (_navIndex > -1) _navStack = _navStack.slice(0, _navIndex + 1);
    var top = _navStack[_navStack.length - 1];
    if (top && top.path === entry.path && top.line === entry.line) return;
    _navStack.push(entry);
    if (_navStack.length > NAV_STACK_MAX) _navStack.shift();
    _navIndex = _navStack.length - 1;
  }

  // Refreshing the entry we are leaving from the live cursor is what makes
  // going back land where you actually were, not where the entry was created.
  function _navigate(step) {
    var next = _navIndex + step;
    if (_navIndex < 0 || next < 0 || next >= _navStack.length) return;
    var live = _snapshotPosition();
    if (live) _navStack[_navIndex] = live;
    _navIndex = next;
    var target = _navStack[next];
    _navigating = true;
    try { openTab(target.path, target.name, target.line, null, false, target.col); }
    finally { _navigating = false; }
  }

  function navigateBack() { _navigate(-1); }
  function navigateForward() { _navigate(1); }

  // col/endCol are the 1-based bounds of the thing being jumped to. Pass both
  // and the editor selects it, leaving the cursor at its end; pass col alone
  // and it just parks the cursor there.
  function openTab(path, name, line, forcePaneId, isSoftOpen, col, endCol) {
    var state = EditorStore.getState();
    var paneId = forcePaneId || state.focusedPaneId;
    var pane = state.panes.find(function(p) { return p.id === paneId; });

    // If pane 2 is currently empty/hidden, prefer opening new tabs in pane 1.
    if (!forcePaneId && paneId === 2 && (!pane || pane.tabs.length === 0)) {
      var primaryPane = state.panes.find(function(p) { return p.id === 1; });
      if (primaryPane && primaryPane.tabs.length > 0) {
        paneId = 1;
        pane = primaryPane;
      }
    }

    if (!pane) return;

    _pushNavEntry({ path: path, name: name, line: line || null, col: col || null });
    _recordRecentFile(path, name);

    var existing = pane.tabs.find(function(t) { return t.path === path; });

    if (existing) {
      if (line) _updateTab(paneId, path, { gotoLine: line, gotoCol: col || null, gotoEndCol: endCol || null });
      _switchTab(paneId, path);
      if (_isMarkdownPath(path)) {
        _ensureMarkdownPreview(paneId, path, existing.name || name, existing.content || "");
      }
      return;
    }

    // For soft-opens, discard any existing non-dirty soft tab so this one replaces it.
    var tabsList = pane.tabs;
    if (isSoftOpen) {
      tabsList = pane.tabs.filter(function(t) { return !t.isSoftOpen || t.dirty; });
    }

    // Create placeholder then load
    var newTab = {
      id: path,
      path: path,
      name: name,
      dirty: false,
      content: "",
      viewState: null,
      isImage: _isImagePath(path),
      isSoftOpen: isSoftOpen ? true : false,
      loading: true
    };
    if (line) { newTab.gotoLine = line; newTab.gotoCol = col || null; newTab.gotoEndCol = endCol || null; }

    var newPanes = state.panes.map(function(p) {
      if (p.id === paneId) {
        return Object.assign({}, p, { tabs: tabsList.concat(newTab), activeTabId: path });
      }
      return p;
    });

    EditorStore.setState({ panes: newPanes, focusedPaneId: paneId, activeTabId: path });
    _promoteMru(paneId, path);

    // Virtual paths (diff://, combined-diff://) should never hit the file endpoint
    if (path.indexOf('diff://') === 0 || path.indexOf('combined-diff://') === 0) {
      return;
    }

    // Use a prefetched result if available (hover-prefetch hit), otherwise fetch normally.
    var startedAt = Date.now();
    var prefetchPromise = FileService.getPrefetched(path);
    var filePromise = prefetchPromise || FileService.getFile(path, { allowMissing: true });

    filePromise.then(function(data) {
      // getPrefetched can resolve to null if the in-flight request failed/was aborted.
      // In that case fall back to a fresh fetch.
      if (!data) return FileService.getFile(path, { allowMissing: true });
      return data;
    }).then(function(data) {
      if (!data) { closeTab(paneId, path); return; }
      var loadedContent = typeof data.content === 'string' ? data.content : "";
      var fileNotFound = data && data.missing === true;
      var audit = window.MbeditorAudit;
      if (audit) {
        audit.rec(audit.EV.OPEN, audit.code('ext', String(path).split('.').pop().toLowerCase()),
                  loadedContent.length, Date.now() - startedAt);
      }
      _updateTab(paneId, path, {
        content: loadedContent,
        cleanContent: loadedContent,
        externalContentVersion: 1,
        isImage: data.image === true ? true : _isImagePath(path),
        fileNotFound: fileNotFound,
        dirty: false,
        loading: false
      });
      if (!fileNotFound && _isMarkdownPath(path)) {
        _ensureMarkdownPreview(paneId, path, name, loadedContent);
        _syncMarkdownPreviewContent(path, typeof data.content === 'string' ? data.content : "");
      }
    }).catch(function(err) {
      var audit = window.MbeditorAudit;
      if (audit) audit.rec(audit.EV.ERR, audit.EV.OPEN);
      if (path.startsWith('diff://')) return; // diff tabs handle their own loading
      if (err.response && err.response.status === 413) {
        FileService.getFileChunk(path, 0, 500).then(function(data) {
          var loadedContent = typeof data.content === 'string' ? data.content : "";
          _updateTab(paneId, path, {
            content: loadedContent,
            cleanContent: loadedContent,
            externalContentVersion: 1,
            isImage: false,
            fileNotFound: false,
            dirty: false,
            loading: false,
            truncated: true,
            startLine: data.start_line || 0,
            lineCount: data.line_count || 0,
            totalLines: data.total_lines || 0,
            totalBytes: data.total_bytes || 0
          });
        }).catch(function(chunkErr) {
          EditorStore.setStatus("Failed to load large file: " + ((chunkErr.response && chunkErr.response.data && chunkErr.response.data.error) || chunkErr.message), "error");
          closeTab(paneId, path);
        });
        return;
      }
      EditorStore.setStatus("Failed to load file: " + ((err.response && err.response.data && err.response.data.error) || err.message), "error");
      closeTab(paneId, path);
    });
  }

  function openDiffTab(repoPath, name, baseSha, headSha, paneIdOverride) {
    var state = EditorStore.getState();
    var paneId = paneIdOverride || state.focusedPaneId;
    var pane = state.panes.find(function(p) { return p.id === paneId; });
    if (!pane) return;

    // diff://[base]..[head]/path
    var baseStr = baseSha || 'HEAD';
    var headStr = headSha || 'WORKING';
    var diffId = 'diff://' + baseStr + '..' + headStr + '/' + repoPath;

    var existing = pane.tabs.find(function(t) { return t.id === diffId; });
    if (existing) {
      switchTab(paneId, diffId);
      return;
    }

    var newTab = {
      id: diffId,
      path: diffId,        // use diffId as path so markdown-preview logic never fires
      repoPath: repoPath,  // original file path kept for reference
      name: name + ' \u2195 Diff',
      dirty: false,
      content: "Loading diff...",
      viewState: null,
      isImage: false,
      isSoftOpen: false,
      isDiff: true,
      diffOriginal: "",
      diffModified: "",
      diffBaseSha: baseSha,
      diffHeadSha: headSha
    };

    var newPanes = state.panes.map(function(p) {
      if (p.id === paneId) {
        return Object.assign({}, p, { tabs: p.tabs.concat(newTab), activeTabId: diffId });
      }
      return p;
    });

    EditorStore.setState({ panes: newPanes, focusedPaneId: paneId, activeTabId: diffId });

    GitService.fetchDiff(repoPath, baseSha, headSha).then(function(data) {
      _updateTab(paneId, diffId, {
        content: "Diff loaded",
        diffOriginal: data.original || "",
        diffModified: data.modified || ""
      });
    }).catch(function(err) {
      var msg = err.response && err.response.data && err.response.data.error || err.message;
      EditorStore.setStatus("Failed to load diff: " + msg, "error");
      _updateTab(paneId, diffId, {
        content: "Error: " + msg,
        diffOriginal: "Error loading diff",
        diffModified: "Error loading diff"
      });
    });
  }

  // Review view of a queued AI patch (PatchReviewView). It reads the patch
  // and its ticks from the AI panel's queue, so the tab holds only the id.
  // Not persisted (isPatchReview): a reopened page has no queue entry to show.
  // isDiff keeps the git-diff guards elsewhere (no file fetch, no blame).
  function openPatchReviewTab(entryId, name) {
    var state = EditorStore.getState();
    var tabId = 'patch-review://' + entryId;
    var held = state.panes.find(function (p) { return p.tabs.some(function (t) { return t.id === tabId; }); });
    if (held) { switchTab(held.id, tabId); return; }
    var paneId = state.focusedPaneId;
    var newTab = {
      id: tabId, path: tabId, name: name, dirty: false,
      content: '', viewState: null, isImage: false, isSoftOpen: false,
      isDiff: true, isPatchReview: true, patchReviewId: entryId
    };
    EditorStore.setState({
      panes: state.panes.map(function (p) {
        return p.id === paneId ? Object.assign({}, p, { tabs: p.tabs.concat(newTab), activeTabId: tabId }) : p;
      }),
      focusedPaneId: paneId, activeTabId: tabId
    });
  }

  function openCombinedDiffTab(scope, label) {
    var tabId = 'combined-diff://' + (scope || 'local');
    var state = EditorStore.getState();
    var paneId = state.focusedPaneId;
    var pane = state.panes.find(function(p) { return p.id === paneId; });
    if (!pane) return;

    // Re-activate existing tab if present
    var existing = pane.tabs.find(function(t) { return t.id === tabId; });
    if (existing) {
      switchTab(paneId, tabId);
      return;
    }

    var newTab = {
      id: tabId,
      path: tabId,
      name: label || 'All Changes',
      dirty: false,
      content: '',
      viewState: null,
      isImage: false,
      isSoftOpen: false,
      isCombinedDiff: true,
      combinedDiffText: '',
      combinedDiffLabel: label || 'All Changes',
      combinedDiffLoaded: false
    };

    var newPanes = state.panes.map(function(p) {
      if (p.id === paneId) {
        return Object.assign({}, p, { tabs: p.tabs.concat(newTab), activeTabId: tabId });
      }
      return p;
    });
    EditorStore.setState({ panes: newPanes, focusedPaneId: paneId, activeTabId: tabId });

    axios.get(window.mbeditorBasePath() + '/git/combined_diff', { params: { scope: scope || 'local' } })
      .then(function(res) {
        var data = res.data;
        var text = typeof data === 'string' ? data : (data && data.diff) || '';
        // The server reports what it compared against, and says so when it
        // could not work out a base at all — otherwise an empty diff looks
        // identical to "no changes" and hides the real problem.
        var headers = res.headers || {};
        var baseRef = headers['x-mbeditor-diff-base'];
        var diffError = headers['x-mbeditor-diff-error'];

        if (diffError) {
          text = '# ' + diffError + '\n';
        } else if (baseRef && text.trim() === '') {
          text = '# No changes compared to ' + baseRef + '.\n';
        }

        _updateTab(paneId, tabId, {
          combinedDiffText: text,
          combinedDiffBase: baseRef || null,
          combinedDiffLoaded: true
        });
      })
      .catch(function(err) {
        _updateTab(paneId, tabId, {
          combinedDiffText: '# Error loading diff: ' + (err.message || 'unknown error'),
          combinedDiffLoaded: true
        });
      });
  }

  function closeTab(paneId, path) {
    // A throttled content write must not outlive the tab it belongs to.
    flushContent();
    if (typeof HistoryService !== 'undefined') {
      HistoryService.flushForPath(path);
    }
    _removeMru(paneId, path);
    var state = EditorStore.getState();
    // Closing a markdown source also closes its preview tab, wherever it lives.
    // Guard against recursion: a preview tab has no preview of its own.
    var closingPane = state.panes.find(function(p) { return p.id === paneId; });
    var closingTab = closingPane && closingPane.tabs.find(function(t) { return t.id === path; });
    var closePreviewsFor = (closingTab && !closingTab.isPreview) ? path : null;

    var newPanes = state.panes.map(function(pane) {
      // Match by t.id so diff tabs (id = 'diff://...') are closed correctly
      var newTabs = pane.tabs.filter(function(t) {
        if (pane.id === paneId && t.id === path) return false;
        if (closePreviewsFor && t.isPreview && t.previewFor === closePreviewsFor) return false;
        return true;
      });
      if (newTabs.length === pane.tabs.length) return pane;

      var newActive = pane.activeTabId;
      if (!newTabs.some(function(t) { return t.id === newActive; })) {
        // Reactivate the tab the user was actually last in, not just the rightmost one.
        var mruList = _mru[pane.id] || [];
        var mruPick = null;
        for (var i = 0; i < mruList.length; i++) {
          if (newTabs.some(function(t) { return t.id === mruList[i]; })) { mruPick = mruList[i]; break; }
        }
        newActive = mruPick || (newTabs.length > 0 ? newTabs[newTabs.length - 1].id : null);
      }
      return Object.assign({}, pane, { tabs: newTabs, activeTabId: newActive });
    });

    var nextFocusedPaneId = state.focusedPaneId;
    var focusedPane = newPanes.find(function(p) { return p.id === nextFocusedPaneId; });

    // If the currently focused pane became empty, move focus to a pane that still has tabs.
    if (!focusedPane || focusedPane.tabs.length === 0) {
      var paneWithTabs = newPanes.find(function(p) { return p.tabs.length > 0; });
      nextFocusedPaneId = paneWithTabs ? paneWithTabs.id : 1;
      focusedPane = newPanes.find(function(p) { return p.id === nextFocusedPaneId; });
    }

    // If pane 1 is now empty and pane 2 has tabs, migrate pane 2 tabs into pane 1.
    var pane1AfterClose = newPanes.find(function(p) { return p.id === 1; });
    var pane2AfterClose = newPanes.find(function(p) { return p.id === 2; });
    if (pane1AfterClose && pane1AfterClose.tabs.length === 0 && pane2AfterClose && pane2AfterClose.tabs.length > 0) {
      newPanes = newPanes.map(function(p) {
        if (p.id === 1) return Object.assign({}, p, { tabs: pane2AfterClose.tabs, activeTabId: pane2AfterClose.activeTabId });
        if (p.id === 2) return Object.assign({}, p, { tabs: [], activeTabId: null });
        return p;
      });
      nextFocusedPaneId = 1;
      focusedPane = newPanes.find(function(p) { return p.id === 1; });
    }

    var maybeNewGlobalActiveTab = focusedPane ? focusedPane.activeTabId : null;

    EditorStore.setState({
      panes: newPanes,
      focusedPaneId: nextFocusedPaneId,
      activeTabId: maybeNewGlobalActiveTab
    });

    // Dispose the cached Monaco model for this path if it is no longer open in
    // any pane. This keeps the model registry clean and frees memory.
    if (window.__mbeditorModels && window.__mbeditorModels[path]) {
      var _stillOpen = newPanes.some(function(p) {
        return p.tabs.some(function(t) { return t.path === path; });
      });
      if (!_stillOpen) {
        var _entry = window.__mbeditorModels[path];
        if (_entry.model && !_entry.model.isDisposed()) {
          _entry.model.dispose();
        }
        delete window.__mbeditorModels[path];
        // File is no longer open in any pane — tear down its collaboration room.
        if (typeof CollaborationService !== 'undefined') {
          CollaborationService.leaveRoom(path);
        }
      }
    }
  }

  function closeAllTabsInPane(paneId) {
    var state = EditorStore.getState();
    var pane = state.panes.find(function(p) { return p.id === paneId; });
    if (!pane || pane.tabs.length === 0) return;

    pane.tabs.slice().forEach(function(tab) {
      closeTab(paneId, tab.id);
    });
  }

  function closeOtherTabsInPane(paneId, keepId) {
    var state = EditorStore.getState();
    var pane = state.panes.find(function(p) { return p.id === paneId; });
    if (!pane) return;
    pane.tabs.slice().forEach(function(tab) {
      if (tab.id !== keepId) closeTab(paneId, tab.id);
    });
  }

  function closeSavedTabsInPane(paneId) {
    var state = EditorStore.getState();
    var pane = state.panes.find(function(p) { return p.id === paneId; });
    if (!pane) return;
    pane.tabs.slice().forEach(function(tab) {
      if (!tab.dirty) closeTab(paneId, tab.id);
    });
  }

  function closeAllTabs() {
    var state = EditorStore.getState();
    var paneIds = state.panes.map(function(p) { return p.id; }).sort(function(a, b) { return b - a; });

    paneIds.forEach(function(paneId) {
      closeAllTabsInPane(paneId);
    });
  }

  // Most-recently-used tab ids per pane, most-recent first. Lets closeTab
  // reactivate the tab the user was actually last in, not just the rightmost one.
  var _mru = {};
  var MRU_MAX = 20;

  function _promoteMru(paneId, tabId) {
    if (!tabId) return;
    var list = _mru[paneId] || (_mru[paneId] = []);
    var idx = list.indexOf(tabId);
    if (idx !== -1) list.splice(idx, 1);
    list.unshift(tabId);
    if (list.length > MRU_MAX) list.length = MRU_MAX;
  }

  function _removeMru(paneId, tabId) {
    var list = _mru[paneId];
    if (!list) return;
    var idx = list.indexOf(tabId);
    if (idx !== -1) list.splice(idx, 1);
  }

  function _switchTab(paneId, path) {
    var state = EditorStore.getState();
    var newPanes = state.panes.map(function(p) {
      if (p.id === paneId) return Object.assign({}, p, { activeTabId: path });
      return p;
    });
    EditorStore.setState({ panes: newPanes, focusedPaneId: paneId, activeTabId: path });
    _promoteMru(paneId, path);
  }

  function switchTab(paneId, path) {
    _switchTab(paneId, path);
    var state = EditorStore.getState();
    var pane = state.panes.find(function(p) { return p.id === paneId; });
    var tab = pane && pane.tabs.find(function(t) { return t.id === path; });
    _pushNavEntry({ path: path, name: tab ? tab.name : null, line: null, col: null });
  }

  function focusPane(paneId) {
    var state = EditorStore.getState();
    var pane = state.panes.find(function(p) { return p.id === paneId; });
    var newActive = pane ? pane.activeTabId : null;
    // Every click in a pane lands here; a no-op setState still re-renders the
    // app, which mid-click resets controlled inputs (checkboxes) to their old value.
    if (state.focusedPaneId === paneId && state.activeTabId === newActive) return;
    EditorStore.setState({ focusedPaneId: paneId, activeTabId: newActive });
  }

  // Typing calls markDirty/markClean per keystroke, and every store write
  // re-renders the whole app (MbeditorApp subscribes to the entire store). Two
  // rules keep that off the keystroke path:
  //
  //   * the dirty flag is only written on a clean<->dirty transition;
  //   * `content` is written on a 250 ms trailing edge, so the store sees at
  //     most four content updates a second.
  //
  // FLUSH CONTRACT: anything that reads `tab.content` immediately after an edit
  // — save, save-all, format, format-all — must call TabManager.flushContent()
  // first and then re-read the tab from the store, or it works on text up to
  // 250 ms old. Everything else (lint, EOL indicator, markdown preview, the
  // external-change poll) tolerates the lag by design.
  var CONTENT_WRITE_MS = 250;
  var _pendingContent = {};   // "<paneId> <tabId>" -> { paneId, path, content, markdown }
  var _contentTimer = null;

  function _queueContent(paneId, path, content, updates, markdown) {
    var key = paneId + ' ' + path;
    if (updates) {
      // A clean<->dirty transition must land now, but the full buffer is still
      // materialized only on the trailing edge below. Callers pass a provider
      // (a function) from the per-keystroke content listener so getValue() runs
      // once per flush instead of once per keypress; everything else passes the
      // string it already holds.
      _updateTab(paneId, path, updates);
    }
    _pendingContent[key] = { paneId: paneId, path: path, content: content, markdown: markdown };
    if (_contentTimer === null) {
      _contentTimer = setTimeout(flushContent, CONTENT_WRITE_MS);
    }
  }

  // A pending content slot holds either a string or a provider invoked at flush
  // time. A provider whose model has gone away returns nothing and is skipped.
  function _resolveContent(content) {
    if (typeof content !== 'function') return content;
    try { return content(); } catch (e) { return null; }
  }

  function flushContent() {
    if (_contentTimer !== null) {
      clearTimeout(_contentTimer);
      _contentTimer = null;
    }
    var pending = _pendingContent;
    _pendingContent = {};
    Object.keys(pending).forEach(function (k) {
      var p = pending[k];
      var content = _resolveContent(p.content);
      if (typeof content !== 'string') return;
      _updateTab(p.paneId, p.path, { content: content });
      if (p.markdown) _syncMarkdownPreviewContent(p.path, content);
    });
  }

  function markDirty(paneId, path, content) {
    // Auto-harden any soft-open tab on first edit.
    var st = EditorStore.getState();
    var paneForTab = st.panes.find(function(p) { return p.id === paneId; });
    var existingTab = paneForTab && paneForTab.tabs.find(function(t) { return t.path === path; });
    var updates = null;
    if (!existingTab || !existingTab.dirty) updates = { dirty: true };
    if (existingTab && existingTab.isSoftOpen) {
      updates = updates || {};
      updates.isSoftOpen = false;
    }
    _queueContent(paneId, path, content, updates, _isMarkdownPath(path));
  }

  function markClean(paneId, path, content) {
    var st = EditorStore.getState();
    var paneForTab = st.panes.find(function(p) { return p.id === paneId; });
    var existingTab = paneForTab && paneForTab.tabs.find(function(t) { return t.path === path; });
    var updates = (existingTab && !existingTab.dirty) ? null : { dirty: false };
    _queueContent(paneId, path, content, updates, _isMarkdownPath(path));
  }

  function hardenTab(paneId, path) {
    _updateTab(paneId, path, { isSoftOpen: false });
  }

  function saveTabViewState(path, viewState) {
    var state = EditorStore.getState();
    var containingPane = state.panes.find(function(p) {
      return p.tabs.some(function(t) { return t.path === path; });
    });
    if (!containingPane) return;
    _updateTab(containingPane.id, path, { viewState: viewState });
  }

  function reorderTabInPane(paneId, tabId, insertBeforeTabId) {
    var state = EditorStore.getState();
    var newPanes = state.panes.map(function(p) {
      if (p.id !== paneId) return p;
      var tab = p.tabs.find(function(t) { return t.id === tabId; });
      if (!tab) return p;
      var without = p.tabs.filter(function(t) { return t.id !== tabId; });
      var insertIdx = insertBeforeTabId
        ? without.findIndex(function(t) { return t.id === insertBeforeTabId; })
        : -1;
      var reordered;
      if (insertIdx === -1) {
        reordered = without.concat(tab);
      } else {
        reordered = without.slice(0, insertIdx).concat(tab).concat(without.slice(insertIdx));
      }
      return Object.assign({}, p, { tabs: reordered });
    });
    EditorStore.setState({ panes: newPanes });
  }

  function moveTabToPane(sourcePaneId, targetPaneId, path) {
    if (sourcePaneId === targetPaneId) return;

    var state = EditorStore.getState();
    var sourcePane = state.panes.find(function(p) { return p.id === sourcePaneId; });
    var targetPane = state.panes.find(function(p) { return p.id === targetPaneId; });
    if (!sourcePane || !targetPane) return;

    var tabToMove = sourcePane.tabs.find(function(t) { return t.path === path; });
    if (!tabToMove) return;

    var targetHasTab = targetPane.tabs.some(function(t) { return t.path === path; });

    var newPanes = state.panes.map(function(p) {
      if (p.id === sourcePaneId) {
        var newTabs = p.tabs.filter(function(t) { return t.path !== path; });
        var newActive = p.activeTabId === path ? (newTabs.length > 0 ? newTabs[newTabs.length - 1].id : null) : p.activeTabId;
        return Object.assign({}, p, { tabs: newTabs, activeTabId: newActive });
      }
      if (p.id === targetPaneId) {
        return Object.assign({}, p, { tabs: targetHasTab ? p.tabs : p.tabs.concat(tabToMove), activeTabId: path });
      }
      return p;
    });

    EditorStore.setState({ panes: newPanes, focusedPaneId: targetPaneId, activeTabId: path });
  }

  function _updateTab(paneId, path, updates) {
    var state = EditorStore.getState();
    var newPanes = state.panes.map(function(pane) {
      if (pane.id === paneId) {
        var newTabs = pane.tabs.map(function(t) {
          // Match by t.id so diff tabs (where id !== path) are found correctly
          return t.id === path ? Object.assign({}, t, updates) : t;
        });
        return Object.assign({}, pane, { tabs: newTabs });
      }
      return pane;
    });
    EditorStore.setState({ panes: newPanes });
  }

  // Ask the editor for `path` to take keyboard focus once it has loaded and
  // Monaco exists (EditorPanel's focusOnLoad effect does it and clears the
  // flag). For openers that have no line to jump to — a gotoLine already
  // focuses. Quick Open needs it: closing its dialog hands focus back to the
  // editor that was focused before, and switching tabs unmounts that editor
  // (EditorPanel is keyed by tab id), which left focus on <body>.
  function requestFocus(path) {
    var state = EditorStore.getState();
    var pane = state.panes.find(function(p) { return p.id === state.focusedPaneId && p.activeTabId === path; }) ||
               state.panes.find(function(p) { return p.activeTabId === path; });
    if (pane) _updateTab(pane.id, path, { focusOnLoad: true });
  }

  function clearFocusRequest(paneId, path) {
    _updateTab(paneId, path, { focusOnLoad: false });
  }

  function clearGotoLine(paneId, path) {
    _updateTab(paneId, path, { gotoLine: null, gotoCol: null, gotoEndCol: null });
  }

  // VS Code-style scratch buffer: a tab with no file behind it. Nothing is
  // written anywhere until the user saves, at which point the save flow asks
  // for a real path and converts the tab.
  function openUntitledTab(forcePaneId) {
    var state = EditorStore.getState();
    var paneId = forcePaneId || state.focusedPaneId;
    var pane = state.panes.find(function (p) { return p.id === paneId; });
    if (!pane) return;

    var used = {};
    state.panes.forEach(function (p) {
      p.tabs.forEach(function (t) { if (t.isUntitled) used[t.name] = true; });
    });
    var n = 1;
    while (used['Untitled-' + n]) n++;
    var name = 'Untitled-' + n;
    var path = 'untitled://' + name;

    var newTab = {
      id: path, path: path, name: name,
      dirty: false, content: '', cleanContent: '',
      viewState: null, isUntitled: true, loading: false,
      externalContentVersion: 1
    };
    var newPanes = state.panes.map(function (p) {
      if (p.id === paneId) {
        return Object.assign({}, p, { tabs: p.tabs.concat(newTab), activeTabId: path });
      }
      return p;
    });
    EditorStore.setState({ panes: newPanes, focusedPaneId: paneId, activeTabId: path });
  }

  return {
    openTab: openTab,
    openUntitledTab: openUntitledTab,
    getRecentFiles: getRecentFiles,
    openDiffTab: openDiffTab,
    openPatchReviewTab: openPatchReviewTab,
    openCombinedDiffTab: openCombinedDiffTab,
    closeTab: closeTab,
    switchTab: switchTab,
    focusPane: focusPane,
    markDirty: markDirty,
    markClean: markClean,
    flushContent: flushContent,
    hardenTab: hardenTab,
    saveTabViewState: saveTabViewState,
    reorderTabInPane: reorderTabInPane,
    moveTabToPane: moveTabToPane,
    clearGotoLine: clearGotoLine,
    requestFocus: requestFocus,
    clearFocusRequest: clearFocusRequest,
    navigateBack: navigateBack,
    navigateForward: navigateForward,
    closeAllTabsInPane: closeAllTabsInPane,
    closeOtherTabsInPane: closeOtherTabsInPane,
    closeSavedTabsInPane: closeSavedTabsInPane,
    closeAllTabs: closeAllTabs,
    syncMarkdownPreview: _syncMarkdownPreviewContent,
    evictLruModel: _evictLruModel
  };
})();
