'use strict';

// LiveSiteView — the host app in a same-origin iframe. Pick mode turns a
// clicked element into an AI panel reference: its CSS path and text, the view
// template Rails annotated around it, and the JS components that rendered it.
//
// The picker only reads the page. Its listeners run in the capture phase and
// swallow the click, and its one overlay div is removed when pick mode ends.
var LiveSiteView = (function () {
  var h = React.createElement;
  var BLOCKED = ['pointerdown', 'mousedown', 'mouseup', 'click'];

  function cssPath(el) {
    var parts = [];
    for (var n = el; n && n.nodeType === 1 && n.tagName !== 'HTML' && parts.length < 5; n = n.parentElement) {
      if (n.id) { parts.unshift('#' + n.id); break; }
      var cls = Array.prototype.slice.call(n.classList, 0, 2).map(function (c) { return '.' + c; }).join('');
      parts.unshift(n.tagName.toLowerCase() + cls);
    }
    return parts.join(' > ');
  }

  // Rails' annotate_rendered_view_with_filenames brackets each render in
  // <!-- BEGIN path --> / <!-- END path -->. The innermost one still open at
  // the element is the template that produced it.
  function templateOf(doc, el) {
    var open = [];
    var walker = doc.createTreeWalker(doc, NodeFilter.SHOW_COMMENT);
    for (var c = walker.nextNode(); c; c = walker.nextNode()) {
      if (!(c.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING)) break;
      var m = /^\s*(BEGIN|END) (\S+)\s*$/.exec(c.data);
      if (!m) continue;
      if (m[1] === 'BEGIN') open.push(m[2]);
      else if (open.lastIndexOf(m[2]) !== -1) open.length = open.lastIndexOf(m[2]);
    }
    return open[open.length - 1] || null;
  }

  // Composite components from React 18's fiber, innermost first, then the
  // react-rails mount. No __source under Sprockets, so names are all we get.
  function componentNames(el) {
    var names = [];
    var key = Object.keys(el).filter(function (k) { return k.indexOf('__reactFiber$') === 0; })[0];
    for (var f = key && el[key]; f && names.length < 5; f = f['return']) {
      var t = f.type;
      var name = t && typeof t !== 'string' && (t.displayName || t.name || (t.render && (t.render.displayName || t.render.name)));
      if (name && names.indexOf(name) === -1) names.push(name);
    }
    var mount = el.closest('[data-react-class]');
    var mountName = mount && mount.getAttribute('data-react-class');
    if (mountName && names.indexOf(mountName) === -1 && names.length < 5) names.push(mountName);
    return names;
  }

  function resolveComponents(names) {
    if (!names.length) return Promise.resolve([]);
    var asNames = names.map(function (n) { return { name: n }; });
    return axios.get(window.mbeditorBasePath() + '/component_sources', { params: { names: names } }).then(function (res) {
      return asNames.map(function (c) { return Object.assign(c, res.data[c.name] || {}); });
    }, function () { return asNames; });
  }

  // Only same-origin paths: a typed "javascript:" URL would otherwise run in
  // the editor's own origin.
  function toSrc(path) {
    var url = new URL('/' + String(path || '').trim().replace(/^\/+/, ''), window.location.origin);
    return url.pathname + url.search + url.hash;
  }

  return function LiveSiteView() {
    var _src = React.useState('/');
    var src = _src[0], setSrc = _src[1];
    var _input = React.useState('/');
    var input = _input[0], setInput = _input[1];
    var _pick = React.useState(false);
    var pick = _pick[0], setPick = _pick[1];
    var _loads = React.useState(0);
    var loads = _loads[0], setLoads = _loads[1];
    var _problem = React.useState(null);
    var problem = _problem[0], setProblem = _problem[1];
    var _noTemplates = React.useState(false);
    var noTemplates = _noTemplates[0], setNoTemplates = _noTemplates[1];
    var frameRef = React.useRef(null);

    var frameDoc = function () {
      try { return frameRef.current && frameRef.current.contentDocument; } catch (e) { return null; }
    };

    var onLoad = function () {
      var doc = frameDoc();
      if (!doc) {
        setPick(false);
        setProblem("This page can't be inspected: it refused to load in a frame (X-Frame-Options or CSP frame-ancestors) or is not on this origin.");
        return;
      }
      if (doc.location.href === 'about:blank') return;
      var loc = doc.location.pathname + doc.location.search;
      if (loc.indexOf(window.mbeditorBasePath()) === 0) {
        setProblem('That path is mbeditor itself. Enter a page of your app.');
        frameRef.current.src = 'about:blank';
        return;
      }
      setProblem(null);
      setInput(loc);
      setLoads(function (n) { return n + 1; });
    };

    React.useEffect(function () {
      var onKey = function (e) { if (e.key === 'Escape') setPick(false); };
      if (!pick) return undefined;
      window.addEventListener('keydown', onKey);
      var doc = frameDoc();
      if (!doc || !doc.body) return function () { window.removeEventListener('keydown', onKey); };

      var box = doc.createElement('div');
      box.style.cssText = 'position:fixed;pointer-events:none;z-index:2147483647;outline:2px solid #3794ff;background:rgba(55,148,255,.12);display:none';
      doc.body.appendChild(box);
      var hover = function (e) {
        var r = e.target.getBoundingClientRect();
        Object.assign(box.style, { display: 'block', top: r.top + 'px', left: r.left + 'px', width: r.width + 'px', height: r.height + 'px' });
      };
      var block = function (e) {
        e.preventDefault();
        e.stopImmediatePropagation();
        if (e.type !== 'click' || e.target === box) return;
        var el = e.target;
        var template = templateOf(doc, el);
        if (!template) setNoTemplates(true);
        resolveComponents(componentNames(el)).then(function (components) {
          var ref = { type: 'element', selector: cssPath(el), text: (el.textContent || '').replace(/\s+/g, ' ').trim().slice(0, 80) };
          if (template) ref.template = template;
          if (components.length) ref.components = components;
          window.MbeditorAiAddRef(ref);
        });
      };
      doc.addEventListener('mouseover', hover, true);
      doc.addEventListener('keydown', onKey, true);
      BLOCKED.forEach(function (t) { doc.addEventListener(t, block, true); });
      return function () {
        window.removeEventListener('keydown', onKey);
        doc.removeEventListener('mouseover', hover, true);
        doc.removeEventListener('keydown', onKey, true);
        BLOCKED.forEach(function (t) { doc.removeEventListener(t, block, true); });
        box.remove();
      };
    }, [pick, loads]);

    var go = function (e) {
      e.preventDefault();
      var next = toSrc(input);
      if (next === src && frameRef.current) frameRef.current.contentWindow.location.reload();
      else setSrc(next);
    };
    var win = function () { return frameRef.current && frameRef.current.contentWindow; };

    return h('div', { className: 'ide-model-graph ide-live-site' },
      h('form', { className: 'ide-model-graph-toolbar', onSubmit: go },
        h('button', { type: 'button', className: 'ide-model-graph-btn', title: 'Back', onClick: function () { win().history.back(); } },
          h('i', { className: 'codicon codicon-arrow-left' })),
        h('button', { type: 'button', className: 'ide-model-graph-btn', title: 'Reload', onClick: function () { win().location.reload(); } },
          h('i', { className: 'codicon codicon-redo' })),
        h('input', { className: 'ide-model-graph-search ide-live-site-path', type: 'text', value: input, 'aria-label': 'Path',
          onChange: function (e) { setInput(e.target.value); } }),
        h('button', { type: 'button', className: 'ide-model-graph-btn', 'aria-pressed': pick, disabled: !!problem,
          title: 'Pick an element to reference in the AI panel (Esc to stop)', onClick: function () { setPick(!pick); } },
          h('i', { className: 'codicon codicon-target' }), ' Pick'),
        problem
          ? h('span', { className: 'ide-model-graph-warn' }, problem)
          : noTemplates && h('span', { className: 'ide-model-graph-hint' }, 'Set config.annotate_views = true in the mbeditor initializer to see which template an element came from.')),
      h('iframe', { ref: frameRef, className: 'ide-live-site-frame', src: src, title: 'Live site', onLoad: onLoad }));
  };
})();

window.LiveSiteView = LiveSiteView;
