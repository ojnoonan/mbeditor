'use strict';


var _React = React;
var useState = _React.useState;
var useEffect = _React.useEffect;
var useRef = _React.useRef;

var IMAGE_EXTENSIONS = ['png', 'jpg', 'jpeg', 'gif', 'svg', 'ico', 'webp', 'bmp', 'avif'];

var _hamlLangRegistered = false;
var _erbLangRegistered = false;
var _jsErbLangRegistered = false;

// Backend marker severity -> monaco.MarkerSeverity. Literals rather than a
// reference to window.monaco, which does not exist when this file is parsed.
var MARKER_SEVERITY = { hint: 1, info: 2, warning: 4, error: 8 };

var EditorPanel = function EditorPanel(_ref) {
  var tab = _ref.tab;
  var paneId = _ref.paneId;
  var onContentChange = _ref.onContentChange;
  var markers = _ref.markers;
  var gitAvailable = _ref.gitAvailable === true;
  var onFormat = _ref.onFormat;
  var onSave = _ref.onSave;
  var onRunTestAtCursor = _ref.onRunTestAtCursor;
  var onShowHistory = _ref.onShowHistory;
  var testResult = _ref.testResult;
  var testPanelFile = _ref.testPanelFile;
  var testInlineVisible = _ref.testInlineVisible;
  var editorPrefs = _ref.editorPrefs || {};
  var monacoReady = _ref.monacoReady !== false; // undefined means Monaco already loaded (legacy callers)

  var editorRef = useRef(null);
  var monacoRef = useRef(null);
  var latestContentRef = useRef('');
  var lastAppliedExternalVersionRef = useRef(0);
  // Set by the editor-creation effect when the tab mounts before its file content
  // has arrived. The external-content effect calls it once the load lands, so
  // persistent-undo tracking starts with the loaded file as its base instead of
  // recording the load itself as an undo op.
  var pendingHistorySetupRef = useRef(null);
  var conflictDecorationsRef = React.useRef([]);
  var conflictBlocksRef = React.useRef([]);
  var aviBaseRef = useRef(0);
  var aviMaxRef = useRef(0);
  // True while this file participates in collaborative editing (a live Yjs room).
  // When set, the persistent-undo machinery (HistoryService + Phase-2 model swap)
  // is suspended and undo is routed through the room's local Yjs UndoManager.
  var collabActiveRef = useRef(false);

  // Collaboration becomes available when a peer joins, which can be at any point
  // in the session. This flips with that transition and is a dependency of the
  // editor-creation effect below, so an already-open tab rebuilds and joins the
  // room then — reusing the persistent model, exactly like reopening.
  var _collabReadyState = useState(function () {
    return typeof CollaborationService !== 'undefined' &&
      typeof CollaborationService.isAvailable === 'function' &&
      CollaborationService.isAvailable();
  });
  var collabReady = _collabReadyState[0];
  var setCollabReady = _collabReadyState[1];

  var _conflictState = React.useState(0);
  var conflictCount = _conflictState[0];
  var setConflictCount = _conflictState[1];

  var currentConflictIndexRef = React.useRef(0);

  var _useState = useState('');
  var markup = _useState[0];
  var setMarkup = _useState[1];

  var _useState3 = useState(false);
  var isBlameVisible = _useState3[0];
  var setIsBlameVisible = _useState3[1];

  var _useState5 = useState(null);
  var blameData = _useState5[0];
  var setBlameData = _useState5[1];

  var _useState7 = useState(false);
  var isBlameLoading = _useState7[0];
  var setIsBlameLoading = _useState7[1];

  var blameDecorationsRef = useRef([]);
  var gitLineDecorationsRef = useRef([]);
  var routeDecorationsRef = useRef([]);
  // Latest git line-diff refresh, read by the poll effect so its interval does
  // not have to be torn down whenever the active tab changes.
  var gitLineRefreshRef = useRef(null);
  var blameZoneIdsRef = useRef([]);
  var testDecorationIdsRef = useRef([]);
  var testZoneIdsRef = useRef([]);

  var _useState9 = useState(false);
  var editorReady = _useState9[0];
  var setEditorReady = _useState9[1];

  var _useState11 = useState(false);
  var methodsOpen = _useState11[0];
  var setMethodsOpen = _useState11[1];

  var _useState13 = useState([]);
  var methodsList = _useState13[0];
  var setMethodsList = _useState13[1];

  var _useState15 = useState(false);
  var methodsTruncated = _useState15[0];
  var setMethodsTruncated = _useState15[1];

  var _useState17 = useState(false);
  var methodsUnavailable = _useState17[0];
  var setMethodsUnavailable = _useState17[1];

  var _useState19 = useState(null);
  var methodsDropdownPos = _useState19[0];
  var setMethodsDropdownPos = _useState19[1];

  var methodsBtnRef = useRef(null);
  // Discards a JS outline that resolves after the dropdown was closed or reopened.
  var methodsRequestRef = useRef(0);

  // Local pagination state — initialized from tab props; updated on page navigation
  var _useState21 = useState(tab.startLine || 0);
  var pageStartLine = _useState21[0];
  var setPageStartLine = _useState21[1];

  var _useState23 = useState(tab.lineCount || 0);
  var pageLineCount = _useState23[0];
  var setPageLineCount = _useState23[1];

  var _useState25 = useState(tab.totalLines || 0);
  var pageTotalLines = _useState25[0];
  var setPageTotalLines = _useState25[1];

  var _useState27 = useState(tab.totalBytes || 0);
  var pageTotalBytes = _useState27[0];
  var setPageTotalBytes = _useState27[1];

  var onFormatRef = useRef(onFormat);
  onFormatRef.current = onFormat;

  // Kept in a ref so the long-lived Monaco action closure always calls the
  // current handler rather than the one captured at registration.
  var onRunTestAtCursorRef = useRef(onRunTestAtCursor);
  onRunTestAtCursorRef.current = onRunTestAtCursor;

  var onSaveRef = useRef(onSave);
  onSaveRef.current = onSave;

  var vimStatusRef = useRef(null);
  var vimModeObjRef = useRef(null);
  var previewScrollRef = useRef(null);

  var clearTestZones = function clearTestZones(editor) {
    if (!editor) return;
    if (testZoneIdsRef.current.length === 0) return;
    editor.changeViewZones(function(accessor) {
      testZoneIdsRef.current.forEach(function(zoneId) {
        accessor.removeZone(zoneId);
      });
    });
    testZoneIdsRef.current = [];
  };

  var clearBlameZones = function clearBlameZones(editor) {
    if (!editor) return;
    if (blameZoneIdsRef.current.length === 0) return;

    editor.changeViewZones(function(accessor) {
      blameZoneIdsRef.current.forEach(function(zoneId) {
        accessor.removeZone(zoneId);
      });
    });
    blameZoneIdsRef.current = [];
  };

  var findTabByPath = function findTabByPath(path) {
    if (!path) return null;
    var state = EditorStore.getState();
    for (var i = 0; i < state.panes.length; i += 1) {
      var pane = state.panes[i];
      var match = pane.tabs.find(function (t) {
        return t.path === path;
      });
      if (match) return match;
    }
    return null;
  };

  // Watch for collaboration becoming available after the editor already mounted.
  // Event-driven, not polled: a peer can join at any point in the session, so a
  // bounded poll would either miss a late arrival or burn a timer per open tab
  // forever. CollaborationService fires only on a real transition.
  useEffect(function () {
    if (typeof CollaborationService === 'undefined' ||
        typeof CollaborationService.onAvailabilityChange !== 'function') return;
    return CollaborationService.onAvailabilityChange(function (available) {
      setCollabReady(available);
    });
  }, []);

  useEffect(function () {
    if (tab.isPreview) return;
    if (!monacoReady || !editorRef.current || !window.monaco) return;

    if (window.MbeditorEditorPlugins && window.MbeditorEditorPlugins.registerGlobalExtensions) {
      window.MbeditorEditorPlugins.registerGlobalExtensions(window.monaco);
    }

    if (window.MbeditorColorProvider) {
      window.MbeditorColorProvider.register(window.monaco);
    }

    // Register HAML Monarch grammar once
    if (!_hamlLangRegistered) {
      _hamlLangRegistered = true;
      window.monaco.languages.register({ id: 'haml', extensions: ['.haml'], aliases: ['HAML', 'haml'] });
      window.monaco.languages.setMonarchTokensProvider('haml', {
        // Monarch does not support ^ line anchors — use `@sol` state transitions instead.
        // Strategy: tokenize each line character-by-character from the root state,
        // which resets at the start of each line.
        defaultToken: 'text',
        tokenizer: {
          root: [
            // Doctype: !!! or !!!5 etc
            [/!!!.*$/, 'keyword.doctype'],
            // HAML comment: -#
            [/-#.*$/, 'comment'],
            // HTML comment: /
            [/\/.*$/, 'comment'],
            // Leading whitespace — must use \s+ (not \s*) to avoid a zero-width match
            // which Monarch treats as "no progress" and throws a tokenizer error.
            [/^\s+/, 'white'],
            // Ruby output line: = expr
            [/(=)(\s*)/, [{ token: 'keyword.operator' }, { token: '', next: '@rubyLine' }]],
            // Ruby statement line: - stmt (but not -#)
            [/(-)(\s+)/, [{ token: 'keyword.operator' }, { token: '', next: '@rubyLine' }]],
            // Tag: %tag with optional .class/#id/{ attrs }/ text
            [/%[\w:-]+/, { token: 'tag', next: '@afterTag' }],
            // Class shorthand: .foo
            [/\.[\w-]+/, { token: 'type.class', next: '@afterTag' }],
            // ID shorthand: #foo (only at line start region — before any inline text)
            [/#[\w-]+/, { token: 'type.id', next: '@afterTag' }],
            // Inline Ruby interpolation: #{...}
            [/#\{/, { token: 'delimiter.bracket', next: '@rubyInterp' }],
            // Strings
            [/"/, { token: 'string.quote', next: '@dqString' }],
            [/'/, { token: 'string.quote', next: '@sqString' }],
            // Symbol keys in attribute hashes
            [/:\w+/, 'attribute.name'],
            // Numbers
            [/\d+/, 'number'],
            // Rest of line text
            [/[^\s#"'%.\-={}]+/, 'text'],
          ],
          afterTag: [
            // Chained .class
            [/\.[\w-]+/, 'type.class'],
            // Chained #id
            [/#[\w-]+/, 'type.id'],
            // Attribute hash open
            [/\{/, { token: 'delimiter.bracket', next: '@attrHash' }],
            // Attribute paren open (HTML-style)
            [/\(/, { token: 'delimiter.paren', next: '@attrParen' }],
            // Inline = output — switchTo so rubyLine pops back to root, not afterTag
            [/=/, { token: 'keyword.operator', switchTo: '@rubyLine' }],
            // Rest of inline text
            [/#\{/, { token: 'delimiter.bracket', next: '@rubyInterp' }],
            [/"/, { token: 'string.quote', next: '@dqString' }],
            [/'/, { token: 'string.quote', next: '@sqString' }],
            [/[^\s{(\\.#="']+/, 'text'],
            [/$/, '', '@pop'],
            [/\s+/, 'white'],
          ],
          attrHash: [
            [/\}/, { token: 'delimiter.bracket', next: '@pop' }],
            [/:\w+/, 'attribute.name'],
            [/\w+:/, 'attribute.name'],
            [/"/, { token: 'string.quote', next: '@dqString' }],
            [/'/, { token: 'string.quote', next: '@sqString' }],
            [/=>/, 'keyword.operator'],
            [/[,\s]+/, 'white'],
            [/[^}:"',\s=>]+/, 'variable'],
          ],
          attrParen: [
            [/\)/, { token: 'delimiter.paren', next: '@pop' }],
            [/[\w-]+=?/, 'attribute.name'],
            [/"/, { token: 'string.quote', next: '@dqString' }],
            [/'/, { token: 'string.quote', next: '@sqString' }],
            [/\s+/, 'white'],
          ],
          rubyLine: [
            [/$/, '', '@pop'],
            [/#\{/, { token: 'delimiter.bracket', next: '@rubyInterp' }],
            [/"/, { token: 'string.quote', next: '@dqString' }],
            [/'/, { token: 'string.quote', next: '@sqString' }],
            [/\d+(\.\d+)?/, 'number'],
            [/\b(do|end|if|unless|else|elsif|case|when|then|while|until|for|in|return|yield|def|class|module|nil|true|false|self|super|and|or|not|begin|rescue|ensure|raise)\b/, 'keyword'],
            [/[A-Z][\w]*/, 'type.identifier'],
            [/[\w]+[?!]?/, 'identifier'],
            [/[+\-*\/=<>!&|^~%]+/, 'keyword.operator'],
            [/[,;.()\[\]{}]/, 'delimiter'],
          ],
          rubyInterp: [
            [/\}/, { token: 'delimiter.bracket', next: '@pop' }],
            [/"/, { token: 'string.quote', next: '@dqString' }],
            [/'/, { token: 'string.quote', next: '@sqString' }],
            [/\d+/, 'number'],
            [/[A-Z][\w]*/, 'type.identifier'],
            [/[\w]+[?!]?/, 'identifier'],
            [/[+\-*\/=<>!&|^~%,.:()\[\]]+/, 'keyword.operator'],
          ],
          dqString: [
            [/[^\\"#]+/, 'string'],
            [/#\{/, { token: 'delimiter.bracket', next: '@rubyInterp' }],
            [/\\./, 'string.escape'],
            [/"/, { token: 'string.quote', next: '@pop' }],
          ],
          sqString: [
            [/[^\\']/, 'string'],
            [/\\./, 'string.escape'],
            [/'/, { token: 'string.quote', next: '@pop' }],
          ],
        }
      });
    }

    // Register ERB (html.erb) Monarch grammar once
    if (!_erbLangRegistered) {
      _erbLangRegistered = true;
      window.monaco.languages.register({ id: 'erb', aliases: ['ERB', 'erb', 'HTML+ERB'] });
      window.monaco.languages.setMonarchTokensProvider('erb', {
        defaultToken: 'text',
        tokenizer: {
          root: [
            // ERB comment: <%#
            [/<%#/, { token: 'comment.erb', next: '@erbComment' }],
            // ERB output: <%= or <%==
            [/<%==?/, { token: 'delimiter.erb', next: '@erbCode' }],
            // ERB statement: <%
            [/<%/, { token: 'delimiter.erb', next: '@erbCode' }],
            // HTML tags
            [/(<)([\w-]+)/, [{ token: 'delimiter.html' }, { token: 'tag.html', next: '@htmlTag' }]],
            [/(<\/)([\w-]+)(>)/, [{ token: 'delimiter.html' }, { token: 'tag.html' }, { token: 'delimiter.html' }]],
            [/<!--/, { token: 'comment.html', next: '@htmlComment' }],
            [/<!DOCTYPE[^>]*>/, 'keyword.html'],
            [/&\w+;/, 'string.html.entity'],
            [/[^<&%]+/, 'text'],
          ],
          erbCode: [
            [/-%>|%>/, { token: 'delimiter.erb', next: '@pop' }],
            [/"/, { token: 'string.quote', next: '@dqString' }],
            [/'/, { token: 'string.quote', next: '@sqString' }],
            [/\d+(\.\d+)?/, 'number'],
            [/\b(do|end|if|unless|else|elsif|case|when|then|while|until|for|in|return|yield|def|class|module|nil|true|false|self|super|and|or|not|begin|rescue|ensure|raise)\b/, 'keyword'],
            [/[A-Z][\w]*/, 'type.identifier'],
            [/[\w]+[?!]?/, 'identifier'],
            [/[+\-*\/=<>!&|^~%]+/, 'keyword.operator'],
            [/[,;.()\[\]{}]/, 'delimiter'],
            [/#[^{].*$/, 'comment'],
            [/#\{/, { token: 'delimiter.bracket', next: '@rubyInterp' }],
          ],
          erbComment: [
            [/%>/, { token: 'comment.erb', next: '@pop' }],
            [/./, 'comment'],
          ],
          htmlTag: [
            [/>/, { token: 'delimiter.html', next: '@pop' }],
            [/\/?>/, { token: 'delimiter.html', next: '@pop' }],
            [/<%#/, { token: 'comment.erb', next: '@erbComment' }],
            [/<%==?/, { token: 'delimiter.erb', next: '@erbCode' }],
            [/<%/, { token: 'delimiter.erb', next: '@erbCode' }],
            [/[\w-]+=?/, 'attribute.name'],
            [/"/, { token: 'string.quote', next: '@dqString' }],
            [/'/, { token: 'string.quote', next: '@sqString' }],
            [/\s+/, 'white'],
          ],
          htmlComment: [
            [/-->/, { token: 'comment.html', next: '@pop' }],
            [/./, 'comment'],
          ],
          rubyInterp: [
            [/\}/, { token: 'delimiter.bracket', next: '@pop' }],
            [/"/, { token: 'string.quote', next: '@dqString' }],
            [/'/, { token: 'string.quote', next: '@sqString' }],
            [/[\w]+[?!]?/, 'identifier'],
            [/[+\-*\/=<>!&|^~%,.:()\[\]]+/, 'keyword.operator'],
          ],
          dqString: [
            [/[^\\"#]+/, 'string'],
            [/#\{/, { token: 'delimiter.bracket', next: '@rubyInterp' }],
            [/\\./, 'string.escape'],
            [/"/, { token: 'string.quote', next: '@pop' }],
          ],
          sqString: [
            [/[^\\']/, 'string'],
            [/\\./, 'string.escape'],
            [/'/, { token: 'string.quote', next: '@pop' }],
          ],
        }
      });
    }

    // Register JS+ERB Monarch grammar once
    if (!_jsErbLangRegistered) {
      _jsErbLangRegistered = true;
      window.monaco.languages.register({ id: 'js-erb', aliases: ['JS+ERB', 'JavaScript+ERB'] });
      window.monaco.languages.setMonarchTokensProvider('js-erb', {
        defaultToken: 'text',
        tokenizer: {
          root: [
            // ERB comment
            [/<%#/, { token: 'comment.erb', next: '@erbComment' }],
            // ERB output
            [/<%==?/, { token: 'delimiter.erb', next: '@erbCode' }],
            // ERB statement
            [/<%/, { token: 'delimiter.erb', next: '@erbCode' }],
            // JS line comments
            [/\/\/.*$/, 'comment'],
            // JS block comments
            [/\/\*/, { token: 'comment', next: '@jsBlockComment' }],
            // JS strings
            [/"/, { token: 'string.quote', next: '@dqString' }],
            [/'/, { token: 'string.quote', next: '@sqString' }],
            [/`/, { token: 'string.quote', next: '@templateString' }],
            // JS numbers
            [/\d+(\.\d+)?([eE][+-]?\d+)?/, 'number'],
            [/0x[0-9a-fA-F]+/, 'number.hex'],
            // JS keywords
            [/\b(var|let|const|function|return|if|else|for|while|do|switch|case|break|continue|new|delete|typeof|instanceof|in|of|this|class|extends|import|export|default|async|await|try|catch|finally|throw|null|undefined|true|false)\b/, 'keyword'],
            // Identifiers
            [/[A-Z][\w]*/, 'type.identifier'],
            [/[\w$]+/, 'identifier'],
            // Operators and punctuation
            [/[+\-*\/=<>!&|^~%?:]+/, 'keyword.operator'],
            [/[{}()\[\],;.]/, 'delimiter'],
            [/\s+/, 'white'],
          ],
          erbCode: [
            [/-%>|%>/, { token: 'delimiter.erb', next: '@pop' }],
            [/"/, { token: 'string.quote', next: '@dqString' }],
            [/'/, { token: 'string.quote', next: '@sqString' }],
            [/\d+(\.\d+)?/, 'number'],
            [/\b(do|end|if|unless|else|elsif|case|when|then|while|until|for|in|return|yield|def|class|module|nil|true|false|self|super|and|or|not|begin|rescue|ensure|raise)\b/, 'keyword'],
            [/[A-Z][\w]*/, 'type.identifier'],
            [/[\w]+[?!]?/, 'identifier'],
            [/[+\-*\/=<>!&|^~%]+/, 'keyword.operator'],
            [/[,;.()\[\]{}]/, 'delimiter'],
            [/#[^{].*$/, 'comment'],
          ],
          erbComment: [
            [/%>/, { token: 'comment.erb', next: '@pop' }],
            [/./, 'comment'],
          ],
          jsBlockComment: [
            [/\*\//, { token: 'comment', next: '@pop' }],
            [/./, 'comment'],
          ],
          dqString: [
            [/[^\\"]+/, 'string'],
            [/\\./, 'string.escape'],
            [/"/, { token: 'string.quote', next: '@pop' }],
          ],
          sqString: [
            [/[^\\']/, 'string'],
            [/\\./, 'string.escape'],
            [/'/, { token: 'string.quote', next: '@pop' }],
          ],
          templateString: [
            [/[^`\\$]+/, 'string'],
            [/\\./, 'string.escape'],
            [/\$\{/, { token: 'delimiter.bracket', next: '@jsExpr' }],
            [/`/, { token: 'string.quote', next: '@pop' }],
          ],
          jsExpr: [
            [/\}/, { token: 'delimiter.bracket', next: '@pop' }],
            [/[\w$]+/, 'identifier'],
            [/[+\-*\/=<>!&|^~%?:.,]+/, 'keyword.operator'],
          ],
        }
      });
    }

    var fileName = tab.path.split('/').pop() || '';
    var fileNameLower = fileName.toLowerCase();
    var language = 'plaintext';

    // Compound extensions (must check before single-extension switch)
    if (/\.js\.erb$/.test(fileNameLower)) {
      language = 'js-erb';
    } else if (/\.ts\.erb$/.test(fileNameLower)) {
      language = 'typescript';
    } else if (/\.js\.haml$/.test(fileNameLower)) {
      language = 'javascript';
    } else if (/\.css\.erb$/.test(fileNameLower)) {
      language = 'css';
    } else if (/\.scss\.erb$/.test(fileNameLower)) {
      language = 'scss';
    } else if (/\.less\.erb$/.test(fileNameLower)) {
      language = 'less';
    } else if (/\.html\.erb$/.test(fileNameLower)) {
      language = 'erb';
    } else if (/\.html\.haml$/.test(fileNameLower)) {
      language = 'haml';
    } else {

    var parts = fileName.split('.');
    var extension = parts.length > 1 ? parts.pop().toLowerCase() : '';
    switch (fileName.toLowerCase()) {
      case 'gemfile':
      case 'gemfile.lock':
      case 'rakefile':
        language = 'ruby';break;
      default:
        switch (extension) {
      case 'rb':case 'ruby':case 'gemspec':case 'rake':
          language = 'ruby';break;
      case 'js':case 'jsx':
        // Deliberate: .jsx and .js.jsx map to 'javascript' — Monaco's
        // standalone TS worker has no 'javascriptreact' language; JSX is
        // enabled globally via compilerOptions (jsx: JsxEmit.React) in
        // editor_plugins.js. Do not add a compound-extension case for .js.jsx.
        language = 'javascript';break;
      case 'ts':case 'tsx':
        language = 'typescript';break;
      // scss and less are their own Monaco languages, and reach nothing useful
      // without these: scss went to css and got flagged line by line, less went
      // nowhere and fell through to plaintext. '.sass' stays on css because
      // Monaco has no sass language, and scss would reject it just as loudly.
      case 'css':case 'sass':
        language = 'css';break;
      case 'scss':
        language = 'scss';break;
      case 'less':
        language = 'less';break;
      case 'html':
        language = 'html';break;
      case 'erb':
        language = 'erb';break;
      case 'haml':
        language = 'haml';break;
      case 'json':
        language = 'json';break;
      case 'yaml':case 'yml':
        language = 'yaml';break;
      case 'md':case 'markdown':
        language = 'markdown';break;
      case 'sh':case 'bash':case 'zsh':
        language = 'shell';break;
      case 'png':case 'jpg':case 'jpeg':case 'gif':case 'svg':case 'ico':case 'webp':case 'bmp':case 'avif':
        language = 'image';break;
        }
    }

    } // end compound-extension else

    if (tab.isDbObject) language = 'sql';

    if (language === 'image') return;

    lastAppliedExternalVersionRef.current = -1;

    // Look up or create a persistent Monaco model for this file path.
    // Reusing the model across tab switches preserves the undo/redo history.
    if (!window.__mbeditorModels) window.__mbeditorModels = {};
    var _modelEntry = window.__mbeditorModels[tab.path];
    var _reusingModel = false;
    var modelObj;
    if (_modelEntry && _modelEntry.model && !_modelEntry.model.isDisposed()) {
      modelObj = _modelEntry.model;
      _reusingModel = true;
      // Update access timestamp so LRU eviction knows this model was recently used.
      _modelEntry.lastAccessed = Date.now();
      // Re-apply language in case it changed (e.g. file renamed)
      if (modelObj.getLanguageId() !== language) {
        window.monaco.editor.setModelLanguage(modelObj, language);
      }
    } else {
      // Evict the LRU model if the cache is at capacity before creating a new one.
      TabManager.evictLruModel();

      modelObj = window.monaco.editor.createModel(tab.content, language);
      window.__mbeditorModels[tab.path] = { model: modelObj, aviBase: null, aviMax: null, lastAccessed: Date.now(), cleanVersionId: null };
      _modelEntry = window.__mbeditorModels[tab.path];
    }

    // Collaboration: open the per-file Yjs room when cable is available and this
    // is a real, editable file. When active, persistent-undo (HistoryService) and
    // the Phase-2 background model-swap replay are suspended for this file — the
    // model swap would detach a live binding and corrupt the shared document.
    var _collabActive = typeof CollaborationService !== 'undefined' &&
      !tab.truncated && !tab.fileNotFound &&
      CollaborationService.isEnabledFor(tab.path) &&
      CollaborationService.ensureRoom(tab.path);
    collabActiveRef.current = _collabActive;

    // untitled://, mbeditor:// and friends have no file to persist history
    // against — tracking them just produces doomed /file_history requests.
    var _virtualPath = (tab.path || '').indexOf('://') >= 0;
    var _historyEnabled = !_collabActive && !_virtualPath && typeof HistoryService !== 'undefined';
    // A freshly opened tab mounts empty and receives its content asynchronously.
    // Tracking must wait for that load (and start with the loaded file as its
    // base) or the load is recorded as an insert-at-origin op — the root cause of
    // both the doubled buffer (#92) and histories that grow by a file per open (#93).
    var _contentLoaded = (tab.externalContentVersion || 0) > 0 ||
                         (_reusingModel && modelObj.getValue().length > 0);

    if (_historyEnabled && _reusingModel && _contentLoaded) {
      var _histBranch = EditorStore.getState().gitBranch || '';
      if (_histBranch) {
        HistoryService.resumeTracking(_histBranch, tab.path, modelObj.getValue());
      }
    } else if (_historyEnabled && _reusingModel) {
      // A cached model that is still empty (the tab was switched away before the
      // load landed). Defer like the new-model path so the load isn't recorded.
      pendingHistorySetupRef.current = function () {
        var _branch = EditorStore.getState().gitBranch || '';
        if (_branch) HistoryService.resumeTracking(_branch, tab.path, modelObj.getValue());
      };
    }

    // Sync latestContentRef from the actual model content so the onDidChangeContent
    // handler doesn't fire a spurious onContentChange call on the first keystroke.
    latestContentRef.current = _reusingModel ? modelObj.getValue() : (tab.content || '');

    var editor = window.monaco.editor.create(editorRef.current, {
      model: modelObj,
      theme: editorPrefs.theme || 'vs-dark',
      automaticLayout: true,
      minimap: { enabled: !!(editorPrefs.minimap) },
      renderLineHighlight: editorPrefs.renderLineHighlight || 'none',
      bracketPairColorization: { enabled: editorPrefs.bracketPairColorization !== false },
      fontFamily: editorPrefs.fontFamily || "'JetBrains Mono', 'Fira Code', Consolas, 'Courier New', monospace",
      fontSize: editorPrefs.fontSize || 13,
      lineHeight: editorPrefs.lineHeight || 0,
      letterSpacing: editorPrefs.letterSpacing || 0,
      tabSize: editorPrefs.tabSize || 4,
      insertSpaces: typeof editorPrefs.insertSpaces === 'boolean' ? editorPrefs.insertSpaces : false,
      wordWrap: editorPrefs.wordWrap || 'off',
      lineNumbers: editorPrefs.lineNumbers || 'on',
      renderWhitespace: editorPrefs.renderWhitespace || 'none',
      scrollBeyondLastLine: !!(editorPrefs.scrollBeyondLastLine),
      cursorStyle: editorPrefs.cursorStyle || 'line',
      cursorBlinking: editorPrefs.cursorBlinking || 'blink',
      folding: editorPrefs.folding !== false,
      smoothScrolling: !!(editorPrefs.smoothScrolling),
      mouseWheelZoom: !!(editorPrefs.mouseWheelZoom),
      autoClosingBrackets: editorPrefs.autoClosingBrackets || 'always',
      autoClosingQuotes: editorPrefs.autoClosingQuotes || 'always',
      autoIndent: editorPrefs.autoIndent || 'full',
      // Paste inserts what was copied, unchanged. See attachEditorFeatures for
      // why re-indenting it was removed rather than repaired.
      formatOnPaste: false,
      formatOnType: editorPrefs.formatOnType === true, // off by default: on-type formatting adds per-keystroke latency on slow machines
      quickSuggestions: editorPrefs.quickSuggestions !== false,
      wordBasedSuggestions: editorPrefs.wordBasedSuggestions || 'currentDocument',
      acceptSuggestionOnEnter: editorPrefs.acceptSuggestionOnEnter || 'on',
      linkedEditing: true,
      fixedOverflowWidgets: true,
      // The context menu otherwise renders in a shadow root hung off our
      // container, out of reach of the theme's --vscode-* variables (they live
      // on .monaco-editor/.monaco-component), so it drew transparent with black
      // text. Light DOM puts it in .context-view.monaco-component, which is themed.
      useShadowDOM: false,
      hover: { above: false }
    });

    applyLargeFileTuning(editor, modelObj);

    // Read the view state from the store, not from the captured `tab` prop: this
    // effect re-runs on collabReady, and the cleanup that just ran wrote a fresher
    // snapshot than the prop this closure was created with.
    var _liveTab = findTabByPath(tab.path);
    var _viewState = (_liveTab && _liveTab.viewState) || tab.viewState;
    if (_viewState) {
      editor.restoreViewState(_viewState);
    }

    // Restore the find widget state from the previous editor (when persistFindState is on).
    if (editorPrefs.persistFindState !== false && window.__mbeditorFindState && window.__mbeditorFindState.searchString) {
      var _savedFind = window.__mbeditorFindState;
      if (_savedFind.isRevealed) {
        // Open the widget first (setTimeout so layout is ready), then re-apply the
        // saved query — actions.find may seed from the selection and overwrite it.
        setTimeout(function() {
          try {
            editor.trigger('', 'actions.find', null);
            setTimeout(function() {
              try {
                var _fc0 = editor.getContribution('editor.contrib.findController');
                if (_fc0 && _fc0.getState) {
                  _fc0.getState().change({
                    searchString: _savedFind.searchString,
                    isRegex: !!_savedFind.isRegex,
                    matchCase: !!_savedFind.matchCase,
                    wholeWord: !!_savedFind.wholeWord
                  }, false);
                }
              } catch (e) {}
            }, 0);
          } catch (e) {}
        }, 0);
      } else {
        // Widget was closed — just seed the state silently so Ctrl+F pre-fills it.
        try {
          var _fc0 = editor.getContribution('editor.contrib.findController');
          if (_fc0 && _fc0.getState) {
            _fc0.getState().change({
              searchString: _savedFind.searchString,
              isRegex: !!_savedFind.isRegex,
              matchCase: !!_savedFind.matchCase,
              wholeWord: !!_savedFind.wholeWord
            }, false);
          }
        } catch (e) {}
      }
    }

    monacoRef.current = editor;
    window.__mbeditorActiveEditor = editor;
    // Publish the live editor instance so a markdown preview in another pane
    // (a separate EditorPanel instance) can find it for scroll sync.
    _modelEntry.editor = editor;

    var scrollSyncDisposable = null;
    if (/\.(md|markdown)$/i.test(tab.path || '')) {
      scrollSyncDisposable = editor.onDidScrollChange(function () {
        if (_modelEntry.scrollSyncing) return;
        var scrollHeight = editor.getScrollHeight() - editor.getLayoutInfo().height;
        if (scrollHeight <= 0) return;
        var fraction = editor.getScrollTop() / scrollHeight;
        var previews = document.querySelectorAll('[data-preview-for]');
        for (var _p = 0; _p < previews.length; _p++) {
          if (previews[_p].getAttribute('data-preview-for') !== tab.path) continue;
          var max = previews[_p].scrollHeight - previews[_p].clientHeight;
          if (max <= 0) continue;
          _modelEntry.scrollSyncing = true;
          previews[_p].scrollTop = fraction * max;
          _modelEntry.scrollSyncing = false;
        }
      });
    }
    // Tells the status bar's cursor readout to re-attach. An event rather than
    // a prop because the editor is published imperatively here, and a listener
    // that guessed at the timing would miss the swap on a tab switch.
    window.dispatchEvent(new CustomEvent('mbeditor:active-editor'));
    // Apply read-only for paginated (truncated) files
    if (tab.truncated || tab.readOnly) {
      editor.updateOptions({ readOnly: true });
    }
    setEditorReady(editor); // the instance, not true: a rebuild (collaboration arriving) must re-run the effects keyed on it

    // Stash the workspace-relative path on the model so code-action providers
    // can identify which file they are operating on without needing React state.
    if (modelObj) modelObj._mbeditorPath = tab.path;

    if (_collabActive) {
      // Attach this editor to the file's Yjs room. onSeeded rebaselines the
      // clean-state once the binding has set the model, so seeding / late-join
      // does not spuriously mark the tab dirty.
      CollaborationService.bindEditor(tab.path, editor, modelObj, {
        onSeeded: function () {
          var m = editor.getModel();
          if (!m) return;
          var v = m.getValue();
          var avi = m.getAlternativeVersionId();
          aviBaseRef.current = avi;
          aviMaxRef.current = avi;
          var _e = window.__mbeditorModels && window.__mbeditorModels[tab.path];
          if (_e) _e.cleanVersionId = avi;
          latestContentRef.current = v;
          lastAppliedExternalVersionRef.current = Math.max(
            lastAppliedExternalVersionRef.current, tab.externalContentVersion || 0
          );
          EditorStore.setState({ canUndo: false, canRedo: false });
          TabManager.markClean(paneId, tab.id, v);
        }
      });
    }

    // Run only the test under the cursor. Registered as an editor action so it
    // gets a context-menu entry and a keybinding without another toolbar button;
    // the flask button stays whole-file.
    var runTestAtCursorDisposable = editor.addAction({
      id: 'mbeditor.runTestAtCursor',
      label: 'Run Test at Cursor',
      contextMenuGroupId: 'navigation',
      contextMenuOrder: 1.6,
      keybindings: [window.monaco.KeyMod.CtrlCmd | window.monaco.KeyMod.Shift | window.monaco.KeyCode.KeyT],
      run: function(ed) {
        var pos = ed.getPosition();
        if (pos && onRunTestAtCursorRef.current) onRunTestAtCursorRef.current(pos.lineNumber);
      }
    });

    // Paste & Place: Ruby only. An editor action gets the context-menu entry and
    // the F1 command palette listing without another toolbar button.
    var pastePlaceDisposable = editor.addAction({
      id: 'mbeditor.pastePlace',
      label: 'Paste & Place Ruby Method...',
      precondition: 'editorLangId == ruby',
      contextMenuGroupId: 'navigation',
      contextMenuOrder: 1.7,
      run: function() { EditorStore.setState({ isPastePlaceVisible: true }); }
    });

    // Cmd/Ctrl+L: the selected lines (the cursor's line when nothing is
    // selected) become a reference in the AI panel's next message. A selection
    // ending at column 1 of a line does not take that line.
    var addToAiDisposable = editor.addAction({
      id: 'mbeditor.addToAiMessage',
      label: 'Add to AI message',
      contextMenuGroupId: 'navigation',
      contextMenuOrder: 1.8,
      keybindings: [window.monaco.KeyMod.CtrlCmd | window.monaco.KeyCode.KeyL],
      run: function(ed) {
        var model = ed.getModel();
        var sel = ed.getSelection();
        var path = model && model._mbeditorPath;
        if (!sel || !path || path.indexOf('://') >= 0 || !window.MbeditorAiAddRef) return;
        var end = sel.endLineNumber > sel.startLineNumber && sel.endColumn === 1 ? sel.endLineNumber - 1 : sel.endLineNumber;
        window.MbeditorAiAddRef({ type: 'lines', path: path, start: sel.startLineNumber, end: end });
      }
    });

    // No custom "Format Document" action: Ruby now has a real formatting
    // provider, so Monaco contributes that context-menu entry itself, and a
    // second one of our own showed up as a duplicate. Languages with no
    // provider keep reaching formatting through the toolbar button.
    var formatActionDisposable = null;

    // Ctrl/Cmd+P → quick-open. Bound at the Monaco level (not just the window
    // listener) so the editor intercepts the key while it has focus; otherwise
    // the browser's native print dialog fires before the bubbled window handler
    // can preventDefault. The vim-mode mapping handles this separately.
    editor.addCommand(window.monaco.KeyMod.CtrlCmd | window.monaco.KeyCode.KeyP, function() {
      EditorStore.setState({ isQuickOpenVisible: true });
    });

    // PageUp/PageDown walk a back/forward navigation history (go-to-definition,
    // search results, file switches), replacing the default page-scroll behaviour.
    editor.addCommand(window.monaco.KeyCode.PageUp, function() {
      TabManager.navigateBack();
    });
    editor.addCommand(window.monaco.KeyCode.PageDown, function() {
      TabManager.navigateForward();
    });

    var editorPluginDisposable = null;
    if (window.MbeditorEditorPlugins && window.MbeditorEditorPlugins.attachEditorFeatures) {
      editorPluginDisposable = window.MbeditorEditorPlugins.attachEditorFeatures(editor, language);
    }

    // Column selection only when Ctrl/Cmd is held during drag.
    // We toggle Monaco's columnSelection option on Ctrl/Cmd+mousedown and reset on mouseup.
    // Alt+mousedown without Ctrl/Cmd is suppressed (preventDefault stops Monaco's built-in Alt+drag).
    var onColumnMouseDown = function(ev) {
      if (ev.ctrlKey || ev.metaKey) {
        editor.updateOptions({ columnSelection: true });
      } else if (ev.altKey) {
        ev.preventDefault();
      }
    };
    var onColumnMouseUp = function() {
      editor.updateOptions({ columnSelection: false });
    };
    var editorDomNode = editor.getDomNode();
    editorDomNode.addEventListener('mousedown', onColumnMouseDown, true);
    document.addEventListener('mouseup', onColumnMouseUp, true);

    var onFindWidgetKeyDown = function(e) {
      if (!e.target || !e.target.closest) return;
      if (!e.target.closest('.find-widget')) return;
      if (e.key === 'ArrowDown') {
        e.preventDefault();
        e.stopPropagation();
        editor.trigger('keyboard', 'editor.action.nextMatchFindAction', null);
      } else if (e.key === 'ArrowUp') {
        e.preventDefault();
        e.stopPropagation();
        editor.trigger('keyboard', 'editor.action.previousMatchFindAction', null);
      }
    };
    editorDomNode.addEventListener('keydown', onFindWidgetKeyDown, true);

    var columnSelectDisposable = {
      dispose: function() {
        editorDomNode.removeEventListener('mousedown', onColumnMouseDown, true);
        document.removeEventListener('mouseup', onColumnMouseUp, true);
        editorDomNode.removeEventListener('keydown', onFindWidgetKeyDown, true);
      }
    };

    // Track undo/redo availability via Monaco's alternativeVersionId.
    // AVI goes up on every edit, down on undo, back up on redo.
    // When reusing an existing model, restore the saved AVI thresholds so the
    // canUndo/canRedo buttons reflect the real state of the undo stack.
    var avi = modelObj.getAlternativeVersionId();
    if (_reusingModel && _modelEntry.aviBase !== null) {
      aviBaseRef.current = _modelEntry.aviBase;
      aviMaxRef.current = _modelEntry.aviMax !== null ? _modelEntry.aviMax : avi;
    } else {
      aviBaseRef.current = avi;
      aviMaxRef.current = avi;
      // Record the clean baseline for dirty-state tracking on initial model creation.
      _modelEntry.cleanVersionId = avi;
    }
    EditorStore.setState({ canUndo: avi > aviBaseRef.current, canRedo: avi < aviMaxRef.current });

    // Attached to whichever model the editor currently holds. The phase-2 replay
    // below can swap the model, so this must be re-attached to the replacement —
    // a listener left on the old model would silently stop tracking edits.
    var _attachContentListener = function (model) {
      // onDidChangeContent fires per keystroke, and the full-buffer work it used
      // to do — one getValue() plus two whole-file CRLF normalisations — costs
      // ~12ms per keystroke on a large file, on the main thread, ahead of
      // Monaco's own processing. The AVI bookkeeping below stays per-event and
      // O(1); the buffer is materialised once on a trailing edge (and once more
      // by TabManager's own 250ms flush, via the provider passed to markDirty).
      var _contentSyncTimer = null;
      var _contentProvider = function () {
        return model.isDisposed() ? null : model.getValue();
      };
      var _flushContentSync = function () {
        _contentSyncTimer = null;
        var val = _contentProvider();
        if (val === null) return;
        latestContentRef.current = val;
        onContentChange(val);
      };

      var _contentListener = model.onDidChangeContent(function (e) {
        if (!_collabActive && typeof HistoryService !== 'undefined') {
          HistoryService.recordOps(tab.path, e.changes);
        }
        var currentAvi = model.getAlternativeVersionId();
        if (!e.isUndoing && !e.isRedoing) {
          // New edit: redo stack discarded at this point, so max resets here
          aviMaxRef.current = currentAvi;
        } else if (currentAvi > aviMaxRef.current) {
          aviMaxRef.current = currentAvi;
        }
        var newCanUndo = currentAvi > aviBaseRef.current;
        var newCanRedo = currentAvi < aviMaxRef.current;
        var _st = EditorStore.getState();
        if (_st.canUndo !== newCanUndo || _st.canRedo !== newCanRedo) {
          EditorStore.setState({ canUndo: newCanUndo, canRedo: newCanRedo });
        }

        // Dirty-state tracking via alternativeVersionId — O(1), no string comparison.
        // AVI decrements on undo so it returns to cleanVersionId after a full undo.
        // Skip entirely when cleanVersionId is null — file is mid-load, not yet settled.
        var _entry = window.__mbeditorModels && window.__mbeditorModels[tab.path];
        var _cleanAvi = _entry && _entry.cleanVersionId;
        if (_cleanAvi !== null && _cleanAvi !== undefined) {
          if (currentAvi !== _cleanAvi) {
            TabManager.markDirty(paneId, tab.id, _contentProvider);
          } else {
            TabManager.markClean(paneId, tab.id, _contentProvider);
          }
        }

        // Draft persistence is the only remaining consumer of the full text.
        // Coalesce it onto the same 250ms edge TabManager uses for content writes.
        if (_contentSyncTimer === null) {
          _contentSyncTimer = setTimeout(_flushContentSync, 250);
        }
      });
      return {
        dispose: function () {
          if (_contentSyncTimer !== null) { clearTimeout(_contentSyncTimer); _contentSyncTimer = null; }
          _contentListener.dispose();
        }
      };
    };

    var contentDisposable = _attachContentListener(modelObj);

    // Phase 2: background undo-history replay.
    // Only run for newly-created models (reused models already have their undo
    // stack). Tracking and replay both wait for the file load: the base is the
    // loaded content, so the load is neither recorded nor buffered.
    var _phase2CleanupFn = null;
    if (_historyEnabled && !_reusingModel) {
      var _phase2Path   = tab.path;
      var _phase2Buf    = [];
      var _phase2Active = true;
      var _phase2ModelA = modelObj;
      var _phase2Listener = null;
      var _historyStarted = false;
      var _startHistory = null;

      _phase2CleanupFn = function () {
        _phase2Active = false;
        if (_phase2Listener) _phase2Listener.dispose();
      };

      _startHistory = function () {
        if (_historyStarted || !_phase2Active) return;
        var _phase2Branch = EditorStore.getState().gitBranch || '';
        if (!_phase2Branch) return;
        _historyStarted = true;

        HistoryService.beginTracking(_phase2Branch, _phase2Path, _phase2ModelA.getValue());

        // Buffer edits made on model A between the load and the replay swap so
        // they can be re-applied to the replayed model B.
        _phase2Listener = _phase2ModelA.onDidChangeContent(function (ev) {
          if (!_phase2Active) return;
          for (var _ci = 0; _ci < ev.changes.length; _ci++) {
            var _c = ev.changes[_ci];
            _phase2Buf.push([
              _c.range.startLineNumber, _c.range.startColumn,
              _c.range.endLineNumber,   _c.range.endColumn,
              _c.text
            ]);
          }
        });

        var _runPhase2 = function () {
          if (!_phase2Active) return;
          HistoryService.fetchHistory(_phase2Branch, _phase2Path).then(function (hist) {
            if (!_phase2Active) return;
            if (!hist || !hist.ops || hist.ops.length === 0) {
              if (_phase2Listener) _phase2Listener.dispose();
              return;
            }

            var _lang = modelObj.getLanguageId();
            var modelB = window.monaco.editor.createModel(hist.base, _lang);

            HistoryService.setReplayInProgress(_phase2Path, true);
            try {
              for (var _oi = 0; _oi < hist.ops.length; _oi++) {
                var _op = hist.ops[_oi];
                modelB.pushEditOperations([], [{
                  range: new window.monaco.Range(_op[0], _op[1], _op[2], _op[3]),
                  text:  _op[4] || ''
                }], function () { return null; });
              }
            } catch (e) {
              HistoryService.setReplayInProgress(_phase2Path, false);
              if (_phase2Listener) _phase2Listener.dispose();
              modelB.dispose();
              return;
            }
            HistoryService.setReplayInProgress(_phase2Path, false);

            // Fold in the edits made on model A while the replay was in flight,
            // THEN validate. Applying them after the check is what let a buffered
            // initial load slip through and duplicate the file (#92).
            if (_phase2Buf.length > 0) {
              try {
                for (var _bi = 0; _bi < _phase2Buf.length; _bi++) {
                  var _bop = _phase2Buf[_bi];
                  modelB.pushEditOperations([], [{
                    range: new window.monaco.Range(_bop[0], _bop[1], _bop[2], _bop[3]),
                    text:  _bop[4] || ''
                  }], function () { return null; });
                }
              } catch (e) {
                if (_phase2Listener) _phase2Listener.dispose();
                modelB.dispose();
                return;
              }
            }

            if (modelB.getValue() !== _phase2ModelA.getValue()) {
              if (_phase2Listener) _phase2Listener.dispose();
              modelB.dispose();
              return;
            }

            if (_phase2Listener) _phase2Listener.dispose();
            if (!_phase2Active) { modelB.dispose(); return; }

            if (modelB.getLanguageId() !== _lang) {
              window.monaco.editor.setModelLanguage(modelB, _lang);
            }
            modelB._mbeditorPath = _phase2Path;

            var _vs = editor.saveViewState();
            editor.setModel(modelB);
            if (_vs) editor.restoreViewState(_vs);

            var _oldEntry = window.__mbeditorModels[_phase2Path];
            if (_oldEntry && _oldEntry.model !== modelB) {
              var _oldModel = _oldEntry.model;
              // modelB holds the same text as modelA but its own version-id sequence,
              // so re-anchor the clean baseline. Carry the dirty state across: when the
              // tab was already dirty, -1 can never match a real AVI, so it stays dirty.
              var _oldClean = _oldEntry.cleanVersionId;
              var _wasDirty = _oldClean !== null && _oldClean !== undefined &&
                              _oldModel.getAlternativeVersionId() !== _oldClean;
              var _newAvi = modelB.getAlternativeVersionId();
              window.__mbeditorModels[_phase2Path] = {
                model:          modelB,
                aviBase:        aviBaseRef.current,
                aviMax:         _newAvi,
                lastAccessed:   Date.now(),
                cleanVersionId: _wasDirty ? -1 : _newAvi
              };
              aviMaxRef.current = _newAvi;
              setTimeout(function () {
                if (_oldModel && !_oldModel.isDisposed()) _oldModel.dispose();
              }, 0);
            }

            // Move the content listener onto modelB. It carries dirty tracking, content
            // sync and history recording — leaving it on modelA strands all three.
            contentDisposable.dispose();
            contentDisposable = _attachContentListener(modelB);
          }).catch(function () {
            if (_phase2Listener) _phase2Listener.dispose();
          });
        };

        if (typeof requestIdleCallback !== 'undefined') {
          requestIdleCallback(_runPhase2, { timeout: 2000 });
        } else {
          setTimeout(_runPhase2, 200);
        }
      };

      if (_contentLoaded) {
        _startHistory();
      } else {
        pendingHistorySetupRef.current = _startHistory;
      }
    }

    return function () {
      blameDecorationsRef.current = editor.deltaDecorations(blameDecorationsRef.current, []);
      testDecorationIdsRef.current = editor.deltaDecorations(testDecorationIdsRef.current, []);
      clearBlameZones(editor);
      clearTestZones(editor);
      TabManager.saveTabViewState(tab.id, editor.saveViewState());
      // Persist AVI thresholds on the model entry so undo/redo state is correct on return.
      var _me = window.__mbeditorModels && window.__mbeditorModels[tab.path];
      if (_me) {
        _me.aviBase = aviBaseRef.current;
        _me.aviMax = aviMaxRef.current;
      }
      // Save the current find widget state so it can be restored on next tab switch.
      // Only overwrite the global state when there is an actual search string — this
      // prevents a blank/fresh editor from clobbering the shared query.
      if (editorPrefs.persistFindState !== false) {
        try {
          var _fc = editor.getContribution('editor.contrib.findController');
          if (_fc && _fc.getState) {
            var _fs = _fc.getState();
            if (_fs.searchString) {
              window.__mbeditorFindState = {
                searchString: _fs.searchString,
                isRegex: _fs.isRegex,
                matchCase: _fs.matchCase,
                wholeWord: _fs.wholeWord,
                isRevealed: _fs.isRevealed
              };
            }
          }
        } catch (e) {}
      }
      if (window.__mbeditorActiveEditor === editor) {
        window.__mbeditorActiveEditor = null;
        window.dispatchEvent(new CustomEvent('mbeditor:active-editor'));
      }
      if (scrollSyncDisposable) scrollSyncDisposable.dispose();
      if (_modelEntry.editor === editor) _modelEntry.editor = null;
      if (editorPluginDisposable) editorPluginDisposable.dispose();
      if (formatActionDisposable) formatActionDisposable.dispose();
      runTestAtCursorDisposable.dispose();
      pastePlaceDisposable.dispose();
      addToAiDisposable.dispose();
      columnSelectDisposable.dispose();
      contentDisposable.dispose();
      EditorStore.setState({ canUndo: false, canRedo: false });
      pendingHistorySetupRef.current = null;
      if (_phase2CleanupFn) _phase2CleanupFn();
      if (_collabActive) CollaborationService.unbindEditor(tab.path, editor);
      // Detach the model before disposing the editor so the model (and its undo
      // history) survives for when the user returns to this tab.
      editor.setModel(null);
      editor.dispose();
    };
  }, [tab.id, tab.isPreview, monacoReady, collabReady]); // re-run on tab switch, when Monaco becomes ready, or when collaboration becomes available

  // Listen for external content changes (e.g. after Format/Load)
  // Only applies when externalContentVersion advances — prevents stale typing-originated
  // React renders from rolling back content the user just typed.
  useEffect(function () {
    var editor = monacoRef.current;
    if (!editor || typeof tab.content !== 'string') return;

    // The editor effect defers persistent-undo tracking until the file load
    // lands (see pendingHistorySetupRef). Start it here, after the content has
    // been applied, so the loaded file is the history base rather than an op.
    var _runPendingHistory = function () {
      var pending = pendingHistorySetupRef.current;
      if (pending) {
        pendingHistorySetupRef.current = null;
        pending();
      }
    };

    var extVersion = tab.externalContentVersion || 0;
    if (extVersion <= lastAppliedExternalVersionRef.current) {
      _runPendingHistory();
      return;
    }

    // For a collaboration late-join the shared document is authoritative; applying
    // the disk content would clobber it. Mark this version consumed and skip.
    if (collabActiveRef.current && typeof CollaborationService !== 'undefined' &&
        CollaborationService.consumesDiskLoad(tab.path)) {
      lastAppliedExternalVersionRef.current = extVersion;
      _runPendingHistory();
      return;
    }

    lastAppliedExternalVersionRef.current = extVersion;
    latestContentRef.current = tab.content; // keep ref in sync for onDidChangeContent closure

    var model = editor.getModel();
    if (!model) return;

    // Normalize before comparing to prevent false positive dirty edits
    var vNorm = editor.getValue().replace(/\r\n/g, '\n');
    var cNorm = tab.content.replace(/\r\n/g, '\n');
    if (vNorm !== cNorm) {
      if (!vNorm) {
        // If the editor is currently completely empty, treat it as an initial load.
        // setValue clears the undo stack which is correct for initial load.
        // Null cleanVersionId before setValue so the synchronous onDidChangeContent
        // fires during setValue and skips the dirty check (cleanVersionId is null).
        var _initEntry = window.__mbeditorModels && window.__mbeditorModels[tab.path];
        if (_initEntry) _initEntry.cleanVersionId = null;

        editor.setValue(tab.content);
        // Reset the AVI baseline: setValue clears the undo stack so anything before
        // this point is no longer reachable. Also clear the canUndo/canRedo display.
        var newBase = model.getAlternativeVersionId();
        aviBaseRef.current = newBase;
        aviMaxRef.current = newBase;
        if (_initEntry) _initEntry.cleanVersionId = newBase;
        EditorStore.setState({ canUndo: false, canRedo: false });
      } else {
        // Keep undo stack for formats or replaces by using executeEdits
        var _extEntry = window.__mbeditorModels && window.__mbeditorModels[tab.path];
        if (_extEntry) _extEntry.cleanVersionId = null;
        editor.pushUndoStop();
        editor.executeEdits("external", [{
          range: model.getFullModelRange(),
          text: tab.content
        }]);
        editor.pushUndoStop();
        // Re-anchor the clean baseline so onDidChangeContent doesn't mark this
        // externally-applied content as a dirty edit.
        var _newExtAvi = model.getAlternativeVersionId();
        if (_extEntry) _extEntry.cleanVersionId = _newExtAvi;
        aviBaseRef.current = _newExtAvi;
      }
    }

    // Empty file: content already matches, but tracking still has to start.
    _runPendingHistory();

    // The model now holds the disk content. A room that deferred attaching while
    // this fetch was in flight can seed the shared doc from it.
    if (collabActiveRef.current && typeof CollaborationService !== 'undefined') {
      CollaborationService.contentReady(tab.path);
    }
  }, [tab.content, tab.externalContentVersion]);

  useEffect(function () {
    var editor = monacoRef.current;
    if (!editor || !window.monaco || typeof tab.content !== 'string') return;
    var model = editor.getModel();
    if (!model) return;

    if (!ConflictParser.hasConflicts(tab.content)) {
      conflictDecorationsRef.current = model.deltaDecorations(conflictDecorationsRef.current, []);
      conflictBlocksRef.current = [];
      setConflictCount(0);
      return;
    }

    var blocks = ConflictParser.parse(tab.content);
    conflictBlocksRef.current = blocks;
    setConflictCount(blocks.length);

    var decorations = [];
    blocks.forEach(function (block) {
      decorations.push({
        range: new window.monaco.Range(block.startLine + 1, 1, block.startLine + 1, 1),
        options: { isWholeLine: true, className: 'mb-conflict-marker-line' }
      });
      if (block.headEnd > block.startLine + 1) {
        decorations.push({
          range: new window.monaco.Range(block.startLine + 2, 1, block.headEnd, 1),
          options: { isWholeLine: true, className: 'mb-conflict-head' }
        });
      }
      decorations.push({
        range: new window.monaco.Range(block.dividerLine + 1, 1, block.dividerLine + 1, 1),
        options: { isWholeLine: true, className: 'mb-conflict-marker-line' }
      });
      if (block.endLine > block.dividerLine + 1) {
        decorations.push({
          range: new window.monaco.Range(block.dividerLine + 2, 1, block.endLine, 1),
          options: { isWholeLine: true, className: 'mb-conflict-incoming' }
        });
      }
      decorations.push({
        range: new window.monaco.Range(block.endLine + 1, 1, block.endLine + 1, 1),
        options: { isWholeLine: true, className: 'mb-conflict-marker-line' }
      });
    });

    conflictDecorationsRef.current = model.deltaDecorations(conflictDecorationsRef.current, decorations);
  }, [tab.content, tab.externalContentVersion]);

  // Apply editorPrefs changes to a running editor without remounting
  useEffect(function () {
    if (!window.monaco) return;
    var theme = editorPrefs.theme || 'vs-dark';
    window.monaco.editor.setTheme(theme);
    if (monacoRef.current) {
      monacoRef.current.updateOptions({
        fontSize: editorPrefs.fontSize || 13,
        fontFamily: editorPrefs.fontFamily || "'JetBrains Mono', 'Fira Code', Consolas, 'Courier New', monospace",
        lineHeight: editorPrefs.lineHeight || 0,
        letterSpacing: editorPrefs.letterSpacing || 0,
        tabSize: editorPrefs.tabSize || 4,
        insertSpaces: typeof editorPrefs.insertSpaces === 'boolean' ? editorPrefs.insertSpaces : false,
        wordWrap: editorPrefs.wordWrap || 'off',
        lineNumbers: editorPrefs.lineNumbers || 'on',
        renderWhitespace: editorPrefs.renderWhitespace || 'none',
        minimap: { enabled: !!(editorPrefs.minimap) },
        scrollBeyondLastLine: !!(editorPrefs.scrollBeyondLastLine),
        bracketPairColorization: { enabled: editorPrefs.bracketPairColorization !== false },
        renderLineHighlight: editorPrefs.renderLineHighlight || 'none',
        cursorStyle: editorPrefs.cursorStyle || 'line',
        cursorBlinking: editorPrefs.cursorBlinking || 'blink',
        folding: editorPrefs.folding !== false,
        smoothScrolling: !!(editorPrefs.smoothScrolling),
        mouseWheelZoom: !!(editorPrefs.mouseWheelZoom),
        autoClosingBrackets: editorPrefs.autoClosingBrackets || 'always',
        autoClosingQuotes: editorPrefs.autoClosingQuotes || 'always',
        autoIndent: editorPrefs.autoIndent || 'full',
        // Paste inserts what was copied, unchanged. See attachEditorFeatures
        // for why re-indenting it was removed rather than repaired.
        formatOnPaste: false,
        formatOnType: editorPrefs.formatOnType === true, // off by default: on-type formatting adds per-keystroke latency on slow machines
        quickSuggestions: editorPrefs.quickSuggestions !== false,
        wordBasedSuggestions: editorPrefs.wordBasedSuggestions || 'currentDocument',
        linkedEditing: true,
        acceptSuggestionOnEnter: editorPrefs.acceptSuggestionOnEnter || 'on'
      });
      // Re-apply large-file tuning last so a prefs change can't re-enable the
      // expensive features for a big file.
      applyLargeFileTuning(monacoRef.current, monacoRef.current.getModel());
    }
  }, [editorPrefs]);

  useEffect(function () {
    var editor = monacoRef.current;
    if (!editor || !editorPrefs.indentRainbow) return;
    var rainbow = window.MbeditorEditorPlugins.attachIndentRainbow(editor);
    return function () { rainbow.dispose(); };
  }, [editorPrefs.indentRainbow, editorReady]);

  // Toggle vim mode when editorPrefs.vimMode changes
  useEffect(function () {
    var editor = monacoRef.current;
    if (!editor) return;

    if (editorPrefs.vimMode) {
      // Lazy-load monaco-vim (bundled UMD; binds to the window.monaco global)
      window.loadMonacoVim(function(MonacoVim) {
        // Dispose any previous instance first (e.g. editorPrefs changed rapidly)
        if (vimModeObjRef.current) {
          try { vimModeObjRef.current.dispose(); } catch (e) {}
          vimModeObjRef.current = null;
        }
        var statusNode = vimStatusRef.current;
        if (!statusNode || !monacoRef.current) return;
        var vimInstance = MonacoVim.initVimMode(monacoRef.current, statusNode);
        // Wire :w and :wq to the editor's save action
        MonacoVim.VimMode.Vim.defineEx('write', 'w', function() {
          if (onSaveRef.current) onSaveRef.current();
        });
        MonacoVim.VimMode.Vim.defineEx('wq', 'wq', function() {
          if (onSaveRef.current) onSaveRef.current();
        });
        // Wire Ctrl+P to quick-open (VIM intercepts the key before the window listener sees it)
        MonacoVim.VimMode.Vim.defineEx('mbeditorquickopen', null, function() {
          EditorStore.setState({ isQuickOpenVisible: true });
        });
        MonacoVim.VimMode.Vim.map('<C-p>', ':mbeditorquickopen<CR>', 'normal');
        MonacoVim.VimMode.Vim.map('<C-p>', ':mbeditorquickopen<CR>', 'visual');
        // :split / :vsplit — open the current file in the other pane and focus it.
        // Both map to the same behaviour since the editor always has exactly two panes.
        var openInOtherPane = function() {
          var model = monacoRef.current && monacoRef.current.getModel();
          var filePath = model && model._mbeditorPath;
          if (!filePath || typeof TabManager === 'undefined') return;
          var otherPaneId = paneId === 1 ? 2 : 1;
          // forcePaneId (4th arg) bypasses the "redirect empty pane 2 → pane 1" guard.
          TabManager.openTab(filePath, filePath.split('/').pop(), null, otherPaneId);
          TabManager.focusPane(otherPaneId);
          window.dispatchEvent(new CustomEvent('mbeditor:focusPane', { detail: { paneId: otherPaneId } }));
        };
        MonacoVim.VimMode.Vim.defineEx('split', 'sp', openInOtherPane);
        MonacoVim.VimMode.Vim.defineEx('vsplit', 'vs', openInOtherPane);
        vimModeObjRef.current = vimInstance;
      });
    } else {
      if (vimModeObjRef.current) {
        try { vimModeObjRef.current.dispose(); } catch (e) {}
        vimModeObjRef.current = null;
      }
    }

    return function() {
      if (vimModeObjRef.current) {
        try { vimModeObjRef.current.dispose(); } catch (e) {}
        vimModeObjRef.current = null;
      }
    };
  }, [editorPrefs.vimMode]);

  // Focus this pane's Monaco editor when MbeditorApp dispatches mbeditor:focusPane
  // (used by the vim Ctrl+W panel-switching handler to move keyboard focus).
  useEffect(function() {
    function onFocusPane(e) {
      if (e.detail && e.detail.paneId === paneId && monacoRef.current) {
        monacoRef.current.focus();
      }
    }
    window.addEventListener('mbeditor:focusPane', onFocusPane);
    return function() { window.removeEventListener('mbeditor:focusPane', onFocusPane); };
  }, [paneId]);

  // Jump to line if specified.
  //
  // The wait for content is load-bearing, not defensive. Opening a search hit
  // in a file that wasn't already open runs this effect once while the model
  // is still empty: the jump clamped to line 1 and then cleared gotoLine, so
  // when the content finally arrived there was nothing left to re-trigger it
  // and the cursor stayed on the wrong line. Whether it misbehaved came down
  // to whether the fetch beat a 50 ms timer — hence "sometimes".
  useEffect(function () {
    if (!tab.gotoLine || !monacoRef.current) return;
    if (tab.loading) return;

    var editor = monacoRef.current;
    var timer = setTimeout(function () {
      var model = editor.getModel();
      if (!model || model.isDisposed()) return;

      // A result can outlive the line it pointed at (the file shrank since the
      // scan). Clamp instead of asking Monaco for a line that isn't there.
      var line = Math.max(1, Math.min(tab.gotoLine, model.getLineCount()));
      var column = tab.gotoCol || 1;
      var maxColumn = model.getLineMaxColumn(line);
      if (column > maxColumn) column = maxColumn;
      // With both bounds the match itself is selected and the cursor ends up
      // just past it — where you'd start typing. With only gotoCol the
      // selection is empty, which is exactly setPosition.
      var endColumn = Math.min(tab.gotoEndCol || column, maxColumn);

      editor.revealLineInCenter(line);
      // setSelection(IRange) parks the cursor at the range's end, so no
      // setPosition afterwards — that would collapse the selection again.
      editor.setSelection({
        startLineNumber: line, startColumn: column,
        endLineNumber: line, endColumn: endColumn
      });
      editor.focus();

      TabManager.saveTabViewState(tab.id, editor.saveViewState());
      TabManager.clearGotoLine(paneId, tab.path);
    }, 50);

    return function () { clearTimeout(timer); };
  }, [tab.gotoLine, tab.gotoCol, tab.gotoEndCol, tab.content, tab.loading, editorReady]);

  // Take keyboard focus when the opener asked for it (TabManager.requestFocus):
  // once the content has loaded and the Monaco instance exists. Until then
  // the request waits: editorReady flipping re-runs this. An image tab never
  // gets an editor, so its request is dropped.
  useEffect(function () {
    if (!tab.focusOnLoad || tab.loading) return;
    var editor = monacoRef.current;
    if (!editor) {
      if (tab.isImage) TabManager.clearFocusRequest(paneId, tab.id);
      return;
    }
    editor.focus();
    TabManager.clearFocusRequest(paneId, tab.id);
  }, [tab.focusOnLoad, tab.loading, editorReady]);

  // Apply RuboCop markers
  useEffect(function () {
    if (monacoRef.current && window.monaco) {
      var model = monacoRef.current.getModel();
      if (model) {
        var monacoMarkers = markers.map(function (m) {
          // Backend severities map 1:1 onto MarkerSeverity. Grading them
          // properly is what stops RuboCop's convention offenses — the bulk of
          // any lint run — from rendering as a wall of yellow warnings.
          var sev = MARKER_SEVERITY[m.severity];
          return {
            severity: sev != null ? sev : window.monaco.MarkerSeverity.Warning,
            // RuboCop-sourced markers keep the 'rubocop' source so the quick-fix
        // code action provider offers a lightbulb; other sources (e.g. Prism
        // syntax errors from ruby-lsp) correctly get none.
        source: m.source || 'rubocop',
            // An object code renders the cop name as a link to its docs page.
            // Readers must cope with both shapes — see codeValue() in
            // editor_plugins.js.
            code: m.codeHref
              ? { value: m.copName || '', target: window.monaco.Uri.parse(m.codeHref) }
              : (m.copName || ''),
            // Fades the range instead of squiggling it: dead code reads as
            // absent rather than as a problem.
            tags: m.unnecessary ? [window.monaco.MarkerTag.Unnecessary] : undefined,
            message: m.message,
            startLineNumber: m.startLine,
            startColumn: m.startCol,
            endLineNumber: m.endLine,
            endColumn: m.endCol
          };
        });
        window.monaco.editor.setModelMarkers(model, 'rubocop', monacoMarkers);
        // Track which cops are autocorrectable so the quick-fix provider can
        // skip lightbulbs for cops that can never be machine-fixed.
        model._mbeditorCorrectableCops = new Set(
          markers.filter(function(m) { return m.correctable && m.copName; }).map(function(m) { return m.copName; })
        );
        // ruby-lsp ships the complete edits for each fix inside the diagnostic,
        // so the code-action provider can apply one without any request at all.
        // They ride a side map rather than the marker because setModelMarkers
        // normalises marker objects and drops unknown properties.
        var fixes = {};
        markers.forEach(function (m) {
          if (m.fixes && m.fixes.length) {
            fixes[MbeditorEditorPlugins.markerFixKey(m)] = m.fixes;
          }
        });
        model._mbeditorFixes = fixes;
      }
    }
  }, [markers, tab.id]);

  // Sync pagination state when tab changes (different file or fresh load)
  useEffect(function () {
    setPageStartLine(tab.startLine || 0);
    setPageLineCount(tab.lineCount || 0);
    setPageTotalLines(tab.totalLines || 0);
    setPageTotalBytes(tab.totalBytes || 0);
  }, [tab.id]);

  // Apply read-only mode based on tab.truncated whenever the editor or truncated flag changes
  useEffect(function () {
    if (monacoRef.current) {
      monacoRef.current.updateOptions({ readOnly: !!(tab.truncated || tab.readOnly) });
    }
  }, [tab.truncated, tab.readOnly, editorReady]);

  // Reset blame + test decorations when file path changes
  useEffect(function () {
    setBlameData(null);
    setIsBlameLoading(false);

    if (monacoRef.current && monacoRef.current.getModel()) {
      clearBlameZones(monacoRef.current);
      clearTestZones(monacoRef.current);
      blameDecorationsRef.current = monacoRef.current.deltaDecorations(blameDecorationsRef.current, []);
      testDecorationIdsRef.current = monacoRef.current.deltaDecorations(testDecorationIdsRef.current, []);
    }
  }, [tab.path]);

  // Tint line numbers by git status: green added, orange modified, red where
  // lines were removed.
  //
  // The ranges come from `git diff -U0` against HEAD, so they describe the file
  // as last written to disk. Monaco anchors decorations to the model and shifts
  // them as you type, which keeps them roughly right mid-edit; the authoritative
  // refresh happens on the signals wired up at the end of this effect.

  // Poll cadence for the tint, matching the file tree's. Slower to react than a
  // filesystem watcher would be, at the cost of one `git diff -U0` on one file
  // per visible pane — against a resource nothing else is competing for, rather
  // than a share of the kernel's inotify budget.
  var GIT_LINE_POLL_MS = 10000;

  useEffect(function () {
    // Virtual tabs (untitled://, mbeditor://, diff views) have no file behind
    // them — polling git for one is a guaranteed-404 request every 10s.
    if (!gitAvailable || !tab.path || tab.isDiff || tab.isCombinedDiff) return;
    if (tab.path.indexOf('://') >= 0) return;

    var cancelled = false;

    function clear() {
      if (!monacoRef.current || !monacoRef.current.getModel()) return;
      gitLineDecorationsRef.current =
        monacoRef.current.deltaDecorations(gitLineDecorationsRef.current, []);
    }

    function apply(data) {
      var editor = monacoRef.current;
      var model = editor && editor.getModel();
      if (!model || !window.monaco) return;

      var lineCount = model.getLineCount();
      var decorations = [];

      function push(ranges, className) {
        (ranges || []).forEach(function (range) {
          // A deletion above the first line is reported as line 0; mark line 1
          // so the file's opening line carries the flag.
          var start = Math.max(1, Math.min(range.start, lineCount));
          var end = Math.max(start, Math.min(range.end, lineCount));
          for (var line = start; line <= end; line++) {
            decorations.push({
              range: new window.monaco.Range(line, 1, line, 1),
              options: { isWholeLine: true, lineNumberClassName: className }
            });
          }
        });
      }

      push(data.added, 'mbeditor-gitline-added');
      push(data.modified, 'mbeditor-gitline-modified');
      push(data.deleted, 'mbeditor-gitline-deleted');

      gitLineDecorationsRef.current =
        editor.deltaDecorations(gitLineDecorationsRef.current, decorations);
    }

    function refresh() {
      var path = tab.path;
      GitService.fetchLineDiff(path).then(function (data) {
        // The tab can be switched or closed while the request is in flight.
        if (cancelled || !data || tab.path !== path) return;
        apply(data);
      }).catch(function () {
        // Not a repo, file not readable, git missing — leave the numbers plain.
        if (!cancelled) clear();
      });
    }

    refresh();

    // Publish the current refresh for the poll below, which lives in its own
    // effect so a re-render of this one cannot restart its clock.
    gitLineRefreshRef.current = refresh;

    // Immediate path for writes mbeditor made itself.
    //
    // Only when *this* file is one of the ones that changed: saving some other
    // file cannot move this file's diff against HEAD. Refreshing regardless
    // meant every open pane ran a git diff on every save anywhere in the
    // workspace, so the cost of a save scaled with how many editors were open.
    // A broadcast that names no paths still refreshes — that is the "something
    // happened, re-check everything" case (a commit, a branch switch), which
    // genuinely can change this file's diff without touching it.
    var hasSocket = typeof WebSocketService !== 'undefined' && WebSocketService.onFilesChanged;
    var onChanged = hasSocket ? function (payload) {
      if (payload && payload.paths && payload.paths.indexOf(tab.path) === -1) return;
      refresh();
    } : null;
    if (onChanged) WebSocketService.onFilesChanged(onChanged);

    return function () {
      cancelled = true;
      gitLineRefreshRef.current = null;
      if (onChanged && WebSocketService.offFilesChanged) WebSocketService.offFilesChanged(onChanged);
      clear();
    };
  }, [tab.path, tab.externalContentVersion, tab.isDiff, tab.isCombinedDiff, gitAvailable]);

  // The poll for changes made outside the editor — a terminal commit or branch
  // switch alters the diff without touching this buffer.
  //
  // Deliberately its own effect with no dependencies. Held inside the effect
  // above, the interval was cleared and recreated on every re-render of that
  // one and never survived long enough to fire, so the tint only ever updated
  // via the WebSocket — i.e. never for external changes, which is the whole
  // point of it. Reading the refresh through a ref keeps this clock running
  // across tab switches.
  useEffect(function () {
    var tick = function () {
      if (document.hidden) return;
      if (gitLineRefreshRef.current) gitLineRefreshRef.current();
    };
    var intervalId = setInterval(tick, GIT_LINE_POLL_MS);
    window.addEventListener('focus', tick);
    return function () {
      clearInterval(intervalId);
      window.removeEventListener('focus', tick);
    };
  }, []);

  // Handle Blame data fetching
  useEffect(function () {
    if (!isBlameVisible) {
      if (monacoRef.current && monacoRef.current.getModel()) {
        clearBlameZones(monacoRef.current);
        blameDecorationsRef.current = monacoRef.current.deltaDecorations(blameDecorationsRef.current, []);
      }
      return;
    }
    
    if (!blameData && !isBlameLoading) {
      setIsBlameLoading(true);
      GitService.fetchBlame(tab.path).then(function(data) {
        var lines = data && Array.isArray(data.lines) ? data.lines : [];
        setBlameData(lines);
        if (lines.length === 0) {
          EditorStore.setStatus('No blame data available for this file', 'warning');
        } else {
          EditorStore.setStatus('Loaded blame for ' + lines.length + ' lines', 'info');
        }
        setIsBlameLoading(false);
      }).catch(function(err) {
        var status = err.response && err.response.status;
        var msg = status === 404
          ? "File is not tracked by git"
          : "Failed to load blame: " + ((err.response && err.response.data && err.response.data.error) || err.message);
        EditorStore.setStatus(msg, "error");
        setBlameData([]);
        setIsBlameLoading(false);
      });
    }
  }, [isBlameVisible, tab.path, blameData, isBlameLoading]);

  // Inline route hints for controllers.
  //
  // Every `def` in a controller gets the verb and path that reach it drawn after
  // the line, and a public action nothing routes to is called out — the question
  // "is this actually reachable?" otherwise means reading config/routes.rb and
  // mentally expanding `resources`. Routes come from the host app's own route
  // set, which is the only thing that knows how those expand.
  //
  // Decorations, not view zones: a hint belongs on the line, and a zone would
  // push the code around every time a file was opened.
  //
  // Redrawn whenever the text changes, not only when the file is opened. A
  // decoration is a zero-width range pinned at the end of the `def` line, and
  // Monaco keeps that position through an edit rather than re-deriving it — so
  // replacing a method (a paste over the selection is the usual way) left the
  // hint at a column that now falls in the middle of whatever text took its
  // place, rendering as `def sho  GET /orders/:idw`. Nothing recomputed it,
  // so saving did not clear it either; it survived until the file was
  // reopened. The route data itself only depends on the route set, so an edit
  // redraws from the cached response without asking the server again.
  useEffect(function () {
    var editor = monacoRef.current;
    if (!editor || !window.monaco) return;

    var clear = function () {
      if (!routeDecorationsRef.current.length) return;
      routeDecorationsRef.current = editor.deltaDecorations(routeDecorationsRef.current, []);
    };

    if (editorPrefs.routeHints === false ||
        !tab.path || !/^app\/controllers\/.+_controller\.rb$/.test(tab.path)) {
      clear();
      return;
    }

    var cancelled = false;
    var redrawTimer = null;

    var draw = function (actions) {
      if (cancelled) return;
      var model = editor.getModel();
      if (!model || model.isDisposed()) return;

      var decorations = [];
      var text = model.getValue().split('\n');
      // Only methods above the first `private`/`protected` are candidates for a
      // route; flagging a helper below it as unrouted would be noise.
      var visibilityEnded = false;

      text.forEach(function (line, i) {
        if (/^\s*(private|protected)\s*$/.test(line)) { visibilityEnded = true; return; }
        var m = line.match(/^\s*def\s+(?:self\.)?([a-zA-Z_][a-zA-Z0-9_]*[?!=]?)/);
        if (!m) return;

        var name = m[1];
        var routes = actions[name];
        var lineNo = i + 1;
        var col = line.length + 1;

        if (routes && routes.length) {
          var label = routes.map(function (r) { return r.verb + ' ' + r.path; }).join('  ·  ');
          decorations.push({
            range: new window.monaco.Range(lineNo, col, lineNo, col),
            options: {
              after: { content: '  ' + label, inlineClassName: 'mbeditor-route-hint' },
              hoverMessage: routes.map(function (r) {
                return { value: '`' + r.verb + ' ' + r.path + '`' + (r.name ? ' — `' + r.name + '_path`' : '') };
              }),
              showIfCollapsed: true
            }
          });
        } else if (!visibilityEnded && !/[?!=]$/.test(name) && name !== 'initialize') {
          decorations.push({
            range: new window.monaco.Range(lineNo, col, lineNo, col),
            options: {
              after: { content: '  no route', inlineClassName: 'mbeditor-route-hint-none' },
              hoverMessage: [{ value: 'No route in this application dispatches to this action.' }],
              showIfCollapsed: true
            }
          });
        }
      });

      routeDecorationsRef.current = editor.deltaDecorations(routeDecorationsRef.current, decorations);
    };

    var contentSub = null;
    FileService.getRoutes(tab.path).then(function (data) {
      if (cancelled) return;
      var actions = (data && data.actions) || {};
      draw(actions);

      // Debounced: a redraw per keystroke would rebuild every decoration in
      // the file for an edit that usually cannot have moved one.
      var model = editor.getModel();
      if (!model || !model.onDidChangeContent) return;
      contentSub = model.onDidChangeContent(function () {
        clearTimeout(redrawTimer);
        redrawTimer = setTimeout(function () { draw(actions); }, 250);
      });
    }).catch(function () { /* hints are additive; a failure just means none */ });

    return function () {
      cancelled = true;
      clearTimeout(redrawTimer);
      if (contentSub) contentSub.dispose();
      clear();
    };
  }, [tab.path, tab.externalContentVersion, monacoReady, editorPrefs.routeHints]);

  // Blame and test view zones are anchored to line numbers, so they only need
  // rebuilding once an edit has settled. Both effects used to list tab.content
  // directly, which tore down and re-created every zone in the file on every
  // keystroke. This ticks 250 ms after the last change instead — the same
  // treatment the route-hint redraw above already gets.
  var _useStateZT = useState(0);
  var zoneTick = _useStateZT[0];
  var setZoneTick = _useStateZT[1];
  useEffect(function () {
    var timer = setTimeout(function () {
      setZoneTick(function (n) { return n + 1; });
    }, 250);
    return function () { clearTimeout(timer); };
  }, [tab.content]);

  // Render Blame block headers (author + summary) above contiguous commit regions.
  useEffect(function () {
    if (!monacoRef.current || !window.monaco || !isBlameVisible || !blameData) return;

    var editor = monacoRef.current;
    var model = editor.getModel();
    var lineCount = model ? model.getLineCount() : 0;

    try {
      // Clear previous render before rebuilding.
      clearBlameZones(editor);
      blameDecorationsRef.current = editor.deltaDecorations(blameDecorationsRef.current, []);

      var normalized = blameData.map(function(lineData) {
        var ln = Number(lineData && lineData.line);
        if (!model || !ln || ln < 1 || ln > lineCount) return null;

        var sha = lineData && lineData.sha || '';
        var author = lineData && lineData.author || 'Unknown';
        var summary = lineData && lineData.summary || 'No commit message';
        var date = lineData && lineData.date || null;
        var isUncommitted = sha.substring(0, 8) === '00000000';

        return {
          line: ln,
          sha: sha,
          author: isUncommitted ? 'Not Committed' : author,
          summary: summary,
          date: date,
          isUncommitted: isUncommitted
        };
      }).filter(Boolean);

      normalized.sort(function(a, b) { return a.line - b.line; });

      var blocks = [];
      normalized.forEach(function(item) {
        var current = blocks.length > 0 ? blocks[blocks.length - 1] : null;
        if (!current || current.sha !== item.sha || item.line !== current.endLine + 1) {
          blocks.push({
            sha: item.sha,
            author: item.author,
            summary: item.summary,
            date: item.date,
            isUncommitted: item.isUncommitted,
            startLine: item.line,
            endLine: item.line
          });
          return;
        }
        current.endLine = item.line;
      });

      var zoneIds = [];
      editor.changeViewZones(function(accessor) {
        blocks.forEach(function(block) {
          var header = document.createElement('div');
          header.className = block.isUncommitted
            ? 'ide-blame-block-header ide-blame-block-header-uncommitted'
            : 'ide-blame-block-header';
          var dateStr = '';
          if (!block.isUncommitted && block.date) {
            try {
              var d = new Date(block.date);
              dateStr = ' · ' + d.toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' }) + ', ' + d.toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' });
            } catch (e) { /* ignore */ }
          }
          header.textContent = block.author + dateStr + ' - ' + block.summary;

          var zoneId = accessor.addZone({
            afterLineNumber: block.startLine > 1 ? block.startLine - 1 : 0,
            heightInLines: 1,
            domNode: header,
            suppressMouseDown: true
          });
          zoneIds.push(zoneId);
        });
      });
      blameZoneIdsRef.current = zoneIds;
    } catch (err) {
      var message = err && err.message ? err.message : 'Unknown decoration error';
      EditorStore.setStatus('Failed to render blame annotations: ' + message, 'error');
      clearBlameZones(editor);
      blameDecorationsRef.current = editor.deltaDecorations(blameDecorationsRef.current, []);
    }

  // zoneTick, not tab.content: the zones follow the content, 250 ms behind it.
  }, [blameData, isBlameVisible, tab.id, zoneTick]);

  // Check whether the current tab is the source file for the test that was run.
  // e.g. testPanelFile = "test/controllers/theme_controller_test.rb"
  //      tab.path      = "app/controllers/theme_controller.rb"
  var isSourceForTest = function(tabPath, testFilePath) {
    if (!tabPath || !testFilePath) return false;
    var norm = function(p) { return p.replace(/^\/+/, ''); };
    // Direct match (viewing the test file itself)
    if (norm(tabPath) === norm(testFilePath)) return true;
    // Derive the expected source path from the test file path
    var derived = norm(testFilePath)
      .replace(/^test\//, '').replace(/^spec\//, '')
      .replace(/_test\.rb$/, '.rb').replace(/_spec\.rb$/, '.rb');
    var src = norm(tabPath).replace(/^app\//, '');
    return src === derived;
  };

  // Map a test method name to the best-matching line in the source file.
  // Extracts keywords from the test name and scores each source line.
  var mapTestToSourceLine = function(testName, sourceContent) {
    var name = (testName || '').replace(/^test_/, '').replace(/^(it |should )/, '');
    var tokens = name.split('_').filter(function(t) { return t.length > 1; });
    if (tokens.length === 0) return 1;

    var lines = sourceContent.split('\n');
    var bestLine = 1;
    var bestScore = 0;

    lines.forEach(function(line, idx) {
      var lineNum = idx + 1;
      var lower = line.toLowerCase();
      var score = 0;
      tokens.forEach(function(tok) {
        if (lower.indexOf(tok.toLowerCase()) !== -1) score++;
      });
      // Prefer def/attr/constant lines
      if (score > 0 && (/\bdef\b/.test(lower) || /\battr_/.test(lower) || /^  [A-Z]/.test(line))) {
        score += 0.5;
      }
      if (score > bestScore) { bestScore = score; bestLine = lineNum; }
    });

    return bestLine;
  };

  // Render test result annotations above source lines (same pattern as blame zones).
  useEffect(function () {
    if (!monacoRef.current || !window.monaco) return;

    var editor = monacoRef.current;
    var model = editor.getModel();
    var lineCount = model ? model.getLineCount() : 0;

    // Which test file a result entry belongs to. A whole-suite run spans many
    // of them and stamps each entry with its own `file`, so there is no single
    // testPanelFile to gate on; a per-file run leaves `file` unset on the
    // passing entries and testPanelFile is the answer for those.
    var testFileFor = function (t) { return (t && t.file) || testPanelFile; };
    var relevantTests = ((testResult && testResult.tests) || []).filter(function (t) {
      var file = testFileFor(t);
      return file && tab.path && isSourceForTest(tab.path, file);
    });

    if (!testResult || !testInlineVisible || relevantTests.length === 0) {
      clearTestZones(editor);
      testDecorationIdsRef.current = editor.deltaDecorations(testDecorationIdsRef.current, []);
      return;
    }

    try {
      clearTestZones(editor);
      testDecorationIdsRef.current = editor.deltaDecorations(testDecorationIdsRef.current, []);

      var normPath = function(p) { return p ? p.replace(/^\/+/, '') : ''; };

      var testsWithStatus = relevantTests.filter(function (t) {
        return t.status === 'pass' || t.status === 'fail' || t.status === 'error';
      });

      if (testsWithStatus.length === 0) return;

      // Determine line number for each test
      var sourceContent = tab.content || '';
      var mapped = testsWithStatus.map(function(t) {
        // Per entry, not per panel: in a suite run this tab is the test file
        // for some entries and the source counterpart for others.
        var viewingTestFile = normPath(tab.path) === normPath(testFileFor(t));
        var line;
        if (viewingTestFile && t.line && t.line >= 1 && t.line <= lineCount) {
          line = t.line;
        } else {
          line = mapTestToSourceLine(t.name, sourceContent);
        }
        return { name: t.name, status: t.status, message: t.message, line: line };
      });

      // Sort by line so zones appear in order
      mapped.sort(function(a, b) { return a.line - b.line; });

      var zoneIds = [];
      var decorations = [];

      editor.changeViewZones(function(accessor) {
        mapped.forEach(function(t) {
          if (t.line < 1 || t.line > lineCount) return;

          var isPassing = t.status === 'pass';
          var icon = isPassing ? '\u2713' : '\u2717';
          var label = icon + '  ' + (t.name || 'Test');
          if (!isPassing && t.message) {
            label += ' \u2014 ' + t.message.split('\n')[0];
          }

          var header = document.createElement('div');
          header.className = isPassing
            ? 'ide-test-zone-header ide-test-zone-pass'
            : 'ide-test-zone-header ide-test-zone-fail';
          header.textContent = label;

          var zoneId = accessor.addZone({
            afterLineNumber: t.line > 1 ? t.line - 1 : 0,
            heightInLines: 1,
            domNode: header,
            suppressMouseDown: true
          });
          zoneIds.push(zoneId);

          decorations.push({
            range: new window.monaco.Range(t.line, 1, t.line, 1),
            options: {
              isWholeLine: true,
              className: isPassing ? 'ide-test-line-pass' : 'ide-test-line-fail',
              stickiness: 1
            }
          });
        });
      });

      testZoneIdsRef.current = zoneIds;
      testDecorationIdsRef.current = editor.deltaDecorations(testDecorationIdsRef.current, decorations);
    } catch (err) {
      clearTestZones(editor);
      testDecorationIdsRef.current = editor.deltaDecorations(testDecorationIdsRef.current, []);
    }

  // zoneTick, not tab.content — see the blame effect. The effect still reads
  // tab.content for mapTestToSourceLine; the tick only decides when it re-runs.
  }, [testResult, testInlineVisible, testPanelFile, tab.id, tab.path, zoneTick]);

  var sourceTab = tab.isPreview ? findTabByPath(tab.previewFor) : null;
  var markdownContent = tab.isPreview ? sourceTab && sourceTab.content || tab.content || '' : tab.content || '';

  var sourcePath = tab.isPreview ? tab.previewFor || tab.path : tab.path;
  var parts = sourcePath.split('.');
  var ext = parts.length > 1 ? parts.pop().toLowerCase() : '';
  var isImage = tab.isImage || IMAGE_EXTENSIONS.includes(ext);
  var isMarkdown = ['md', 'markdown'].includes(ext);
  var fileBaseName = (tab.path || '').split('/').pop().toLowerCase();
  var isRubyFile = ext === 'rb' || ext === 'ruby' || ext === 'gemspec' || ext === 'rake' ||
    fileBaseName === 'gemfile' || fileBaseName === 'gemfile.lock' || fileBaseName === 'rakefile';
  var isJsFile = ['js', 'jsx', 'mjs', 'cjs', 'ts', 'tsx'].indexOf(ext) !== -1;
  var hasOutline = isRubyFile || isJsFile;
  var isTestOutline = false;
  try {
    isTestOutline = isRubyFile && window.RubyOutline &&
      typeof window.RubyOutline.isTestPath === 'function' && window.RubyOutline.isTestPath(tab.path);
  } catch (err) {
    isTestOutline = false;
  }

  useEffect(function () {
    if (isMarkdown && window.marked) {
      (function () {
        var renderer = new window.marked.Renderer();
        // escapeHtml and safeHref are defined once in ChangelogView.js — the
        // href allow-list guards both markdown surfaces and must not fork.
        var escapeHtml = window.mbeditorEscapeHtml;
        var safeHref = window.mbeditorSafeHref;
        renderer.html = function (token) {
          return '<pre>' + escapeHtml(typeof token === 'object' ? token.text : token) + '</pre>';
        };
        var _origLink = renderer.link.bind(renderer);
        var _origImage = renderer.image.bind(renderer);
        // marked 10 calls these positionally — `.link(href, title, text)`, see
        // the vendored bundle. An earlier version took a token object, and
        // against the real signature the object branch never ran: safeHref was
        // dead, so javascript: hrefs passed through, and dropping title/text
        // rendered every link as "undefined".
        renderer.link = function(href, title, text) {
          return _origLink(safeHref(href), title, text);
        };
        renderer.image = function(href, title, text) {
          return _origImage(safeHref(href), title, text);
        };
        // marked 10 dropped heading ids, so every in-document `[x](#anchor)`
        // link pointed at nothing. Slugs follow GitHub's: strip markup, lower,
        // drop punctuation, spaces to hyphens, `-1`/`-2` for repeats.
        var slugSeen = {};
        renderer.heading = function (text, level) {
          var slug = String(text)
            .replace(/<[^>]+>/g, '')
            .replace(/&[#\w]+;/g, '')
            .trim().toLowerCase()
            .replace(/[^\w\- ]+/g, '')
            .replace(/\s/g, '-');
          slugSeen[slug] = (slugSeen[slug] || 0) + 1;
          if (slugSeen[slug] > 1) slug += '-' + (slugSeen[slug] - 1);
          return '<h' + level + ' id="' + slug + '">' + text + '</h' + level + '>\n';
        };
        setMarkup(window.marked.parse(markdownContent, { renderer: renderer }));
      })();
    }
  }, [markdownContent, isMarkdown]);

  // Preview -> source scroll sync. The source editor instance (a different
  // EditorPanel, possibly a different pane) is published on the shared model
  // entry by the editor-creation effect above; scrollSyncing on that same
  // entry is the shared flag that stops the two directions ping-ponging.
  useEffect(function () {
    if (!tab.isPreview || !isMarkdown) return;
    var el = previewScrollRef.current;
    if (!el) return;
    function onScroll() {
      var modelEntry = window.__mbeditorModels && window.__mbeditorModels[sourcePath];
      var editor = modelEntry && modelEntry.editor;
      if (!editor || (modelEntry && modelEntry.scrollSyncing)) return;
      var max = el.scrollHeight - el.clientHeight;
      if (max <= 0) return;
      var fraction = el.scrollTop / max;
      var scrollHeight = editor.getScrollHeight() - editor.getLayoutInfo().height;
      if (scrollHeight <= 0) return;
      modelEntry.scrollSyncing = true;
      editor.setScrollTop(fraction * scrollHeight);
      modelEntry.scrollSyncing = false;
    }
    el.addEventListener('scroll', onScroll);
    return function () { el.removeEventListener('scroll', onScroll); };
  }, [tab.isPreview, isMarkdown, sourcePath]);

  // Large-file performance tuning. Above this many lines, scroll- and edit-time
  // work from these features (minimap canvas repaint on every scroll,
  // sticky-scroll scope recompute, folding-range and bracket-pair recomputation,
  // occurrence highlighting, whole-document suggestion scans) dominates and makes
  // the editor feel sluggish. Disabling them for big files keeps scrolling and
  // typing responsive. This only ever downgrades — it never turns a feature on —
  // so it cannot override a lighter user preference.
  function applyLargeFileTuning(editor, model) {
    if (!editor || !model) return;
    if (model.getLineCount() < 2500) return;
    editor.updateOptions({
      minimap: { enabled: false },
      stickyScroll: { enabled: false },
      bracketPairColorization: { enabled: false },
      folding: false,
      occurrencesHighlight: 'off',
      wordBasedSuggestions: 'off'
    });
  }

  // Parse the current Monaco buffer so unsaved Ruby test declarations appear too.
  function parseRubyOutline(model, path) {
    var lineCount = model.getLineCount();
    var lines = [];
    for (var i = 1; i <= lineCount; i++) {
      lines.push(model.getLineContent(i));
    }
    return window.RubyOutline.parse(lines, { path: path });
  }

  // The JS/TS outline comes from the TypeScript worker rather than a lexer of
  // our own, which makes it async — the worker is where the parse already
  // lives, and it tracks the live buffer, so unsaved edits are included.
  function loadJsOutline(model) {
    var ts = window.monaco && window.monaco.typescript;
    if (!ts || !window.JsOutline) return Promise.reject(new Error('outline unavailable'));

    var workerFor = model.getLanguageId() === 'typescript' ? ts.getTypeScriptWorker : ts.getJavaScriptWorker;
    return workerFor().then(function (getWorker) {
      return getWorker(model.uri);
    }).then(function (client) {
      return client.getNavigationTree(model.uri.toString());
    }).then(function (tree) {
      return window.JsOutline.fromNavigationTree(tree, {
        lineAt: function (offset) { return model.getPositionAt(offset).lineNumber; },
        textAt: function (offset, length) {
          var start = model.getPositionAt(offset);
          var end = model.getPositionAt(offset + length);
          return model.getValueInRange({
            startLineNumber: start.lineNumber, startColumn: start.column,
            endLineNumber: end.lineNumber, endColumn: end.column
          });
        }
      });
    });
  }

  if (tab.fileNotFound) {
    return React.createElement(
      'div',
      { className: 'monaco-container file-not-found-overlay' },
      React.createElement('i', { className: 'codicon codicon-error file-not-found-icon' }),
      React.createElement('p', { className: 'file-not-found-title' }, 'File not available on this branch'),
      React.createElement('p', { className: 'file-not-found-path' }, tab.path)
    );
  }

  if (tab.isDiff) {
    return React.createElement(window.DiffViewer || DiffViewer, {
      path: tab.repoPath || tab.path,
      original: tab.diffOriginal || "",
      modified: tab.diffModified || "",
      editorPrefs: editorPrefs
    });
  }

  if (tab.isCombinedDiff) {
    return React.createElement(window.CombinedDiffViewer, {
      diffText: tab.combinedDiffText || '',
      label: tab.combinedDiffLabel || 'All Changes',
      isLoading: !tab.combinedDiffText && !tab.combinedDiffLoaded
    });
  }

  if (isImage) {
    return React.createElement(
      'div',
      { className: 'monaco-container', style: { display: 'flex', alignItems: 'center', justifyContent: 'center', background: '#1e1e1e' } },
      React.createElement('img', { src: window.mbeditorBasePath() + '/raw?path=' + encodeURIComponent(tab.path), style: { maxWidth: '90%', maxHeight: '90%', objectFit: 'contain' }, alt: tab.name })
    );
  }

  if (tab.isPreview && isMarkdown) {
    return React.createElement('div', {
      className: 'markdown-preview markdown-preview-full',
      ref: previewScrollRef,
      'data-preview-for': sourcePath,
      dangerouslySetInnerHTML: { __html: markup }
    });
  }

  // Helper: shorten long paths by showing the last 2 segments with a leading ellipsis
  function shortPath(path) {
    if (!path) return '';
    var parts = path.split('/');
    if (parts.length <= 3) return path;
    return '\u2026/' + parts.slice(-2).join('/');
  }

  // Breadcrumb: shortPath()'s segments, chevron-separated, the final one an
  // icon + filename in the normal text colour, everything before it muted \u2014
  // VS Code's editor breadcrumb. Look only; not a navigation control.
  function renderBreadcrumb(path) {
    var segments = shortPath(path).split('/');
    var last = segments.length - 1;
    var nodes = [];
    segments.forEach(function (seg, i) {
      if (i > 0) {
        nodes.push(React.createElement('i', {
          key: 'sep-' + i,
          className: 'codicon codicon-chevron-right ide-breadcrumb-sep',
          'aria-hidden': 'true'
        }));
      }
      if (i === last) {
        nodes.push(React.createElement(
          'span',
          { key: 'seg-' + i, className: 'ide-breadcrumb-file' },
          React.createElement('i', {
            className: (window.getFileIcon ? window.getFileIcon(path) : 'codicon codicon-file-code') + ' ide-breadcrumb-file-icon',
            'aria-hidden': 'true'
          }),
          seg
        ));
      } else {
        nodes.push(React.createElement('span', { key: 'seg-' + i, className: 'ide-breadcrumb-dir' }, seg));
      }
    });
    return nodes;
  }

  // While Monaco is still loading, show a lightweight skeleton so the UI is
  // visible immediately without calling monaco.editor.create() too early.
  if (!monacoReady) {
    return React.createElement(
      'div',
      { className: 'monaco-container monaco-loading-skeleton', style: { display: 'flex', alignItems: 'center', justifyContent: 'center', height: '100%', color: '#888', fontSize: '13px' } },
      'Loading editor…'
    );
  }

  function resolveConflict(blockIndex, resolution) {
    var editor = monacoRef.current;
    if (!editor || !window.monaco) return;
    var blocks = conflictBlocksRef.current;
    if (blockIndex < 0 || blockIndex >= blocks.length) return;
    var block = blocks[blockIndex];
    var model = editor.getModel();
    if (!model) return;

    var resolvedContent;
    if (resolution === 'head') {
      resolvedContent = block.headContent;
    } else if (resolution === 'incoming') {
      resolvedContent = block.incomingContent;
    } else {
      resolvedContent = block.headContent +
        (block.headContent && block.incomingContent ? '\n' : '') +
        block.incomingContent;
    }

    editor.pushUndoStop();
    editor.executeEdits('conflict-resolve', [{
      range: new window.monaco.Range(
        block.startLine + 1, 1,
        block.endLine + 1,
        model.getLineMaxColumn(block.endLine + 1)
      ),
      text: resolvedContent
    }]);
    editor.pushUndoStop();

    var newContent = editor.getValue();
    EditorStore.setState({
      panes: EditorStore.getState().panes.map(function (p) {
        return Object.assign({}, p, {
          tabs: p.tabs.map(function (t) {
            if (t.path !== tab.path) return t;
            return Object.assign({}, t, {
              content: newContent,
              dirty: true,
              externalContentVersion: (t.externalContentVersion || 0) + 1
            });
          })
        });
      })
    });

    var remaining = conflictBlocksRef.current.length - 1;
    currentConflictIndexRef.current = Math.min(currentConflictIndexRef.current, Math.max(0, remaining - 1));
  }

  // Always render the same wrapper structure so the editorRef div is never
  // unmounted when gitAvailable changes (e.g. loaded async after workspace
  // call returns). The toolbar is conditionally included inside the wrapper.
  return React.createElement(
    'div',
    { className: 'ide-editor-wrapper', style: { position: 'relative', display: 'flex', flexDirection: 'column', height: '100%' } },
    tab.loading && React.createElement(
      'div',
      { className: 'editor-loading-overlay' },
      React.createElement('div', { className: 'editor-loading-spinner' })
    ),
    tab.path && React.createElement(
      'div',
      { className: 'ide-editor-toolbar' },
      React.createElement(
        'span',
        { className: 'ide-editor-file-location', title: tab.path },
        renderBreadcrumb(tab.path)
      ),
      gitAvailable && tab.path && React.createElement(
        'button',
        {
          className: 'ide-icon-btn',
          onClick: function() { if (onShowHistory) onShowHistory(tab.path); },
          title: 'File History'
        },
        React.createElement('i', { className: 'codicon codicon-history', style: { marginRight: editorPrefs.toolbarLabels ? '5px' : 0, flexShrink: 0 } }),
        editorPrefs.toolbarLabels && React.createElement('span', { className: 'ide-toolbar-label' }, 'History')
      ),
      hasOutline && React.createElement(
        'button',
        {
          ref: methodsBtnRef,
          className: 'ide-icon-btn' + (methodsOpen ? ' active' : ''),
          onClick: function() {
            // Bump first: a click that closes the dropdown must also cancel an
            // outline request still in flight from the click that opened it.
            var requestId = ++methodsRequestRef.current;
            if (methodsOpen) {
              setMethodsOpen(false);
              return;
            }

            var model = monacoRef.current && monacoRef.current.getModel();

            function openWith(entries, truncated, unavailable) {
              setMethodsList(entries);
              setMethodsTruncated(truncated);
              setMethodsUnavailable(unavailable);
              if (methodsBtnRef.current) {
                var rect = methodsBtnRef.current.getBoundingClientRect();
                setMethodsDropdownPos({ top: rect.bottom + 4, right: window.innerWidth - rect.right });
              }
              setMethodsOpen(true);
            }

            if (isJsFile) {
              // The worker has already parsed the open buffer for diagnostics,
              // so this resolves in a few ms — opening only once it answers
              // avoids flashing "No methods found" on the way.
              (model ? loadJsOutline(model) : Promise.resolve({ entries: [], truncated: false }))
                .then(function (result) {
                  if (methodsRequestRef.current !== requestId) return;
                  openWith(result.entries || [], !!result.truncated, false);
                })
                .catch(function () {
                  if (methodsRequestRef.current !== requestId) return;
                  openWith([], false, true);
                });
              return;
            }

            try {
              var result = model ? parseRubyOutline(model, tab.path) : { entries: [], truncated: false };
              openWith(result.entries || [], !!result.truncated, false);
            } catch (err) {
              openWith([], false, true);
            }
          },
          title: isTestOutline ? 'Jump to Outline' : 'Jump to Method'
        },
        React.createElement('i', { className: 'codicon codicon-list-unordered', style: { marginRight: editorPrefs.toolbarLabels ? '5px' : 0, flexShrink: 0 } }),
        editorPrefs.toolbarLabels && React.createElement('span', { className: 'ide-toolbar-label' }, isTestOutline ? 'Outline' : 'Methods')
      ),
      gitAvailable && React.createElement(
        'button',
        {
          className: 'ide-icon-btn ' + (isBlameVisible ? 'active' : ''),
          onClick: function() { setIsBlameVisible(function(prev) { return !prev; }); },
          title: 'Toggle Git Blame'
        },
        React.createElement('i', { className: 'codicon codicon-person', style: { marginRight: editorPrefs.toolbarLabels ? '5px' : 0, flexShrink: 0 } }),
        editorPrefs.toolbarLabels && React.createElement('span', { className: 'ide-toolbar-label' }, isBlameLoading ? 'Loading...' : 'Blame')
      ),
    ),
    conflictCount > 0 && React.createElement(
      'div', { className: 'mb-conflict-banner' },
      React.createElement(
        'span', { className: 'mb-conflict-count' },
        React.createElement('i', { className: 'codicon codicon-git-merge' }),
        ' ',
        conflictCount,
        ' merge conflict',
        conflictCount !== 1 ? 's' : ''
      ),
      React.createElement(
        'div', { className: 'mb-conflict-nav' },
        React.createElement('button', {
          className: 'mb-btn mb-btn-sm',
          title: 'Previous conflict',
          onClick: function () {
            var idx = Math.max(0, currentConflictIndexRef.current - 1);
            currentConflictIndexRef.current = idx;
            var b = conflictBlocksRef.current[idx];
            if (b && monacoRef.current) {
              monacoRef.current.revealLineInCenter(b.startLine + 1);
              monacoRef.current.setPosition({ lineNumber: b.startLine + 1, column: 1 });
            }
          }
        }, '↑ Prev'),
        React.createElement('button', {
          className: 'mb-btn mb-btn-sm',
          title: 'Next conflict',
          onClick: function () {
            var blocks = conflictBlocksRef.current;
            var idx = Math.min(blocks.length - 1, currentConflictIndexRef.current + 1);
            currentConflictIndexRef.current = idx;
            var b = blocks[idx];
            if (b && monacoRef.current) {
              monacoRef.current.revealLineInCenter(b.startLine + 1);
              monacoRef.current.setPosition({ lineNumber: b.startLine + 1, column: 1 });
            }
          }
        }, '↓ Next')
      ),
      React.createElement(
        'div', { className: 'mb-conflict-actions' },
        React.createElement('button', {
          className: 'mb-btn mb-btn-sm mb-btn-success',
          title: 'Accept current (HEAD) — keep your local changes',
          onClick: function () { resolveConflict(currentConflictIndexRef.current, 'head'); }
        }, 'Accept Current'),
        React.createElement('button', {
          className: 'mb-btn mb-btn-sm mb-btn-incoming',
          title: 'Accept incoming — take the changes being merged in',
          onClick: function () { resolveConflict(currentConflictIndexRef.current, 'incoming'); }
        }, 'Accept Incoming'),
        React.createElement('button', {
          className: 'mb-btn mb-btn-sm',
          title: 'Accept both — keep current above incoming',
          onClick: function () { resolveConflict(currentConflictIndexRef.current, 'both'); }
        }, 'Accept Both')
      )
    ),
    tab.truncated && React.createElement(
      'div',
      {
        className: 'ide-pagination-bar',
        style: {
          display: 'flex',
          alignItems: 'center',
          gap: '8px',
          padding: '4px 10px',
          background: 'var(--ide-toolbar-bg, #252526)',
          borderBottom: '1px solid var(--ide-border, #3e3e3e)',
          fontSize: '12px',
          color: 'var(--ide-toolbar-fg, #ccc)',
          flexShrink: 0,
          userSelect: 'none'
        }
      },
      React.createElement(
        'button',
        {
          className: 'ide-icon-btn',
          style: { padding: '2px 8px', fontSize: '12px' },
          disabled: pageStartLine === 0,
          onClick: function() {
            var newStart = Math.max(0, pageStartLine - 500);
            FileService.getFileChunk(tab.path, newStart, 500).then(function(data) {
              var sl = data.start_line || 0;
              var lc = data.line_count || 0;
              var tl = data.total_lines || pageTotalLines;
              var tb = data.total_bytes || pageTotalBytes;
              setPageStartLine(sl);
              setPageLineCount(lc);
              setPageTotalLines(tl);
              setPageTotalBytes(tb);
              if (monacoRef.current) {
                monacoRef.current.setValue(data.content || '');
                var _paginatedEntry = window.__mbeditorModels && window.__mbeditorModels[tab.path];
                if (_paginatedEntry) {
                  var _newBase = monacoRef.current.getModel().getAlternativeVersionId();
                  aviBaseRef.current = _newBase;
                  aviMaxRef.current  = _newBase;
                  _paginatedEntry.cleanVersionId = _newBase;
                  _paginatedEntry.aviBase = _newBase;
                  _paginatedEntry.aviMax  = _newBase;
                }
                EditorStore.setState({ canUndo: false, canRedo: false });
                monacoRef.current.updateOptions({ readOnly: true });
              }
            }).catch(function(err) {
              EditorStore.setStatus('Failed to load page: ' + (err && err.message || 'Unknown error'), 'error');
            });
          }
        },
        '← Prev'
      ),
      React.createElement(
        'span',
        { style: { flex: 1, textAlign: 'center' } },
        'Lines ' + (pageStartLine + 1) + '–' + (pageStartLine + pageLineCount) + ' of ' + pageTotalLines + ' (' + formatSize(pageTotalBytes) + ')'
      ),
      React.createElement(
        'button',
        {
          className: 'ide-icon-btn',
          style: { padding: '2px 8px', fontSize: '12px' },
          disabled: pageStartLine + pageLineCount >= pageTotalLines,
          onClick: function() {
            var newStart = pageStartLine + pageLineCount;
            FileService.getFileChunk(tab.path, newStart, 500).then(function(data) {
              var sl = data.start_line || 0;
              var lc = data.line_count || 0;
              var tl = data.total_lines || pageTotalLines;
              var tb = data.total_bytes || pageTotalBytes;
              setPageStartLine(sl);
              setPageLineCount(lc);
              setPageTotalLines(tl);
              setPageTotalBytes(tb);
              if (monacoRef.current) {
                monacoRef.current.setValue(data.content || '');
                var _paginatedEntry = window.__mbeditorModels && window.__mbeditorModels[tab.path];
                if (_paginatedEntry) {
                  var _newBase = monacoRef.current.getModel().getAlternativeVersionId();
                  aviBaseRef.current = _newBase;
                  aviMaxRef.current  = _newBase;
                  _paginatedEntry.cleanVersionId = _newBase;
                  _paginatedEntry.aviBase = _newBase;
                  _paginatedEntry.aviMax  = _newBase;
                }
                EditorStore.setState({ canUndo: false, canRedo: false });
                monacoRef.current.updateOptions({ readOnly: true });
              }
            }).catch(function(err) {
              EditorStore.setStatus('Failed to load page: ' + (err && err.message || 'Unknown error'), 'error');
            });
          }
        },
        'Next →'
      )
    ),
    React.createElement('div', { ref: editorRef, className: 'monaco-container', style: { flex: 1, minHeight: 0 } }),
    // A popover in the top layer, so it positions against the viewport even
    // under the glass chrome, whose centre column has a backdrop-filter that
    // otherwise becomes the containing block for position:fixed (this used to
    // need a portal to body). Outside clicks and Esc close it (onDismiss); the
    // button is its source, so clicking the button toggles instead.
    methodsOpen && methodsDropdownPos && React.createElement(
      window.Popover,
      {
        className: 'ide-methods-dropdown',
        source: methodsBtnRef.current,
        style: { position: 'fixed', top: methodsDropdownPos.top + 'px', right: methodsDropdownPos.right + 'px', left: 'auto' },
        onDismiss: function () { setMethodsOpen(false); }
      },
      methodsUnavailable
        ? React.createElement('div', { className: 'ide-methods-dropdown-message' }, 'Outline unavailable')
        : methodsList.length === 0
          ? React.createElement('div', { className: 'ide-methods-dropdown-empty' }, isTestOutline ? 'No outline entries found' : 'No methods found')
          : (function() {
              var rows = [];
              var visibility = null;
              var visibilityStartLine = null;
              var visibilityRows = [];
              var icons = { method: 'codicon-code', suite: 'codicon-layers', test: 'codicon-beaker' };

              function activateEntry(entry) {
                setMethodsOpen(false);
                if (monacoRef.current) {
                  monacoRef.current.revealLineInCenter(entry.line);
                  monacoRef.current.setPosition({ lineNumber: entry.line, column: 1 });
                  monacoRef.current.focus();
                }
              }

              function flushVisibilityRows() {
                if (visibilityRows.length === 0) return;
                rows.push(React.createElement(
                  'div',
                  {
                    key: 'visibility-group-' + visibilityStartLine,
                    className: 'ide-methods-dropdown-visibility-group'
                  },
                  React.createElement(
                    'div',
                    { className: 'ide-methods-dropdown-visibility' },
                    visibility
                  ),
                  visibilityRows
                ));
                visibility = null;
                visibilityStartLine = null;
                visibilityRows = [];
              }

              methodsList.forEach(function(entry, entryIndex) {
                var depth = typeof entry.depth === 'number' ? entry.depth : 0;
                var row = React.createElement(
                  'button',
                  {
                    // Index-qualified: a JS class and its first member can share
                    // a line, and kind+line alone would collide.
                    key: entry.kind + '-' + entry.line + '-' + entryIndex,
                    type: 'button',
                    className: 'ide-methods-dropdown-item ide-outline-entry ide-outline-entry-' + entry.kind,
                    'data-outline-kind': entry.kind,
                    'data-outline-depth': depth,
                    'aria-label': entry.name + ', line ' + entry.line,
                    tabIndex: 0,
                    autoFocus: entryIndex === 0,
                    style: { paddingLeft: (12 + depth * 14) + 'px' },
                    onClick: function() {
                      activateEntry(entry);
                    }
                  },
                  React.createElement('span', { className: 'ide-methods-dropdown-line' }, entry.line),
                  React.createElement('i', {
                    className: 'codicon ' + (icons[entry.kind] || icons.method) + ' ide-outline-entry-icon',
                    'aria-hidden': 'true'
                  }),
                  React.createElement('span', { className: 'ide-outline-entry-name' }, entry.name)
                );

                if (entry.kind === 'method' && entry.visibility) {
                  if (visibility !== entry.visibility) {
                    flushVisibilityRows();
                    visibility = entry.visibility;
                    visibilityStartLine = entry.line;
                  }
                  visibilityRows.push(row);
                } else {
                  flushVisibilityRows();
                  rows.push(row);
                }
              });
              flushVisibilityRows();

              if (methodsTruncated) {
                rows.push(React.createElement(
                  'div',
                  { key: 'truncated', className: 'ide-methods-dropdown-message' },
                  'Results truncated at 5,000 entries'
                ));
              }
              return rows;
            })()
    ),
    React.createElement('div', { ref: vimStatusRef, className: 'vim-statusbar', style: { display: editorPrefs.vimMode ? 'flex' : 'none', height: '22px', alignItems: 'center', padding: '0 10px', fontFamily: "'JetBrains Mono', 'Fira Code', Consolas, monospace", fontSize: '12px', background: 'var(--ide-statusbar-bg, #1e1e2e)', color: 'var(--ide-statusbar-fg, #9cdcfe)', borderTop: '1px solid var(--ide-border, #3e3e3e)', flexShrink: 0, userSelect: 'none', letterSpacing: '0.02em' } })
  );
};

// All function props (onSave, onFormat, etc.) are intentionally
// excluded — their references change every parent render but don't affect editor output.
window.EditorPanel = React.memo(EditorPanel, function(prev, next) {
  return prev.tab === next.tab &&
    prev.paneId === next.paneId &&
    (prev.markers === next.markers || (prev.markers.length === 0 && next.markers.length === 0)) &&
    prev.gitAvailable === next.gitAvailable &&
    prev.testResult === next.testResult &&
    prev.testPanelFile === next.testPanelFile &&
    prev.testInlineVisible === next.testInlineVisible &&
    prev.editorPrefs === next.editorPrefs &&
    prev.monacoReady === next.monacoReady;
});
